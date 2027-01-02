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
    /// 最後の 1 字の語を入力欄でだけひらがなにしたかを、もとの字で覚える (一覧の 1 番目を入力欄の字に合わせるのに使う)。カタカナの続きの最後は直さない
    @MainActor func testSofteningOfTheLastLetterIsRemembered() {
        func candidate(_ words: [(String, String)]) -> Candidate {
            let data = words.map { DicdataElement(word: $0.0, ruby: $0.1, cid: 0, mid: 0, value: 0) }
            return Candidate(text: words.map(\.0).joined(), value: 0, composingCount: .inputCount(1), lastMid: 0, data: data)
        }
        let live = LiveConversionManager(enabled: true)
        func shown(_ reading: String, _ list: [Candidate]) -> [String?] {
            var input = ComposingText()
            input.insertAtCursorPosition(reading, inputStyle: .direct)
            let text = live.updateWithNewResults(input, list, firstClauseResults: [], convertTargetCursorPosition: input.convertTargetCursorPosition, convertTarget: input.convertTarget)
            return [text, live.textBeforeSoftening]
        }
        let sky = ("青空", "アオゾラ"), cake = ("ケーキ", "ケーキ")
        XCTAssertEqual(shown("あおぞらえ", [candidate([sky, ("絵", "エ")]), candidate([sky, ("エ", "エ")])]), ["青空え", "青空絵"])
        XCTAssertEqual(shown("あおぞらえも", [candidate([sky, ("エ", "エ"), ("モ", "モ")]), candidate([sky, ("えも", "エモ")])]), ["青空エモ", nil])
        XCTAssertEqual(shown("けーきと", [candidate([cake, ("ト", "ト")]), candidate([cake, ("と", "ト")])]), ["ケーキと", "ケーキト"])
        XCTAssertEqual(shown("けーきと", [candidate([cake, ("と", "ト")])]), ["ケーキと", nil])
        XCTAssertEqual(live.setDraft(candidate([sky, ("エ", "エ"), ("モ", "モ")]), convertTarget: "あおぞらえも", firstClauseCandidates: [], candidates: [candidate([sky, ("えも", "エモ")])]), "青空エモ")
    }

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
        LiveConversionManager.prefersExactReading = true
    }

    /// Zenzai の重み (TEST_RUNNER_HANIWORD_ZENZ_WEIGHT で渡す。無ければ Zenzai オンの記録は飛ばす)
    private static var zenzWeight: URL? {
        ProcessInfo.processInfo.environment["HANIWORD_ZENZ_WEIGHT"].map { URL(fileURLWithPath: $0) }
            .flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
    }

    private static func options(zenz: URL? = nil, leftContext: String = "") -> ConvertRequestOptions {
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
            // InputManager と同じ (強さ high = small の重みで最大 3 回、前の文脈は 20 字まで)
            zenzaiMode: zenz.map { .on(weight: $0, inferenceLimit: 3, personalizationMode: nil, versionDependentMode: .v3(.init(leftSideContext: leftContext, maxLeftSideContextLength: 20))) } ?? .off,
            metadata: .init(versionString: "HaniWord tests")
        )
    }

    /// 1 字ずつ打ったあとの候補欄の 1〜5 番目 (読みつき) と、Enter で確定する字 (ライブ変換の候補)
    private(set) var lastCandidates: [String] = []
    private(set) var lastEnterText: String?

    /// 1 字ずつ打ち、そのたびの確定した字・未確定の字・入力中の文字列・打ちかけの字を返す
    private func record(_ keys: String, english: Bool, converter: KanaKanjiConverter, zenz: URL? = nil) -> [Step] {
        let options = Self.options(zenz: zenz)
        let proxy = RecordingProxy()
        let displayed = DisplayedTextManager(isLiveConversionEnabled: true, isMarkedTextEnabled: true)
        displayed.setTextDocumentProxy(.mainProxy(proxy))
        let live = LiveConversionManager(enabled: true)
        var autoEnglish = HaniWordAutoEnglish()
        var composing = ComposingText()

        // InputManager.setResult (ライブ変換オン) と、頭の文節の確定 (complete) を 1 回
        func setResult(allowCompletion: Bool) {
            let input = composing.prefixToCursorPosition()
            var results = converter.requestCandidates(input, options: options)
            // InputManager.setResult と同じ並べ直し
            if LiveConversionManager.prefersExactReading && HaniWordAutoEnglish.pendingRomanTail(of: input).isEmpty {
                HaniWordCandidates.preferExactReading(&results.mainResults, reading: input.convertTarget)
            }
            if english {
                HaniWordAutoEnglish.ensureLiteralCandidate(&results.mainResults, composingText: input)
            }
            self.lastCandidates = results.mainResults.prefix(5).map { "\($0.text)(\(HaniWordCandidates.reading(of: $0)))" }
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
        self.lastEnterText = live.lastUsedCandidate?.text
        converter.stopComposition()
        return steps
    }

    /// ライブ変換の段取り (Windows 版と同じ): 打つあいだは辞書だけの仮表示、手が止まったら AI が清書、清書した前のほうは戻さない、
    /// 6 字までの短い入力は清書しない (次候補で辞書を 1 番目・AI を 2 番目)。InputManager.setResult (stage) と同じ順で回す。記録は HANIWORD_STAGE の行
    /// zenz の重みの先読み (キーボードを出したとき、裏のスレッドで)。名前の頭を A にして、ほかの試験が重みを読む前に流す。
    /// 読めない重みは理由を返す。読めた重みは、主のスレッドの最初の AI の変換がそれを使う (読み直さない)
    func testAZenzPreloadOffMainThread() async throws {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("no_such_zenz_for_test.gguf")
        let missingError = await Task.detached { KanaKanjiConverter.preloadZenz(modelURL: missing) }.value
        XCTAssertNotNil(missingError)
        guard let zenz = Self.zenzWeight else {
            throw XCTSkip("Zenzai の重みが無い")
        }
        let started = Date()
        let error = await Task.detached { KanaKanjiConverter.preloadZenz(modelURL: zenz) }.value
        let preloadMilliseconds = Int(Date().timeIntervalSince(started) * 1000)
        XCTAssertNil(error)
        let converter = KanaKanjiConverter.withDefaultDictionary()
        var composing = ComposingText()
        composing.insertAtCursorPosition("kyouhaiitenki", inputStyle: .roman2kana)
        let conversionStarted = Date()
        let results = converter.requestCandidates(composing, options: Self.options(zenz: zenz)).mainResults
        let conversionMilliseconds = Int(Date().timeIntervalSince(conversionStarted) * 1000)
        XCTAssertFalse(results.isEmpty)
        XCTAssertTrue(converter.zenzStatus.hasPrefix("load "), converter.zenzStatus)
        XCTAssertFalse(converter.zenzStatus.contains("    "), converter.zenzStatus)
        print("HANIWORD_PRELOAD preload=\(preloadMilliseconds)ms first_ai_conversion=\(conversionMilliseconds)ms first=\(results.first?.text ?? "")")
    }

    func testStagedLiveConversion() throws {
        guard let zenz = Self.zenzWeight else {
            throw XCTSkip("Zenzai の重みが無い")
        }
        let converter = KanaKanjiConverter.withDefaultDictionary()
        let dictionaryOptions = Self.options()
        let aiOptions = Self.options(zenz: zenz)
        // (打つキー, そのあと手を止めるか)
        let plan: [(String, Bool)] = [("kinounoyoruni", true), ("honnwoyonnda", true)]
        let proxy = RecordingProxy()
        let displayed = DisplayedTextManager(isLiveConversionEnabled: true, isMarkedTextEnabled: true)
        displayed.setTextDocumentProxy(.mainProxy(proxy))
        let live = LiveConversionManager(enabled: true)
        var autoEnglish = HaniWordAutoEnglish()
        var composing = ComposingText()
        var front: HaniWordLiveStaging.RefinedFront?
        var lines: [String] = []
        func show(_ input: ComposingText, _ results: [Candidate], refine: Bool) -> String {
            var text: String?
            if !refine, let front, HaniWordCandidates.katakana(input.convertTarget).hasPrefix(front.reading),
               HaniWordCandidates.katakana(input.convertTarget).count > front.reading.count, HaniWordAutoEnglish.pendingRomanTail(of: input).isEmpty {
                var anchored = input
                anchored.prefixComplete(composingCount: .surfaceCount(front.reading.count - front.anchorReadingCount))
                let anchoredResults = converter.requestCandidates(anchored, options: dictionaryOptions).mainResults
                if let best = HaniWordCandidates.firstExactReading(anchoredResults, reading: anchored.convertTarget),
                   let joined = HaniWordLiveStaging.composite(front: front, joined: best, inputCount: input.input.count) {
                    text = live.setDraft(joined, convertTarget: input.convertTarget, firstClauseCandidates: [], candidates: results)
                }
            }
            let shown = text ?? live.updateWithNewResults(input, results, firstClauseResults: [], convertTargetCursorPosition: input.convertTargetCursorPosition, convertTarget: input.convertTarget)
            if refine {
                front = live.lastUsedCandidate.flatMap(HaniWordLiveStaging.front(of:))
            }
            displayed.updateComposingText(composingText: composing, newLiveConversionText: shown)
            return shown
        }
        for (keys, pause) in plan {
            for key in keys {
                autoEnglish.willInput(String(key), inputStyle: .roman2kana, composingText: composing, textBefore: composing.isEmpty ? "" : nil)
                composing.insertAtCursorPosition(String(key), inputStyle: .roman2kana)
                autoEnglish.didInput(composingText: &composing)
                let input = composing.prefixToCursorPosition()
                var results = converter.requestCandidates(input, options: dictionaryOptions).mainResults
                if HaniWordAutoEnglish.pendingRomanTail(of: input).isEmpty {
                    HaniWordCandidates.preferExactReading(&results, reading: input.convertTarget)
                }
                lines.append(show(input, results, refine: false))
            }
            if pause {
                let input = composing.prefixToCursorPosition()
                var results = converter.requestCandidates(input, options: aiOptions).mainResults
                HaniWordCandidates.preferExactReading(&results, reading: input.convertTarget)
                let refined = show(input, results, refine: true)
                lines.append("［清書 \(refined) 前のほう=\(front?.text ?? "-")］")
            }
        }
        print("HANIWORD_STAGE kinounoyorunihonnwoyonnda: " + lines.joined(separator: " → "))
        // 清書したあと打った字は、前のほう (清書の字) を残す
        let afterFirstRefine = lines.drop { !$0.hasPrefix("［清書") }.dropFirst()
        if let firstFront = lines.first(where: { $0.hasPrefix("［清書") }).flatMap({ $0.components(separatedBy: "前のほう=").last?.dropLast() }).map(String.init), firstFront != "-" {
            for shown in afterFirstRefine.prefix(while: { !$0.hasPrefix("［清書") }) {
                XCTAssertTrue(shown.hasPrefix(firstFront), "清書した前のほう \(firstFront) が残っていない: \(shown)")
            }
        }
        // 短い入力 (うつので = 4 字) の次候補: 辞書の 1 番目のまま、AI の 1 番目を 2 番目に
        var short = ComposingText()
        short.insertAtCursorPosition("utunode", inputStyle: .roman2kana)
        var dictionary = converter.requestCandidates(short, options: dictionaryOptions).mainResults
        HaniWordCandidates.preferExactReading(&dictionary, reading: short.convertTarget)
        let ai = converter.requestCandidates(short, options: aiOptions).mainResults
        let mixed = HaniWordLiveStaging.mixAIBesideDictionary(dictionary, ai: HaniWordCandidates.firstExactReading(ai, reading: short.convertTarget))
        print("HANIWORD_STAGE short utunode: dictionary=\(dictionary.prefix(3).map(\.text)) ai=\(ai.prefix(3).map(\.text)) mixed=\(mixed.prefix(3).map(\.text))")
        XCTAssertEqual(mixed.first?.text, dictionary.first?.text)
        converter.stopComposition()
    }

    /// 12-03 の報告「普通に打つので」(訓令式 hutuuniutunode) の うつ が ウツボ になる。どの段で出るかを、Zenzai オン・オフと、
    /// 読みがちょうど同じ候補を選ぶ直しのあり・なしで記録する (HANIWORD_LIVE の行)。直しありでは、ライブ変換の表示・候補欄の 1 番目・Enter の字に
    /// 打っていない読み (ウツボ) が出ないこと
    func testReadingMismatchInLiveConversion() throws {
        let converter = KanaKanjiConverter.withDefaultDictionary()
        let zenz = Self.zenzWeight
        print("HANIWORD_LIVE zenz weight: \(zenz?.path ?? "(なし。Zenzai オンの記録は飛ばす)")")
        var failures: [String] = []
        for zenzOn in [false, true] where !zenzOn || zenz != nil {
            for exact in [false, true] {
                LiveConversionManager.prefersExactReading = exact
                for keys in ["hutuuniutunode", "utunode", "hutuuniutu", "kyouhaiitenkidesune", "watasihagakuseidesu", "kinounoyorunihonnwoyonnda"] {
                    let steps = self.record(keys, english: true, converter: converter, zenz: zenzOn ? zenz : nil)
                    let line = steps.map { $0.marked == $0.target ? $0.marked : "\($0.marked)〈\($0.target)〉" }.joined(separator: " → ")
                    print("HANIWORD_LIVE zenz=\(zenzOn ? 1 : 0) exact=\(exact ? 1 : 0) \(keys): \(line)")
                    print("HANIWORD_LIVE zenz=\(zenzOn ? 1 : 0) exact=\(exact ? 1 : 0) \(keys) candidates: \(self.lastCandidates) enter: \(self.lastEnterText ?? "-") status: \(converter.zenzStatus)")
                    if exact, let last = steps.last {
                        let reading = HaniWordCandidates.katakana(last.target)
                        if keys.hasPrefix("hutuuniutu") && steps.contains(where: { $0.marked.contains("ウツボ") }) {
                            failures.append("zenz=\(zenzOn) \(keys): ライブ変換に ウツボ")
                        }
                        if let first = self.lastCandidates.first, !first.hasSuffix("(\(reading))") {
                            failures.append("zenz=\(zenzOn) \(keys): 候補の 1 番目の読みが違う \(first)")
                        }
                    }
                }
            }
        }
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "\n"))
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
