import KanaKanjiConverterModule
import KeyboardExtensionUtils
import UIKit
import XCTest

/// HaniWord: 入力中に入力欄から届いた知らせが、自分の下線の字の書き込みの知らせ (iPadOS 27 の形) かの見分け。
/// iPadOS 27.2 の実機 (12-05) では、入力中の左の文脈に下線の字が入らなかった。入力中にも知らせを送る欄では、自分の書き込みの知らせが
/// 「前と後が同じ・左は書く前のまま」で届き、今までは欄の側の変化と読んで入力を終え、打ち始めの字が確定して残っていた見込み
@MainActor
final class HaniWordOwnMarkedEchoTests: XCTestCase {
    /// 入力欄の代わり。includesMarkedInContext が false なら iPadOS 27 の形 (左の文脈に下線の字を入れない)
    private final class HostProxy: NSObject, UITextDocumentProxy {
        let includesMarkedInContext: Bool
        var committedText = ""
        var markedText: String?
        init(includesMarkedInContext: Bool) {
            self.includesMarkedInContext = includesMarkedInContext
        }
        var documentIdentifier = UUID()
        var documentInputMode: UITextInputMode? { nil }
        var selectedText: String? { nil }
        var hasText: Bool { !committedText.isEmpty || markedText != nil }
        var documentContextBeforeInput: String? { includesMarkedInContext ? committedText + (markedText ?? "") : committedText }
        var documentContextAfterInput: String? { "" }
        func insertText(_ text: String) {
            markedText = nil
            committedText += text
        }
        func deleteBackward() {
            if markedText != nil {
                markedText = nil
            } else if !committedText.isEmpty {
                committedText.removeLast()
            }
        }
        func adjustTextPosition(byCharacterOffset offset: Int) {}
        func setMarkedText(_ markedText: String, selectedRange: NSRange) {
            self.markedText = markedText.isEmpty ? nil : markedText
        }
        func unmarkText() {
            if let markedText {
                committedText += markedText
                self.markedText = nil
            }
        }
        /// 欄が自分で下線の字を確定した
        func hostCommits() {
            unmarkText()
        }
    }

    private func type(_ text: String, into displayed: DisplayedTextManager) {
        var composing = ComposingText()
        for character in text {
            composing.insertAtCursorPosition(String(character), inputStyle: .direct)
            displayed.updateComposingText(composingText: composing, newLiveConversionText: nil)
        }
    }

    private func state(_ host: HostProxy) -> ObservedTextState {
        ObservedTextState(left: host.documentContextBeforeInput ?? "", center: "", right: "")
    }

    /// iPadOS 27 の形: 自分の書き込みの知らせ (前と後が同じ) は自分のもの。欄が確定したとき (左が下線の字の分だけ増える) は違う
    func testEchoInIPadOS27Form() {
        let host = HostProxy(includesMarkedInContext: false)
        host.committedText = "あいう"
        let displayed = DisplayedTextManager(isLiveConversionEnabled: false, isMarkedTextEnabled: true)
        displayed.setTextDocumentProxy(.mainProxy(host))
        type("かき", into: displayed)
        let now = state(host)
        XCTAssertEqual(now.left, "あいう")
        XCTAssertTrue(displayed.isEchoOfOwnMarkedText(before: now, after: now))
        XCTAssertEqual(displayed.shownMarkedText, "かき")
        // 欄が下線の字を確定: 左が「あいうかき」になる
        let before = state(host)
        host.hostCommits()
        XCTAssertFalse(displayed.isEchoOfOwnMarkedText(before: before, after: state(host)))
        XCTAssertFalse(displayed.isEchoOfOwnMarkedText(before: state(host), after: state(host)))
    }

    /// 前の形 (左に下線の字を含める欄) では、この見分けは使わない (自分の書き込みの知らせは今までの覚え方で合う)
    func testNoEchoInContextIncludingMarkedText() {
        let host = HostProxy(includesMarkedInContext: true)
        host.committedText = "あいう"
        let displayed = DisplayedTextManager(isLiveConversionEnabled: false, isMarkedTextEnabled: true)
        displayed.setTextDocumentProxy(.mainProxy(host))
        type("かき", into: displayed)
        let now = state(host)
        XCTAssertEqual(now.left, "あいうかき")
        XCTAssertFalse(displayed.isEchoOfOwnMarkedText(before: now, after: now))
    }

    /// 入力を終えたあと・入れたあとは、自分の書き込みの覚えを消す
    func testEchoForgottenAfterComposition() {
        let host = HostProxy(includesMarkedInContext: false)
        let displayed = DisplayedTextManager(isLiveConversionEnabled: false, isMarkedTextEnabled: true)
        displayed.setTextDocumentProxy(.mainProxy(host))
        type("か", into: displayed)
        XCTAssertNotNil(displayed.lastOwnMarkedWrite)
        displayed.updateComposingText(composingText: ComposingText(), completedPrefix: "か", isSelected: false)
        displayed.stopComposition()
        XCTAssertNil(displayed.lastOwnMarkedWrite)
        XCTAssertFalse(displayed.isEchoOfOwnMarkedText(before: state(host), after: state(host)))
        // 選んでいる字 (center) がある知らせは自分の書き込みでない
        type("さ", into: displayed)
        let selected = ObservedTextState(left: host.committedText, center: "x", right: "")
        XCTAssertFalse(displayed.isEchoOfOwnMarkedText(before: selected, after: selected))
    }
}
