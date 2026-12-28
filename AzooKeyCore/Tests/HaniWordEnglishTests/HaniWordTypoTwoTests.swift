//
//  HaniWordTypoTwoTests.swift
//  HaniWord: 1 つの入力に打ち間違いが 2 つある形の候補 (HaniWordTypoTwoSearch)。正しい打鍵・打っている途中では調べを始めないこと、
//  1 回の step で変換が 1 回までなこと (打鍵を待たせない)、自作の打ち間違いが直ることを確かめる
//

import Foundation
@testable import HaniWordEnglish
import KanaKanjiConverterModuleWithDefaultDictionary
import XCTest

final class HaniWordTypoTwoTests: XCTestCase {
    override func setUp() async throws {
        HaniWordAutoEnglish.prepare()
        let deadline = Date().addingTimeInterval(20)
        while !HaniWordAutoEnglish.isReady && Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(HaniWordAutoEnglish.isReady, "Tables が無い (Bundle.module)")
        HaniWordAutoEnglish.forgetContext()
    }

    /// 英字の打ち分けに通した入力と、英単語と分かっている字の印
    private func plan(_ keys: String) -> (composer: ((String) -> ComposingText)?, known: [Bool]?) {
        guard let composing = HaniWordAutoEnglish.composingThroughPlan(keys, englishActive: false) else {
            return (nil, nil)
        }
        let elements: [(character: Character?, directLatin: Bool)] = composing.input.map { element in
            guard case let .character(c) = element.piece else {
                return (nil, false)
            }
            return (c, element.inputStyle == .direct && c.isASCII && c.isLetter)
        }
        let known = elements.count == keys.count ? HaniWordTypo.knownLatinMask(elements, known: HaniWordAutoEnglish.isKnownLatinWord) : nil
        return ({ HaniWordAutoEnglish.composingThroughPlan($0, englishActive: true) ?? HaniWordTypo.composing($0) }, known)
    }

    private func isNeeded(_ keys: String) -> Bool {
        HaniWordTypoTwoSearch.isNeeded(keys, protected: self.plan(keys).known)
    }

    func testCorrectTypingNeverStartsTheSearch() {
        for keys in [
            "raisyuunokaigisituwoyoyakusuru", "sinnkannsennokippuwokatta", "tosyokannnihonnwokaesita", "densyanookurewosiraberu", "kyouhaittekimasu",
            "matchanoaisu", "konnyahatennpura", "zutto,mattemasu.", "ko-hi-wonomu", "pythondekaku", "excelwohiraku", "kyouhakeyboardwokau",
        ] {
            XCTAssertFalse(self.isNeeded(keys), keys)
            // 1 字ずつ打って、どこで手が止まっても始めない (英単語の途中は、英単語と分かるまで読めない字に見えるので除く)
            guard self.plan(keys).composer == nil else {
                continue
            }
            for count in 1 ..< keys.count {
                let part = String(keys.prefix(count))
                if self.plan(part).composer == nil {
                    XCTAssertFalse(self.isNeeded(part), part)
                }
            }
        }
    }

    func testUnreadableLettersStartTheSearch() {
        XCTAssertTrue(self.isNeeded("tosyokannnhkonnwokaesita"))
        XCTAssertTrue(HaniWordTypoTwoSearch.isNeeded("denxyanooktrewosiraberu"))
        // 短すぎる・終わりの打ちかけの子音だけ
        XCTAssertFalse(HaniWordTypoTwoSearch.isNeeded("ktr"))
        XCTAssertFalse(HaniWordTypoTwoSearch.isNeeded("densyanook"))
        XCTAssertFalse(HaniWordTypoTwoSearch.isNeeded("densyanookk"))
    }

