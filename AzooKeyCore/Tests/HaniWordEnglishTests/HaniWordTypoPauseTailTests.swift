//
//  HaniWordTypoPauseTailTests.swift
//  HaniWord: 手が止まったときは、打ちかけの所 (入力中の字の最後の、まだかなにならない子音のまとまり) を替える・そこに足す替え方を作らない。
//  次候補 (空白) のときは今までどおり。キーボードの applyTypoCandidate と同じ手順で、自作の打ちかけの途中と打ち終えた列を見る。
//  iPad のシミュレーターと Linux の両方で流す
//

import Foundation
@testable import HaniWordEnglish
import KanaKanjiConverterModuleWithDefaultDictionary
import XCTest

final class HaniWordTypoPauseTailTests: XCTestCase {
    override func setUp() async throws {
        HaniWordAutoEnglish.prepare()
        let deadline = Date().addingTimeInterval(20)
        while !HaniWordAutoEnglish.isReady && Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(HaniWordAutoEnglish.isReady, "表を読めなかった (Bundle.module の Tables)")
        HaniWordAutoEnglish.forgetContext()
    }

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
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("haniword_typo_pause_tail_tests", isDirectory: true)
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

    /// キーボードと同じ手順の「直」(atSpace でなければ、手が止まったときの形)。選んだ替え方の列も返す
    private func choice(_ keys: String, atSpace: Bool, converter: KanaKanjiConverter) -> (text: String, typed: String)? {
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
        let tail = atSpace ? "" : HaniWordAutoEnglish.pendingRomanTail(of: composing)
        alternatives = HaniWordTypo.excludingPendingTail(alternatives, typedCount: typed.count, tail: tail)
        let composer: ((String) -> ComposingText)? = english.englishActive ? { keys in
            HaniWordAutoEnglish.composingThroughPlan(keys, englishActive: true) ?? HaniWordTypo.composing(keys)
        } : nil
        let convert: (String) -> Candidate? = { keys in
            let composing = composer?(keys) ?? HaniWordTypo.composing(keys)
            let results = converter.requestCandidates(composing, options: Self.options).mainResults
            converter.stopComposition()
            return HaniWordCandidates.firstExactReading(results, reading: composing.convertTarget) ?? results.first
        }
        var chosen = HaniWordTypo.choose(original: typed, alternatives: alternatives, readableMargin: HaniWordTypo.insertionMargin, composer: composer, convert: convert)
        if chosen == nil, insertion {
            chosen = HaniWordTypo.choosePair(original: typed, insertable: insertable, composer: composer, convert: convert)
            if HaniWordTypo.touchesPendingTail(chosen, tail: tail) {
                chosen = nil
            }
        }
        return chosen.map { ($0.candidate.text, $0.alternative.typed) }
    }

    func testExcludingPendingTail() {
        let alternatives = [
            HaniWordTypoAlternative(typed: "nikak", index: 1, from: "i", to: "u", spatial: 0, readableGain: 0),
            HaniWordTypoAlternative(typed: "nikai", index: 4, from: "k", to: "i", spatial: 0, readableGain: 0),
        ]
        // 最後の k が打ちかけ: その所を替える替え方だけを外す
        XCTAssertEqual(HaniWordTypo.excludingPendingTail(alternatives, typedCount: 5, tail: "k").map(\.typed), ["nikak"])
        // 打ちかけが無ければ (次候補のときも) そのまま
        XCTAssertEqual(HaniWordTypo.excludingPendingTail(alternatives, typedCount: 5, tail: "").count, 2)
    }

    /// 自作の打ちかけの途中 (子音で止めた所) では、手が止まったときに打ちかけの所を替えた直を出さない。次候補のときは今までどおり
    func testNoTailCorrectionWhilePaused() {
        let converter = KanaKanjiConverter.withDefaultDictionary()
        for keys in ["githubnik", "zoomd", "figmawotuk", "kaisyanik", "nendodet"] {
            let (_, composing) = self.typed(keys)
            let tail = HaniWordAutoEnglish.pendingRomanTail(of: composing)
            let paused = self.choice(keys, atSpace: false, converter: converter)
            print("HANIWORD_TYPO_PAUSE keys=\(keys) tail=\(tail) paused=\(paused?.text ?? "-")")
            if let paused, !tail.isEmpty {
                XCTAssertTrue(paused.typed.hasSuffix(tail), "\(keys): 手が止まったときに打ちかけの所を替えた直 \(paused.text)")
            }
        }
        // 打ち終えた列の打ち間違いは、次候補のときに今までどおり直る
        XCTAssertEqual(self.choice("kaisyanikpusinsuru", atSpace: true, converter: converter)?.text, "会社に更新する")
        XCTAssertEqual(self.choice("githubnikpusinsuru", atSpace: true, converter: converter)?.text, "GitHubに更新する")
    }
}
