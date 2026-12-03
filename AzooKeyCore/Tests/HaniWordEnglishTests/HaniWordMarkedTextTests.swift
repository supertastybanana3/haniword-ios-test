//
//  HaniWordMarkedTextTests.swift
//  HaniWord: 1 字ずつ打ったときの未確定の字 (setMarkedText に渡す字) を記録し、打ちかけのローマ字が消えて予測が出ないかを見る。
//
//  キーボードの拡張の InputManager.input → setResult と同じ順に、打ち分け (HaniWordAutoEnglish)・変換器 (既定の辞書、Zenzai なし)・
//  ライブ変換 (Keyboard/Display/LiveConversionManager.swift へのリンク。拡張と同じソース)・表示 (DisplayedTextManager。入力中のテキストを保護オン) を通す。
//  ライブ変換が頭の文節を確定する所 (candidateForCompleteFirstClause → complete) も同じ順で回す。
//  打ち分けあり・なし (03be523 と 3fc13f1 の動きに当たる) と、打ちかけの字を残す直しのあり・なし (keepsPendingRomanTail) の 4 通りを流し、
//  記録は HANIWORD_MARKED の行 (確定した字｜未確定の字〈入力中の文字列〉)、打ちかけの字が消えた所は HANIWORD_LOST の行に出す。
//

import AzooKeyUtils
@testable import HaniWordEnglish
import KanaKanjiConverterModuleWithDefaultDictionary
import KeyboardExtensionUtils
import UIKit
import XCTest

@MainActor final class HaniWordMarkedTextTests: XCTestCase {
    /// 日本語と英字の両方の、打ちかけのローマ字が末尾に残る打ち方
    static let sequences = [
        "kak", "kakuk", "sitak", "ohayouk", "watashih", "watashiha", "kyouh", "kyouhatod", "sikenn", "kanj", "arigatougozaimasu",
        "konnnichiha", "nihongo", "pythonw", "pythondek", "ipadw", "ipadwotsukau", "githubnik", "youtubewom", "tweetwosur",
    ]

    struct Step {
        var committed: String
        var marked: String
        var target: String
        var tail: String
    }

    override func setUp() async throws {
        HaniWordAutoEnglish.prepare()
        let deadline = Date().addingTimeInterval(20)
        while !HaniWordAutoEnglish.isReady && Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(HaniWordAutoEnglish.isReady, "英字の打ち分けの表を読めなかった")
    }

    override func tearDown() async throws {
        LiveConversionManager.keepsPendingRomanTail = true
    }