    private static let options: ConvertRequestOptions = {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("haniword_typo_two_tests", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var options = ConvertRequestOptions(
            N_best: 10, requireJapanesePrediction: .disabled, requireEnglishPrediction: .disabled, keyboardLanguage: .ja_JP,
            englishCandidateInRoman2KanaInput: true, fullWidthRomanCandidate: true, halfWidthKanaCandidate: true,
            learningType: .nothing, maxMemoryCount: 0, memoryDirectoryURL: directory, sharedContainerURL: directory,
            textReplacer: .empty, specialCandidateProviders: [], zenzaiMode: .off, metadata: .init(versionString: "HaniWord tests")
        )
        options.typoCorrectionMode = .disabled
        return options
    }()

    /// 触れた位置 (押したキーの中心から)。押し外した字は、狙ったキーに寄った所を押したとする
    private func touches(_ repair: Repair) -> [HaniWordTouchPoint?] {
        repair.typed.enumerated().map { index, key in
            guard let aimed = repair.missed[index], let offset = HaniWordKeyLayout.offset(from: key, to: aimed) else {
                return HaniWordTouchPoint.zero
            }
            return HaniWordTouchPoint(dx: offset.dx * 0.4, dy: offset.dy * 0.4)
        }
    }

    /// キーボードと同じく、別の作業場で 1 回ずつ進める
    private func search(_ repair: Repair, over one: HaniWordTypoChoice? = nil, converter: KanaKanjiConverter) throws -> HaniWordTypoChoice? {
        let keys = repair.typed
        let (composer, known) = self.plan(keys)
        guard var search = HaniWordTypoTwoSearch(original: keys, touches: self.touches(repair), model: .standard(landscape: false), protected: known, composer: composer) else {
            return nil
        }
        let session = converter.createSession()
        defer {
            converter.removeSession(session)
        }
        var more = true
        while more {
            var conversions = 0
            more = search.step { typed in
                conversions += 1
                let composing = composer?(typed) ?? HaniWordTypo.composing(typed)
                let results = try? converter.withSession(session) { converter.requestCandidates(composing, options: Self.options).mainResults }
                return results.flatMap { HaniWordCandidates.firstExactReading($0, reading: composing.convertTarget) ?? $0.first }
            }
            XCTAssertLessThanOrEqual(conversions, 1, keys)
        }
        XCTAssertLessThanOrEqual(search.evaluations, 35, keys)
        return search.choice(over: one)
    }

    func testTwoMistakesAreRepaired() throws {
        let converter = KanaKanjiConverter.withDefaultDictionary()
        for repair in Self.repairs {
            for (index, aimed) in repair.missed {
                XCTAssertNotNil(HaniWordKeyLayout.offset(from: Array(repair.typed)[index], to: aimed), repair.typed)
            }
            XCTAssertEqual(try self.search(repair, converter: converter)?.alternative.typed, repair.goal, repair.typed)
        }
    }

    func testSearchKeepsTheCurrentComposition() throws {
        // 調べたあとに今の入力を続けても、調べなかったときと同じ候補になる (別の作業場なので、今の入力の計算に触らない)
        let typed = Self.repairs[0].typed
        let plain = KanaKanjiConverter.withDefaultDictionary()
        let used = KanaKanjiConverter.withDefaultDictionary()
        for converter in [plain, used] {
            _ = converter.requestCandidates(HaniWordTypo.composing(typed), options: Self.options)
        }
        _ = try self.search(Self.repairs[0], converter: used)
        let next = HaniWordTypo.composing(typed + "to")
        XCTAssertEqual(plain.requestCandidates(next, options: Self.options).mainResults.map(\.text), used.requestCandidates(next, options: Self.options).mainResults.map(\.text))
    }

    func testKeepsTheSingleRepairWhenItIsAsGood() throws {
        let converter = KanaKanjiConverter.withDefaultDictionary()
        let best = try XCTUnwrap(try self.search(Self.repairs[0], converter: converter))
        // 1 か所の直しと点の差が小さければ替えない
        var close = best
        close.gain = best.gain - HaniWordTypoTwoSearch.minimumOverOne + 1
        XCTAssertNil(try self.search(Self.repairs[0], over: close, converter: converter))
        var far = best
        far.gain = best.gain - HaniWordTypoTwoSearch.minimumOverOne - 1
        XCTAssertEqual(try self.search(Self.repairs[0], over: far, converter: converter)?.alternative.typed, Self.repairs[0].goal)
    }

    /// 自作の打ち間違い (2 か所)。missed は押し外した字の位置と、狙ったキー
    private struct Repair {
        var typed: String
        var goal: String
        var missed: [Int: Character]
    }

    private static let repairs: [Repair] = [
        // 同じ所の入れ替わりと押し外し
        Repair(typed: "tosyokannnhkonnwokaesita", goal: "tosyokannnihonnwokaesita", missed: [11: "i"]),
        // 離れた押し外し 2 つ
        Repair(typed: "yjugohannnosyokizaiwokaidasu", goal: "yuugohannnosyokuzaiwokaidasu", missed: [1: "u", 15: "u"]),
        // 離れた押し外し 2 つ
        Repair(typed: "syuumatuhajazokutokyahnpu", goal: "syuumatuhakazokutokyannpu", missed: [10: "k", 21: "n"]),
        // 押し外しと母音の抜け
        Repair(typed: "densyanookurewosirsbru", goal: "densyanookurewosiraberu", missed: [18: "a"]),
        // 押し外しと入れ替わり
        Repair(typed: "densyznooukrewosiraberu", goal: "densyanookurewosiraberu", missed: [5: "a"]),
        // 押し外しと入れ替わり
        Repair(typed: "hikkosinonidykuriwotetudua", goal: "hikkosinonidukuriwotetudau", missed: [12: "u"]),
    ]
}
