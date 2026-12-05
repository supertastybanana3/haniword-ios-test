//
//  HaniWordTypoEnglishProbeTests.swift
//  HaniWord (作業の枝だけ): 英字の語を含む入力で、打ち間違いの「直」の候補がどの段で落ちるかの調べ。
//  キーボードの applyTypoCandidate と同じ手順 (替え方を作る → 表の英単語の所を守る → 替えた列を変換して比べる) を、
//  今の形 (替えた列をローマ字かなの入力にする) と案の形 (替えた列を打ち分けに通して英字の所は英字のまま入れる) で流し、段ごとの数を記録に出す
//

import Foundation
@testable import HaniWordEnglish
import KanaKanjiConverterModuleWithDefaultDictionary
import XCTest

final class HaniWordTypoEnglishProbeTests: XCTestCase {
    override func setUp() async throws {
        HaniWordAutoEnglish.prepare()
        let deadline = Date().addingTimeInterval(20)
        while !HaniWordAutoEnglish.isReady && Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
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

    private func options() -> ConvertRequestOptions {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("haniword_typo_en", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var options = ConvertRequestOptions(
            N_best: 10, requireJapanesePrediction: .autoMix, requireEnglishPrediction: .autoMix, keyboardLanguage: .ja_JP,
            englishCandidateInRoman2KanaInput: true, fullWidthRomanCandidate: true, halfWidthKanaCandidate: true,
            learningType: .nothing, maxMemoryCount: 0, memoryDirectoryURL: directory, sharedContainerURL: directory,
            textReplacer: .empty, specialCandidateProviders: [], zenzaiMode: .off, metadata: .init(versionString: "HaniWord typo probe")
        )
        options.typoCorrectionMode = .disabled
        return options
    }

    private enum Stage: String {
        case noCandidate = "no_candidate", sameText = "same_text", reading = "reading", latinLeft = "latin_left", belowLine = "below_line", passed = "passed"
    }

    /// choose の 1 つの替え方の段 (今の形・案の形)
    private func stage(_ candidate: Candidate?, base: Candidate, reading: String, allowedLatin: String, alternative: HaniWordTypoAlternative) -> (Stage, Double) {
        guard let candidate else {
            return (.noCandidate, 0)
        }
        guard candidate.text != base.text else {
            return (.sameText, 0)
        }
        guard HaniWordCandidates.reading(of: candidate) == HaniWordCandidates.katakana(reading) else {
            return (.reading, 0)
        }
        let latin = String(candidate.text.filter { $0.isASCII && $0.isLetter })
        guard latin == allowedLatin else {
            return (.latinLeft, 0)
        }
        let gain = Double(candidate.value) - Double(base.value) + alternative.spatial + alternative.timing
        let needed = alternative.readableGain > 0 ? HaniWordTypo.readableThreshold : HaniWordTypo.threshold
        return gain >= needed ? (.passed, gain) : (.belowLine, gain)
    }

    func testTypoStagesWithEnglish() throws {
        // 自作の組: 英字の語＋かな の所に 1 字の打ち間違い (置き換え・入れ替え・1 打抜け) と、同じ打ち間違いのかなだけの組
        let cases: [(id: String, keys: String, intended: String)] = [
            ("E_sub1", "githubnikpusinsuru", "githubnikousinsuru"), ("K_sub1", "kaisyanikpusinsuru", "kaisyanikousinsuru"),
            ("E_sub2", "slackdekakitqi", "slackdekakitai"), ("K_sub2", "hondekakitqi", "hondekakitai"),
            ("E_swap", "excelwosirbaeru", "excelwosiraberu"), ("K_swap", "honwosirbaeru", "honwosiraberu"),
            ("E_miss", "slackdeyomtai", "slackdeyomitai"), ("K_miss", "hondeyomtai", "hondeyomitai"),
        ]
        let converter = KanaKanjiConverter.withDefaultDictionary()
        let options = self.options()
        let model = HaniWordSpatialModel.standard(landscape: false)
        func convert(_ composing: ComposingText) -> Candidate? {
            let results = converter.requestCandidates(composing, options: options).mainResults
            converter.stopComposition()
            return HaniWordCandidates.firstExactReading(results, reading: composing.convertTarget) ?? results.first
        }
        for item in cases {
            let (english, composing) = self.typed(item.keys)
            let typed = english.typed
            let input = composing.input
            let insertable: [Bool]? = input.count == typed.count ? input.map { element in
                guard case let .character(c) = element.piece else {
                    return false
                }
                return !(element.inputStyle == .direct && c.isASCII && c.isLetter)
            } : nil
            let insertion = insertable != nil || !english.englishActive
            var alternatives = HaniWordTypo.alternatives(typed: typed, touches: [], model: model, insertion: insertion, insertable: insertable, punctuation: true)
            let generated = alternatives.count
            if input.count == typed.count {
                let elements: [(character: Character?, directLatin: Bool)] = input.map { element in
                    guard case let .character(c) = element.piece else {
                        return (nil, false)
                    }
                    return (c, element.inputStyle == .direct && c.isASCII && c.isLetter)
                }
                let protected = HaniWordTypo.knownLatinMask(elements, known: HaniWordAutoEnglish.isKnownLatinWord)
                alternatives = HaniWordTypo.excludingProtected(alternatives, original: typed, protected: protected)
            }
            let hasIntended = alternatives.contains { $0.typed == item.intended }
            // 今の形: 替えた列をローマ字かなの入力に
            var current: [String: Int] = [:]
            var proposed: [String: Int] = [:]
            var intendedCurrent = "-"
            var intendedProposed = "-"
            if let baseCurrent = convert(HaniWordTypo.composing(typed)), let baseProposed = convert(composing) {
                for alternative in alternatives {
                    let plain = HaniWordTypo.composing(alternative.typed)
                    let (s1, g1) = self.stage(convert(plain), base: baseCurrent, reading: plain.convertTarget, allowedLatin: "", alternative: alternative)
                    current[s1.rawValue, default: 0] += 1
                    // 案の形: 替えた列を打ち分けに通す (英字に決まった所は英字のまま)。英字は、入れた英字の所と同じ字だけを許す
                    let (_, englishComposing) = self.typed(alternative.typed)
                    let allowed = englishComposing.convertTarget.filter { $0.isASCII && $0.isLetter }
                    let (s2, g2) = self.stage(convert(englishComposing), base: baseProposed, reading: englishComposing.convertTarget, allowedLatin: String(allowed), alternative: alternative)
                    proposed[s2.rawValue, default: 0] += 1
                    if alternative.typed == item.intended {
                        intendedCurrent = "\(s1.rawValue)(\(String(format: "%.1f", g1)))"
                        intendedProposed = "\(s2.rawValue)(\(String(format: "%.1f", g2)))"
                    }
                }
            }
            let chosen = HaniWordTypo.choose(original: typed, alternatives: alternatives, readableMargin: HaniWordTypo.insertionMargin) { keys in
                convert(HaniWordTypo.composing(keys))
            }
            print("HANIWORD_TYPO_EN \(item.id) target=\(composing.convertTarget) english=\(english.englishActive) insertion=\(insertion) generated=\(generated) kept=\(alternatives.count) intended_in_list=\(hasIntended) intended_now=\(intendedCurrent) intended_plan=\(intendedProposed) now=\(current.sorted { $0.key < $1.key }) plan=\(proposed.sorted { $0.key < $1.key }) chose_now=\(chosen?.candidate.text ?? "-")")
        }
    }
}