    private static func options() -> ConvertRequestOptions {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("haniword_marked_tests", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // InputManager.getConvertRequestOptions と同じ形 (Zenzai なし・学習なし)
        return ConvertRequestOptions(
            N_best: 10,
            requireJapanesePrediction: .autoMix,
            requireEnglishPrediction: .autoMix,
            keyboardLanguage: .ja_JP,
            englishCandidateInRoman2KanaInput: true,
            fullWidthRomanCandidate: true,
            halfWidthKanaCandidate: true,
            learningType: .nothing,
            maxMemoryCount: 0,
            memoryDirectoryURL: directory,
            sharedContainerURL: directory,
            textReplacer: .empty,
            specialCandidateProviders: [.calendar, .commaSeparatedNumber, .emailAddress, .timeExpression, .unicode, .version],
            zenzaiMode: .off,
            metadata: .init(versionString: "HaniWord tests")
        )
    }

    /// 1 字ずつ打ち、そのたびの確定した字・未確定の字・入力中の文字列・打ちかけの字を返す
    private func record(_ keys: String, english: Bool, converter: KanaKanjiConverter) -> [Step] {
        let options = Self.options()
        let proxy = RecordingProxy()
        let displayed = DisplayedTextManager(isLiveConversionEnabled: true, isMarkedTextEnabled: true)
        displayed.setTextDocumentProxy(.mainProxy(proxy))
        let live = LiveConversionManager(enabled: true)
        var autoEnglish = HaniWordAutoEnglish()
        var composing = ComposingText()

        // InputManager.setResult (ライブ変換オン) と、頭の文節の確定 (complete) を 1 回
        func setResult(allowCompletion: Bool) {
            let input = composing.prefixToCursorPosition()
            let results = converter.requestCandidates(input, options: options)
            let text = live.updateWithNewResults(input, results.mainResults, firstClauseResults: results.firstClauseResults, convertTargetCursorPosition: input.convertTargetCursorPosition, convertTarget: input.convertTarget)
            displayed.updateComposingText(composingText: composing, newLiveConversionText: text)
            if allowCompletion, let firstClause = live.candidateForCompleteFirstClause() {
                composing.prefixComplete(composingCount: firstClause.composingCount)
                displayed.updateComposingText(composingText: composing, completedPrefix: firstClause.text, isSelected: false)
                autoEnglish.didComplete(text: firstClause.text, remaining: composing, byUser: false)
                if composing.isEmpty {
                    displayed.stopComposition()
                    live.setLastUsedCandidate(nil)
                    converter.stopComposition()
                } else {
                    converter.setCompletedData(firstClause)
                    live.updateAfterFirstClauseCompletion()
                    setResult(allowCompletion: false)
                }
            }
        }

        var steps: [Step] = []
        for key in keys {
            if english {
                autoEnglish.willInput(String(key), inputStyle: .roman2kana, composingText: composing, textBefore: composing.isEmpty ? proxy.documentContextBeforeInput : nil)
            }
            composing.insertAtCursorPosition(String(key), inputStyle: .roman2kana)
            if english {
                autoEnglish.didInput(composingText: &composing)
            }
            setResult(allowCompletion: true)
            let input = composing.prefixToCursorPosition()
            steps.append(Step(committed: proxy.committedText, marked: proxy.markedText ?? "", target: input.convertTarget, tail: HaniWordAutoEnglish.pendingRomanTail(of: input)))
        }
        converter.stopComposition()
        return steps
    }

    func testRecordMarkedText() {
        let converter = KanaKanjiConverter.withDefaultDictionary()
        var failures: [String] = []
        for english in [false, true] {
            for keepTail in [false, true] {
                LiveConversionManager.keepsPendingRomanTail = keepTail
                for keys in Self.sequences {
                    let steps = self.record(keys, english: english, converter: converter)
                    let line = steps.map { step in
                        let shown = (step.committed.isEmpty ? "" : step.committed + "｜") + step.marked
                        return step.marked == step.target ? shown : "\(shown)〈\(step.target)〉"
                    }.joined(separator: " → ")
                    print("HANIWORD_MARKED english=\(english ? 1 : 0) keepTail=\(keepTail ? 1 : 0) \(keys): \(line)")
                    // 打ちかけのローマ字は、未確定の字の末尾にそのまま見えていること
                    let lost = steps.filter { !$0.tail.isEmpty && !$0.marked.hasSuffix($0.tail) }
                    if !lost.isEmpty {
                        print("HANIWORD_LOST english=\(english ? 1 : 0) keepTail=\(keepTail ? 1 : 0) \(keys): " + lost.map { "\($0.target) → \($0.marked)" }.joined(separator: ", "))
                    }
                    if keepTail && !lost.isEmpty {
                        failures.append("english=\(english) \(keys): " + lost.map { "\($0.target)→\($0.marked)" }.joined(separator: ", "))
                    }
                }
            }
        }
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "\n"))
    }

    /// 打ちかけの字を残すとき、前の部分は前の打鍵のライブ変換のまま (わたし のライブ変換 ＋ h)
    func testPendingTailFollowsPreviousLiveConversion() throws {
        LiveConversionManager.keepsPendingRomanTail = true
        let converter = KanaKanjiConverter.withDefaultDictionary()
        let steps = self.record("watashiha", english: true, converter: converter)
        let settled = try XCTUnwrap(steps.first { $0.target == "わたし" })
        let pending = try XCTUnwrap(steps.first { $0.target == "わたしh" })
        XCTAssertEqual(pending.marked, settled.marked + "h")
        let english = self.record("ipadw", english: true, converter: converter)
        XCTAssertEqual(english.last?.target, "iPadw")
        XCTAssertEqual(english.last?.marked, "iPadw")
    }

    /// 文書の偽物。setMarkedText に渡された字を覚え、insertText・unmarkText で確定した字を積む
    private final class RecordingProxy: NSObject, UITextDocumentProxy {
        private(set) var committedText = ""
        private(set) var markedText: String?
        var documentIdentifier = UUID()
        var documentInputMode: UITextInputMode? { nil }
        var selectedText: String? { nil }
        var hasText: Bool { !committedText.isEmpty || markedText != nil }
        var documentContextBeforeInput: String? { committedText + (markedText ?? "") }
        var documentContextAfterInput: String? { "" }

        func insertText(_ text: String) {
            // 未確定の字があれば、それを替えて確定する (UIKit と同じ)
            self.markedText = nil
            self.committedText += text
        }

        func deleteBackward() {
            if self.markedText != nil {
                self.markedText = nil
            } else if !self.committedText.isEmpty {
                self.committedText.removeLast()
            }
        }

        func adjustTextPosition(byCharacterOffset offset: Int) {}

        func setMarkedText(_ markedText: String, selectedRange: NSRange) {
            self.markedText = markedText
        }

        func unmarkText() {
            if let markedText {
                self.committedText += markedText
                self.markedText = nil
            }
        }
    }
}
