import AzooKeyUtils
import CustardKit
import KanaKanjiConverterModuleWithDefaultDictionary
import UIKit
import XCTest

@MainActor
final class InputManagerTests: XCTestCase {
    private func withLiveConversion(_ body: () throws -> Void) rethrows {
        @KeyboardSetting(.liveConversion) var liveConversion
        @KeyboardSetting(.markedTextSetting) var markedTextSetting
        let previousLiveConversion = liveConversion
        let previousMarkedTextSetting = markedTextSetting
        liveConversion = true
        markedTextSetting = .disabled
        defer {
            liveConversion = previousLiveConversion
            markedTextSetting = previousMarkedTextSetting
        }
        try body()
    }

    private func makeComposition(prefix: String) -> (InputManager, TextDocumentProxy) {
        let manager = InputManager()
        let proxy = TextDocumentProxy()
        proxy.insertText(prefix)
        manager.setTextDocumentProxy(.mainProxy(proxy))
        // Set up a known live-conversion result without depending on model output.
        manager.input(text: "さくらのはな", requireSetResult: false, inputStyle: .direct)
        let candidate = Candidate(
            text: "桜の花",
            value: -18,
            composingCount: .inputCount(manager.composingText.input.count),
            lastMid: MIDData.一般.mid,
            data: [.init(word: "桜の花", ruby: "サクラノハナ", cid: CIDData.一般名詞.cid, mid: MIDData.一般.mid, value: -18)]
        )
        manager.liveConversionManager.setLastUsedCandidate(candidate)
        manager.displayedTextManager.updateComposingText(composingText: manager.composingText, newLiveConversionText: candidate.text)
        return (manager, proxy)
    }

