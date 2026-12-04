import KanaKanjiConverterModule
import KeyboardExtensionUtils
import UIKit
import XCTest

/// HaniWord: キーボードを下げて戻したあと、文書に残った下線の字 (marked text) が、続く改行や字に置き換えられて消えないか。
/// 入力欄の代わり (HostProxy) は UIKit と同じく、下線の字があるときの insertText・setMarkedText はその字を置き換える。
@MainActor
final class HaniWordStaleMarkedTextTests: XCTestCase {
    private final class HostProxy: NSObject, UITextDocumentProxy {
        /// 閉じたあとのように、キーボードからの書き込みが届かない
        var detached = false
        private(set) var committedText = ""
        private(set) var markedText: String?
        private(set) var unmarkCalls = 0
        var documentIdentifier = UUID()
        var documentInputMode: UITextInputMode? { nil }
        var selectedText: String? { nil }
        var hasText: Bool { !committedText.isEmpty || markedText != nil }
        var documentContextBeforeInput: String? { committedText + (markedText ?? "") }
        var documentContextAfterInput: String? { "" }
        func insertText(_ text: String) {
            guard !detached else { return }
            markedText = nil
            committedText += text
        }
        func deleteBackward() {
            guard !detached else { return }
            if markedText != nil {
                markedText = nil
            } else if !committedText.isEmpty {
                committedText.removeLast()
            }
        }
        func adjustTextPosition(byCharacterOffset offset: Int) {}
        func setMarkedText(_ markedText: String, selectedRange: NSRange) {
            guard !detached else { return }
            self.markedText = markedText.isEmpty ? nil : markedText
        }
        func unmarkText() {
            guard !detached else { return }
            unmarkCalls += 1
            if let markedText {
                committedText += markedText
                self.markedText = nil
            }
        }
    }

    private func composing(_ text: String) -> ComposingText {
        var composing = ComposingText()
        composing.insertAtCursorPosition(text, inputStyle: .direct)
        return composing
    }

    /// 作者の報告の形: 打つ → 下げる (書き込みが届かない間に中が空になる) → 戻す → 改行。直しのあとは下線の字が残って確定し、改行が足される
    func testNewlineAfterHideAndShowKeepsMarkedText() {
        let host = HostProxy()
        let displayed = DisplayedTextManager(isLiveConversionEnabled: true, isMarkedTextEnabled: true)
        displayed.setTextDocumentProxy(.mainProxy(host))
        displayed.updateComposingText(composingText: composing("きょうは"), newLiveConversionText: "今日は")
        XCTAssertEqual(host.markedText, "今日は")
        // 下げる: 閉じる時の書き込みは届かず、中だけ空になる
        host.detached = true
        displayed.stopComposition()
        host.detached = false
        XCTAssertEqual(host.markedText, "今日は", "文書には下線の字が残っている")
        // 戻して改行 (中が空なので、直に字を入れる前に下線を外す)
        displayed.unmarkStaleMarkedText()
        displayed.insertText("\n")
        XCTAssertEqual(host.committedText, "今日は\n")
        XCTAssertNil(host.markedText)
    }

    /// 直しが無いときの形 (改行が下線の字を置き換えて消す)。上の試験が意味のある形かを確かめる
    func testWithoutUnmarkTheNewlineReplacesMarkedText() {
        let host = HostProxy()
        let displayed = DisplayedTextManager(isLiveConversionEnabled: true, isMarkedTextEnabled: true)
        displayed.setTextDocumentProxy(.mainProxy(host))
        displayed.updateComposingText(composingText: composing("きょうは"), newLiveConversionText: "今日は")
        host.detached = true
        displayed.stopComposition()
        host.detached = false
        displayed.insertText("\n")
        XCTAssertEqual(host.committedText, "\n")
    }

    /// 入力中 (中に字がある) は外さない。下線の字が無ければ何も変わらない
    func testDoesNothingWhileComposingOrWithoutMarkedText() {
        let host = HostProxy()
        let displayed = DisplayedTextManager(isLiveConversionEnabled: true, isMarkedTextEnabled: true)
        displayed.setTextDocumentProxy(.mainProxy(host))
        displayed.updateComposingText(composingText: composing("ね"), newLiveConversionText: nil)
        displayed.unmarkStaleMarkedText()
        XCTAssertEqual(host.markedText, "ね")
        XCTAssertEqual(host.unmarkCalls, 0)

        let plain = HostProxy()
        let idle = DisplayedTextManager(isLiveConversionEnabled: true, isMarkedTextEnabled: true)
        idle.setTextDocumentProxy(.mainProxy(plain))
        idle.insertText("abc")
        idle.unmarkStaleMarkedText()
        XCTAssertEqual(plain.committedText, "abc")
        XCTAssertNil(plain.markedText)
    }

    /// 「入力中のテキストを保護」がオフのときは下線を使わないので、何もしない
    func testMarkedTextDisabled() {
        let host = HostProxy()
        let displayed = DisplayedTextManager(isLiveConversionEnabled: true, isMarkedTextEnabled: false)
        displayed.setTextDocumentProxy(.mainProxy(host))
        displayed.unmarkStaleMarkedText()
        XCTAssertEqual(host.unmarkCalls, 0)
    }
}
