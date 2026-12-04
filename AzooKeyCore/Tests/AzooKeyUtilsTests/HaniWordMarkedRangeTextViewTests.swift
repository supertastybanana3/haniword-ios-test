import KanaKanjiConverterModule
import KeyboardExtensionUtils
import UIKit
import XCTest

/// HaniWord: 前後に字がある所へ打ったとき、下線 (marked text) が打った字だけにかかるか。
/// 本物の UITextView (メモと同じ UIKit の入力欄) に、キーボードと同じ呼び出しの順 (DisplayedTextManager) で書いて、markedTextRange を見る。
/// 記録は HANIWORD_MARKED_RANGE の行
@MainActor
final class HaniWordMarkedRangeTextViewTests: XCTestCase {
    private var window: UIWindow?

    /// キーボードからの呼び出しを、そのまま UITextView (UITextInput) に渡す (入力欄の側の動きは UIKit のもの)
    private final class TextViewProxy: NSObject, UITextDocumentProxy {
        private let input: UITextView
        init(_ input: UITextView) {
            self.input = input
        }
        var documentIdentifier = UUID()
        var documentInputMode: UITextInputMode? { nil }
        var hasText: Bool { input.hasText }
        private func text(from: UITextPosition, to: UITextPosition) -> String? {
            input.textRange(from: from, to: to).flatMap { input.text(in: $0) }
        }
        var documentContextBeforeInput: String? {
            guard let selection = input.selectedTextRange else { return nil }
            return text(from: input.beginningOfDocument, to: selection.start)
        }
        var documentContextAfterInput: String? {
            guard let selection = input.selectedTextRange else { return nil }
            return text(from: selection.end, to: input.endOfDocument)
        }
        var selectedText: String? {
            guard let selection = input.selectedTextRange, !selection.isEmpty else { return nil }
            return input.text(in: selection)
        }
        func insertText(_ text: String) { input.insertText(text) }
        func deleteBackward() { input.deleteBackward() }
        func adjustTextPosition(byCharacterOffset offset: Int) {
            if let range = input.selectedTextRange, let position = input.position(from: range.start, offset: offset) {
                input.selectedTextRange = input.textRange(from: position, to: position)
            }
        }
        func setMarkedText(_ markedText: String, selectedRange: NSRange) { input.setMarkedText(markedText, selectedRange: selectedRange) }
        func unmarkText() { input.unmarkText() }
    }

    private func makeTextView(text: String, cursor: Int) -> UITextView {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window: UIWindow = if let scene { UIWindow(windowScene: scene) } else { UIWindow(frame: .zero) }
        window.frame = CGRect(x: 0, y: 0, width: 600, height: 400)
        let controller = UIViewController()
        window.rootViewController = controller
        window.makeKeyAndVisible()
        let textView = UITextView(frame: CGRect(x: 0, y: 0, width: 600, height: 400))
        textView.inputView = UIView()
        textView.text = text
        controller.view.addSubview(textView)
        textView.becomeFirstResponder()
        if let position = textView.position(from: textView.beginningOfDocument, offset: cursor) {
            textView.selectedTextRange = textView.textRange(from: position, to: position)
        }
        self.window = window
        return textView
    }

    override func tearDown() async throws {
        window?.isHidden = true
        window = nil
    }

    private func markedRange(_ textView: UITextView) -> (start: Int, length: Int)? {
        guard let range = textView.markedTextRange else {
            return nil
        }
        let start = textView.offset(from: textView.beginningOfDocument, to: range.start)
        let length = textView.offset(from: range.start, to: range.end)
        return (start, length)
    }

    private func type(_ keys: String, into displayed: DisplayedTextManager, liveText: ((String) -> String?)? = nil) {
        var composing = ComposingText()
        for key in keys {
            composing.insertAtCursorPosition(String(key), inputStyle: .roman2kana)
            displayed.updateComposingText(composingText: composing, newLiveConversionText: liveText?(composing.convertTarget))
        }
    }

    /// 文の途中 (後ろに字がある所) に打つ。キーボードを出した時の外す知らせ (1204u から) のあり・なしと、ライブ変換のあり・なし
    func testMarkedRangeCoversOnlyTypedTextWhenInsertingMidSentence() {
        let before = "あいうえお。"
        let after = "かきくけこ。さしすせそ"
        for (unmarkAtAppear, live) in [(false, false), (true, false), (false, true), (true, true)] {
            let textView = makeTextView(text: before + after, cursor: before.count)
            let proxy = TextViewProxy(textView)
            let displayed = DisplayedTextManager(isLiveConversionEnabled: live, isMarkedTextEnabled: true)
            displayed.setTextDocumentProxy(.mainProxy(proxy))
            if unmarkAtAppear {
                displayed.unmarkStaleMarkedText()
            }
            type("kyouha", into: displayed, liveText: live ? { $0 == "きょうは" ? "今日は" : nil } : nil)
            let shown = live ? "今日は" : "きょうは"
            let range = markedRange(textView)
            print("HANIWORD_MARKED_RANGE unmarkAtAppear=\(unmarkAtAppear) live=\(live) text=\(textView.text ?? "") marked=\(range.map { "\($0.start)+\($0.length)" } ?? "nil")")
            XCTAssertEqual(textView.text, before + shown + after)
            XCTAssertEqual(range?.start, before.count)
            XCTAssertEqual(range?.length, shown.count, "下線は打った字だけ (後ろの字にかからない)")
            // 確定して、続けてもう 1 語
            displayed.updateComposingText(composingText: ComposingText(), completedPrefix: shown, isSelected: false)
            displayed.stopComposition()
            XCTAssertNil(markedRange(textView))
            type("ame", into: displayed)
            let second = markedRange(textView)
            print("HANIWORD_MARKED_RANGE second unmarkAtAppear=\(unmarkAtAppear) live=\(live) text=\(textView.text ?? "") marked=\(second.map { "\($0.start)+\($0.length)" } ?? "nil")")
            XCTAssertEqual(second?.start, before.count + shown.count)
            XCTAssertEqual(second?.length, 2)
            textView.resignFirstResponder()
            window?.isHidden = true
        }
    }

    /// 改行・空白を直に入れる前の外す知らせ (1204u から) のあとに、文の途中で打つ
    func testDirectInsertThenTypeMidSentence() {
        let before = "あいう"
        let after = "えおか"
        let textView = makeTextView(text: before + after, cursor: before.count)
        let proxy = TextViewProxy(textView)
        let displayed = DisplayedTextManager(isLiveConversionEnabled: false, isMarkedTextEnabled: true)
        displayed.setTextDocumentProxy(.mainProxy(proxy))
        displayed.unmarkStaleMarkedText()
        displayed.insertText(" ")
        type("neko", into: displayed)
        let range = markedRange(textView)
        print("HANIWORD_MARKED_RANGE direct text=\(textView.text ?? "") marked=\(range.map { "\($0.start)+\($0.length)" } ?? "nil")")
        XCTAssertEqual(textView.text, before + " ねこ" + after)
        XCTAssertEqual(range?.start, before.count + 1)
        XCTAssertEqual(range?.length, 2)
    }
}
