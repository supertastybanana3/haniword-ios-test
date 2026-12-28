//
//  HaniWordTypoEnglishTests.swift
//  HaniWord: 英字の語を含む入力でも、打ち間違いの「直」の候補が出るか。キーボードの applyTypoCandidate と同じ手順
//  (替え方を作る → 表の英単語の所を守る → 英字の語を含む入力は替えた列も英字の打ち分けに通して変換し、英字が打ち分けで英字のまま入れた字と同じなら使う)。
//  自作の組: 英字の語＋かな の所に 1 字の打ち間違い (置き換え 2・入れ替え 1・1 打抜け 1) と、同じ打ち間違いのかなだけの組。
//  iPad のシミュレーターと Linux の両方で流す
//

import Foundation
@testable import HaniWordEnglish
import KanaKanjiConverterModuleWithDefaultDictionary
import XCTest

final class HaniWordTypoEnglishTests: XCTestCase {
    override func setUp() async throws {
        HaniWordAutoEnglish.prepare()
        let deadline = Date().addingTimeInterval(20)
        while !HaniWordAutoEnglish.isReady && Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(HaniWordAutoEnglish.isReady, "Tables が無い (Bundle.module)")
        HaniWordAutoEnglish.forgetContext()
    }

    /// キーボードの InputManager.input と同じ順に 1 字ずつ打つ
    private func typed(_ keys: String) -> (HaniWordAutoEnglish, ComposingText) {
        var english = HaniWordAutoEnglish()
        var composing = ComposingText()
        for c in keys {
            let key = String(c)
            if english.scriptInput(key, composingText: &composing, textBefore: composing.isEmpty ? "" : nil) {
                continue
            }
            english.willInput(key, inputStyle: .roman2kana, composingText: composing, textBefore: composing.isEmpty ? "" : nil)
            composing.insertAtCursorPosition(HaniWordAutoEnglish.keySymbolForm(key), inputStyle: .roman2kana)
            english.didInput(composingText: &composing)
        }
        return (english, composing)
    }