    func testEnterAfterExternalChangeEndsCompositionWithoutEditingDocument() throws {
        guard #available(iOS 27.0, *) else {
            throw XCTSkip("The external-change workaround applies to iOS 27 and later")
        }
        withLiveConversion {
            for prefix in ["", "今日は"] {
                for position in [0, 1] {
                    for requireSetResult in [true, false] {
                        let (manager, proxy) = makeComposition(prefix: prefix)
                        proxy.adjustTextPosition(byCharacterOffset: position - "桜の花".utf16.count)
                        let before = proxy.documentContextBeforeInput
                        let after = proxy.documentContextAfterInput
                        let edits = proxy.textEditCount

                        _ = manager.enter(shouldModifyDisplayedText: false, requireSetResult: requireSetResult)

                        XCTAssertTrue(manager.composingText.isEmpty)
                        XCTAssertTrue(manager.displayedTextManager.composingText.isEmpty)
                        XCTAssertNil(manager.liveConversionManager.lastUsedCandidate)
                        XCTAssertEqual(proxy.documentContextBeforeInput, before)
                        XCTAssertEqual(proxy.documentContextAfterInput, after)
                        XCTAssertEqual(proxy.textEditCount, edits)
                    }
                }
            }
        }
    }

    func testInputAfterExternalChangeStartsNewComposition() throws {
        guard #available(iOS 27.0, *) else {
            throw XCTSkip("The external-change workaround applies to iOS 27 and later")
        }
        withLiveConversion {
            let (manager, proxy) = makeComposition(prefix: "今日は")
            proxy.adjustTextPosition(byCharacterOffset: -"桜の花".utf16.count)
            _ = manager.enter(shouldModifyDisplayedText: false, requireSetResult: false)

            // Inspect the next composition before conversion so this assertion is
            // independent of dictionary ranking, learning data, and zenzai.
            manager.input(text: "いぬ", requireSetResult: false, inputStyle: .direct)

            XCTAssertEqual(manager.composingText.convertTarget, "いぬ")
            XCTAssertNil(manager.liveConversionManager.lastUsedCandidate)
            XCTAssertEqual(proxy.documentContextBeforeInput, "今日は")
            XCTAssertEqual(proxy.documentContextAfterInput, "桜の花")
        }
    }

    func testLegacyEnterAfterExternalChangePreservesExistingBehavior() throws {
        if #available(iOS 27.0, *) {
            throw XCTSkip("Legacy behavior applies to iOS 26 and earlier")
        }
        withLiveConversion {
            let (manager, proxy) = makeComposition(prefix: "今日は")
            proxy.adjustTextPosition(byCharacterOffset: -"桜の花".utf16.count)
            let before = proxy.documentContextBeforeInput
            let after = proxy.documentContextAfterInput
            let edits = proxy.textEditCount

            _ = manager.enter(shouldModifyDisplayedText: false, requireSetResult: false)

            XCTAssertEqual(manager.composingText.convertTarget, "さくらのはな")
            XCTAssertEqual(manager.displayedTextManager.composingText.convertTarget, "さくらのはな")
            XCTAssertEqual(manager.liveConversionManager.lastUsedCandidate?.text, "桜の花")
            XCTAssertEqual(proxy.documentContextBeforeInput, before)
            XCTAssertEqual(proxy.documentContextAfterInput, after)
            XCTAssertEqual(proxy.textEditCount, edits)
        }
    }

    /// HaniWord: 英語の面で打った字は入力中 (下線つき) にならず、そのまま入力欄に入る。大文字・小文字の切り替えは入力欄の左の 1 字に当たる
    func testEnglishFaceInsertsDirectly() {
        withLiveConversion {
            let manager = InputManager()
            let proxy = TextDocumentProxy()
            manager.setTextDocumentProxy(.mainProxy(proxy))
            manager.setKeyboardLanguage(.en_US)
            for letter in ["p", "e", "n"] {
                manager.input(text: letter, inputStyle: .direct)
                XCTAssertTrue(manager.composingText.isEmpty)
                XCTAssertTrue(manager.displayedTextManager.composingText.isEmpty)
            }
            XCTAssertEqual(proxy.documentContextBeforeInput, "pen")
            manager.changeCharacter(behavior: .default, inputStyle: .direct)
            XCTAssertEqual(proxy.documentContextBeforeInput, "peN")
            manager.deleteBackward(convertTargetCount: 1)
            XCTAssertEqual(proxy.documentContextBeforeInput, "pe")
            // 英字でない字には何もしない
            manager.input(text: "3", inputStyle: .direct)
            manager.changeCharacter(behavior: .default, inputStyle: .direct)
            XCTAssertEqual(proxy.documentContextBeforeInput, "pe3")
        }
    }

    /// HaniWord: 日本語の入力中に英語の面へ移って打つと、前の字が確定してから英字が入る
    func testEnglishFaceCommitsJapaneseFirst() {
        withLiveConversion {
            let (manager, proxy) = makeComposition(prefix: "今日は")
            manager.setKeyboardLanguage(.en_US)
            manager.input(text: "a", inputStyle: .direct)
            XCTAssertTrue(manager.composingText.isEmpty)
            XCTAssertEqual(proxy.documentContextBeforeInput, "今日は桜の花a")
        }
    }

    /// HaniWord: 候補を選んだ確定を、確定する前の入力中に戻す (全部の確定)
    func testRestoreFullCommit() throws {
        try withLiveConversion {
            let (manager, proxy) = makeComposition(prefix: "今日は")
            let candidate = try XCTUnwrap(manager.liveConversionManager.lastUsedCandidate)
            manager.complete(candidate: candidate)
            XCTAssertEqual(proxy.documentContextBeforeInput, "今日は桜の花")
            let commit = try XCTUnwrap(manager.lastCandidateCommit)
            XCTAssertTrue(manager.canRestore(commit))
            manager.restoreComposition(commit, requireSetResult: false, inputStyle: .direct)
            XCTAssertEqual(manager.composingText.convertTarget, "さくらのはな")
            XCTAssertEqual(proxy.documentContextBeforeInput, "今日は")
            XCTAssertNil(manager.lastCandidateCommit)
        }
    }

    /// HaniWord: 頭の文節だけの確定も、残りの入力中の字と合わせて戻す
    func testRestorePartialCommit() throws {
        try withLiveConversion {
            let (manager, proxy) = makeComposition(prefix: "今日は")
            manager.complete(candidate: Candidate(
                text: "桜",
                value: -9,
                composingCount: .inputCount(3),
                lastMid: MIDData.一般.mid,
                data: [.init(word: "桜", ruby: "サクラ", cid: CIDData.一般名詞.cid, mid: MIDData.一般.mid, value: -9)]
            ))
            XCTAssertEqual(manager.composingText.convertTarget, "のはな")
            let commit = try XCTUnwrap(manager.lastCandidateCommit)
            XCTAssertTrue(manager.canRestore(commit))
            manager.restoreComposition(commit, requireSetResult: false, inputStyle: .direct)
            XCTAssertEqual(manager.composingText.convertTarget, "さくらのはな")
            XCTAssertEqual(proxy.documentContextBeforeInput, "今日は")
            XCTAssertEqual(proxy.documentContextAfterInput, "")
        }
    }

    /// HaniWord: 確定のあとに打った・カーソルを動かした・英語の面に移ったあとは戻さない
    func testRestoreOnlyWithoutChanges() throws {
        try withLiveConversion {
            @MainActor func committed() throws -> (InputManager, TextDocumentProxy, InputManager.CandidateCommit) {
                let (manager, proxy) = makeComposition(prefix: "今日は")
                manager.complete(candidate: try XCTUnwrap(manager.liveConversionManager.lastUsedCandidate))
                return (manager, proxy, try XCTUnwrap(manager.lastCandidateCommit))
            }
            let typed = try committed()
            typed.0.input(text: "いぬ", requireSetResult: false, inputStyle: .direct)
            XCTAssertFalse(typed.0.canRestore(typed.2))
            let moved = try committed()
            moved.1.adjustTextPosition(byCharacterOffset: -1)
            XCTAssertFalse(moved.0.canRestore(moved.2))
            let english = try committed()
            english.0.setKeyboardLanguage(.en_US)
            XCTAssertFalse(english.0.canRestore(english.2))
        }
    }

    private final class TextDocumentProxy: NSObject, UITextDocumentProxy {
        private var text = ""
        private var cursor = 0
        private(set) var textEditCount = 0
        var documentIdentifier = UUID()
        var documentInputMode: UITextInputMode? { nil }
        var selectedText: String? { nil }
        var hasText: Bool { !text.isEmpty }
        var documentContextBeforeInput: String? { (text as NSString).substring(to: cursor) }
        var documentContextAfterInput: String? { (text as NSString).substring(from: cursor) }

        func insertText(_ insertedText: String) {
            text = documentContextBeforeInput! + insertedText + documentContextAfterInput!
            cursor += insertedText.utf16.count
            textEditCount += 1
        }

        func deleteBackward() {
            let before = String(documentContextBeforeInput!.dropLast())
            text = before + documentContextAfterInput!
            cursor = before.utf16.count
            textEditCount += 1
        }

        func adjustTextPosition(byCharacterOffset offset: Int) {
            cursor = max(0, min(cursor + offset, text.utf16.count))
        }

        func setMarkedText(_ markedText: String, selectedRange: NSRange) {
            XCTFail("Marked text is disabled for these tests")
        }

        func unmarkText() {}
    }
}