    private static let options: ConvertRequestOptions = {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("haniword_typo_english_tests", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var options = ConvertRequestOptions(
            N_best: 10, requireJapanesePrediction: .autoMix, requireEnglishPrediction: .autoMix, keyboardLanguage: .ja_JP,
            englishCandidateInRoman2KanaInput: true, fullWidthRomanCandidate: true, halfWidthKanaCandidate: true,
            learningType: .nothing, maxMemoryCount: 0, memoryDirectoryURL: directory, sharedContainerURL: directory,
            textReplacer: .empty, specialCandidateProviders: [], zenzaiMode: .off, metadata: .init(versionString: "HaniWord tests")
        )
        options.typoCorrectionMode = .disabled
        return options
    }()

    /// キーボードと同じ手順で選んだ「直」の候補の字 (無ければ nil)
    private func typoChoice(_ keys: String, converter: KanaKanjiConverter) -> String? {
        let (english, composing) = self.typed(keys)
        let typed = english.typed
        let input = composing.input
        let insertable: [Bool]? = input.count == typed.count ? input.map { element in
            guard case let .character(c) = element.piece else {
                return false
            }
            return !(element.inputStyle == .direct && c.isASCII && c.isLetter)
        } : nil
        let insertion = insertable != nil || !english.englishActive
        var alternatives = HaniWordTypo.alternatives(typed: typed, touches: [], model: .standard(landscape: false), insertion: insertion,
                                                     insertable: insertable, punctuation: true)
        if input.count == typed.count {
            let elements: [(character: Character?, directLatin: Bool)] = input.map { element in
                guard case let .character(c) = element.piece else {
                    return (nil, false)
                }
                return (c, element.inputStyle == .direct && c.isASCII && c.isLetter)
            }
            alternatives = HaniWordTypo.excludingProtected(alternatives, original: typed,
                                                           protected: HaniWordTypo.knownLatinMask(elements, known: HaniWordAutoEnglish.isKnownLatinWord))
        }
        let composer: ((String) -> ComposingText)? = english.englishActive ? { keys in
            HaniWordAutoEnglish.composingThroughPlan(keys, englishActive: true) ?? HaniWordTypo.composing(keys)
        } : nil
        let convert: (String) -> Candidate? = { keys in
            let composing = composer?(keys) ?? HaniWordTypo.composing(keys)
            let results = converter.requestCandidates(composing, options: Self.options).mainResults
            converter.stopComposition()
            return HaniWordCandidates.firstExactReading(results, reading: composing.convertTarget) ?? results.first
        }
        var choice = HaniWordTypo.choose(original: typed, alternatives: alternatives, readableMargin: HaniWordTypo.insertionMargin, composer: composer, convert: convert)
        if choice == nil, insertion {
            choice = HaniWordTypo.choosePair(original: typed, insertable: insertable, composer: composer, convert: convert)
        }
        print("HANIWORD_TYPO_EN keys=\(keys) english=\(english.englishActive) alternatives=\(alternatives.count) chose=\(choice?.candidate.text ?? "-")")
        return choice?.candidate.text
    }

    func testTypoWithEnglishWord() {
        let converter = KanaKanjiConverter.withDefaultDictionary()
        // 英字の語＋かな の所の打ち間違いが、かなだけのときと同じく直る
        XCTAssertEqual(self.typoChoice("githubnikpusinsuru", converter: converter), "GitHubに更新する")
        XCTAssertEqual(self.typoChoice("slackdekakitqi", converter: converter), "Slackで書きたい")
        XCTAssertEqual(self.typoChoice("excelwosirbaeru", converter: converter), "Excelを調べる")
        // 1 打抜け (読めない並びが英字に決まった所の後ろに 1 字足す型) は、この直しの範囲の外 (記録だけ)
        _ = self.typoChoice("slackdeyomtai", converter: converter)
    }

    func testKanaOnlyTyposUnchanged() {
        let converter = KanaKanjiConverter.withDefaultDictionary()
        // 同じ打ち間違いのかなだけの組は、今までどおり直る
        XCTAssertEqual(self.typoChoice("kaisyanikpusinsuru", converter: converter), "会社に更新する")
        XCTAssertEqual(self.typoChoice("hondekakitqi", converter: converter), "本で書きたい")
        XCTAssertEqual(self.typoChoice("honwosirbaeru", converter: converter), "本を調べる")
        _ = self.typoChoice("hondeyomtai", converter: converter)
    }

    /// 正しく打った英単語が、そばの 1 字を替えた形でかなに崩れた候補 (soccerha の h を y に替えると そっせりゃ と読める) を出さない
    func testCorrectEnglishWordsAreNotBroken() {
        let converter = KanaKanjiConverter.withDefaultDictionary()
        for (keys, word) in [
            ("kyouhasoccerhatakai", "soccer"), ("asitanoguitarwotukau", "guitar"), ("atarasiicoffeehaoisii", "coffee"),
            ("sensyuunocameradetoru", "camera"), ("kinounohotelhasizukada", "hotel"),
        ] {
            if let choice = self.typoChoice(keys, converter: converter) {
                XCTAssertTrue(choice.lowercased().contains(word), "\(keys) → \(choice)")
            }
        }
    }

    /// 打ち間違いがたまたま表の英単語 (nosy) を作った所は、今までどおり直る
    func testTypoThatMakesEnglishWordIsRepaired() {
        let converter = KanaKanjiConverter.withDefaultDictionary()
        XCTAssertEqual(self.typoChoice("konosyiusetu", converter: converter), "この小説")
    }

    /// 照らし合わせの決まり: 英字の要素として入れた字だけを許し、ローマ字の所に残った英字は許さない
    func testExpectedLatinFromComposer() {
        var composing = ComposingText()
        composing.insertAtCursorPosition("Slack", inputStyle: .direct)
        composing.insertAtCursorPosition("dek", inputStyle: .roman2kana)
        let expected = HaniWordTypo.expected("x", composer: { _ in composing })
        XCTAssertEqual(expected.latin, "Slack")
        XCTAssertEqual(HaniWordTypo.expected("kaka", composer: nil).latin, "")
        func candidate(_ text: String, value: PValue = -10) -> Candidate {
            Candidate(text: text, value: value, composingCount: .surfaceCount(text.count), lastMid: MIDData.一般.mid,
                      data: [DicdataElement(word: text, ruby: text, cid: CIDData.一般名詞.cid, mid: MIDData.一般.mid, value: -10)])
        }
        XCTAssertTrue(HaniWordTypo.latinMatches(candidate("Slackで"), allowed: "Slack"))
        XCTAssertFalse(HaniWordTypo.latinMatches(candidate("Slackでk"), allowed: "Slack"))
        XCTAssertFalse(HaniWordTypo.latinMatches(candidate("でk"), allowed: ""))
        XCTAssertTrue(HaniWordTypo.latinMatches(candidate("で"), allowed: ""))
        // 英字のまとまりがどれも表の英単語のときだけ使う (打ち間違いでできた並び・表に無い名前を替えた並びは使わない)
        XCTAssertEqual(expected.words, ["Slack"])
        let known: (String) -> Bool = { ["slack", "github"].contains($0.lowercased()) }
        XCTAssertTrue(HaniWordTypo.latinAllowed(candidate("Slackで"), expected: expected, originalWords: ["slack", "kitqi"], known: known))
        // 元の入力に無い英字のまとまり (表に無い名前を替えてできた、表の語に見える並び) は使わない
        XCTAssertFalse(HaniWordTypo.latinAllowed(candidate("Slackで"), expected: expected, originalWords: ["slackx"], known: known))
        // 元の入力の表の英単語 (github) が、替えた列では英字でなくなった (かなに崩れた) 形は、点の低い、くずれた読みなら使わない
        XCTAssertFalse(HaniWordTypo.latinAllowed(candidate("Slackで", value: -60), expected: expected, originalWords: ["slack", "github"], known: known))
        XCTAssertTrue(HaniWordTypo.latinAllowed(candidate("Slackで", value: -10), expected: expected, originalWords: ["slack", "github"], known: known))
        var typoRun = ComposingText()
        typoRun.insertAtCursorPosition("Slack", inputStyle: .direct)
        typoRun.insertAtCursorPosition("で", inputStyle: .direct)
        typoRun.insertAtCursorPosition("kitqi", inputStyle: .direct)
        let typoExpected = HaniWordTypo.expected("x", composer: { _ in typoRun })
        XCTAssertEqual(typoExpected.words, ["Slack", "kitqi"])
        XCTAssertFalse(HaniWordTypo.latinAllowed(candidate("Slackでkitqi"), expected: typoExpected, originalWords: ["slack", "kitqi"], known: known))
    }

    /// 英字の名前＋かな の正しい列 (表に無い自作の名前) には、名前の英字を替えた「直」を出さない
    func testNoTypoForUnknownLatinNames() {
        let converter = KanaKanjiConverter.withDefaultDictionary()
        XCTAssertNil(self.typoChoice("zentrixwomiru", converter: converter))
        XCTAssertNil(self.typoChoice("velbrikdetukuru", converter: converter))
    }
}
