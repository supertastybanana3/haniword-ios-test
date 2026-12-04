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
        XCTAssertFalse(displayed.hasOwnMarkedText, "閉じたあとは、キーボードは自分の下線の字を持っていないと見る")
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

    /// 外す知らせが入力欄に遅れて届く入力欄の代わり (外す知らせは、次に下線の字を置いたあとで効く)
    private final class LateUnmarkHostProxy: NSObject, UITextDocumentProxy {
        /// 外す知らせが、そのあと何回目の下線の字の置き直しのあとで効くか
        let delay: Int
        init(delay: Int = 1, committedText: String = "") {
            self.delay = delay
            self.committedText = committedText
        }
        private(set) var committedText = ""
        private(set) var markedText: String?
        private var pendingUnmark = 0
        var documentIdentifier = UUID()
        var documentInputMode: UITextInputMode? { nil }
        var selectedText: String? { nil }
        var hasText: Bool { !committedText.isEmpty || markedText != nil }
        var documentContextBeforeInput: String? { committedText + (markedText ?? "") }
        var documentContextAfterInput: String? { "" }
        func insertText(_ text: String) {
            markedText = nil
            committedText += text
        }
        func deleteBackward() {}
        func adjustTextPosition(byCharacterOffset offset: Int) {}
        func setMarkedText(_ markedText: String, selectedRange: NSRange) {
            self.markedText = markedText.isEmpty ? nil : markedText
            if pendingUnmark > 0 {
                pendingUnmark -= 1
                if pendingUnmark == 0 {
                    applyUnmark()
                }
            }
        }
        func unmarkText() {
            pendingUnmark = delay
        }
        private func applyUnmark() {
            if let markedText {
                committedText += markedText
                self.markedText = nil
            }
        }
    }

    /// 遅れて効く入力欄に、確定済みの字 (before) のあとで keys を打つ。unmarkAtStart は 1204u の「新しい入力の最初の字の前に外す」
    private func typeOnLateHost(_ keys: String, before: String = "", delay: Int = 1, unmarkAtStart: Bool) -> (committed: String, marked: String?) {
        let host = LateUnmarkHostProxy(delay: delay, committedText: before)
        let displayed = DisplayedTextManager(isLiveConversionEnabled: false, isMarkedTextEnabled: true)
        displayed.setTextDocumentProxy(.mainProxy(host))
        var composing = ComposingText()
        for (index, key) in keys.enumerated() {
            if index == 0 && unmarkAtStart {
                displayed.unmarkStaleMarkedText()
            }
            composing.insertAtCursorPosition(String(key), inputStyle: .roman2kana)
            displayed.updateComposingText(composingText: composing, newLiveConversionText: nil)
        }
        return (host.committedText, host.markedText)
    }

    /// 1204u の不具合の型: 新しい入力の最初の字の前に外す知らせを出すと、それが遅れて効いたとき頭の字を確定し、
    /// 頭の字が残ったまま同じ字から始まる入力が続く。今の作りは新しい入力の前には外さない
    func testUnmarkJustBeforeTypingCommitsFirstLetterWhenItArrivesLate() {
        // 文の頭の子音 (k＋きょうは)
        XCTAssertEqual(typeOnLateHost("kyouha", unmarkAtStart: true).committed, "k")
        XCTAssertEqual(typeOnLateHost("kyouha", unmarkAtStart: false).committed, "")
        XCTAssertEqual(typeOnLateHost("kyouha", unmarkAtStart: false).marked, "きょうは")
    }

    /// 作者の報告の型 A〜D (字の中身は自作): 確定の直後・英字の語の直後の 1 打鍵目、母音で始まる語、遅れが 2 打鍵ぶん
    func testReportedLeakShapes() {
        // A: 英字の語のあとの助詞の頭の子音 (chat＋w＋を)
        let a = typeOnLateHost("wo", before: "chat", unmarkAtStart: true)
        XCTAssertEqual(a.committed, "chatw")
        XCTAssertEqual(a.marked, "を")
        XCTAssertEqual(typeOnLateHost("wo", before: "chat", unmarkAtStart: false).committed, "chat")
        // B: 確定のあとの新しい語の頭の子音 (今日は、＋d＋でんしゃ)
        let b = typeOnLateHost("densha", before: "今日は、", unmarkAtStart: true)
        XCTAssertEqual(b.committed, "今日は、d")
        XCTAssertEqual(typeOnLateHost("densha", before: "今日は、", unmarkAtStart: false).committed, "今日は、")
        // C: 母音で始まる語は、かな 1 字が二重 (お＋おこのみ)
        let c = typeOnLateHost("okonomi", unmarkAtStart: true)
        XCTAssertEqual(c.committed, "お")
        XCTAssertEqual(c.marked, "おこのみ")
        XCTAssertEqual(typeOnLateHost("okonomi", unmarkAtStart: false).committed, "")
        // D: 遅れが 2 打鍵ぶん (頭の 2 打鍵が漏れる)
        let d = typeOnLateHost("puroguramu", delay: 2, unmarkAtStart: true)
        XCTAssertEqual(d.committed, "ぷ")
        XCTAssertEqual(d.marked, "ぷろぐらむ")
        let fixed = typeOnLateHost("puroguramu", delay: 2, unmarkAtStart: false)
        XCTAssertEqual(fixed.committed, "")
        XCTAssertEqual(fixed.marked, "ぷろぐらむ")
    }

    /// カーソルの位置を持ち、外す知らせが遅れて効くと、カーソルを知らせを出した時の位置 (古い位置) へ戻す入力欄の代わり
    private final class StaleCursorHostProxy: NSObject, UITextDocumentProxy {
        private var text: [Character] = []
        private var cursor = 0
        private var marked: Range<Int>?
        private var pendingUnmark = 0
        private var cursorWhenUnmarkSent = 0
        var documentIdentifier = UUID()
        var documentInputMode: UITextInputMode? { nil }
        var selectedText: String? { nil }
        var hasText: Bool { !text.isEmpty }
        var documentContextBeforeInput: String? { String(text[..<cursor]) }
        var documentContextAfterInput: String? { String(text[cursor...]) }
        var wholeText: String { String(text) }
        var cursorOffset: Int { cursor }
        func insertText(_ string: String) {
            let range = marked ?? cursor..<cursor
            text.replaceSubrange(range, with: Array(string))
            cursor = range.lowerBound + string.count
            marked = nil
        }
        func deleteBackward() {}
        func adjustTextPosition(byCharacterOffset offset: Int) {}
        func setMarkedText(_ markedText: String, selectedRange: NSRange) {
            let range = marked ?? cursor..<cursor
            text.replaceSubrange(range, with: Array(markedText))
            marked = markedText.isEmpty ? nil : range.lowerBound..<(range.lowerBound + markedText.count)
            cursor = range.lowerBound + selectedRange.location
            if pendingUnmark > 0 {
                pendingUnmark -= 1
                if pendingUnmark == 0 {
                    marked = nil
                    cursor = min(cursorWhenUnmarkSent, text.count)
                }
            }
        }
        func unmarkText() {
            pendingUnmark = 1
            cursorWhenUnmarkSent = cursor
        }
    }

    /// 作者の報告の型 F: 行の打ち始めで漏れた字がカーソルの直後 (右) に残り、そのあとの字はみなその前 (左) に入る。
    /// 遅れて効いた外す知らせが、カーソルを漏れた字を入れる前の位置へ戻すため。今の作りは新しい入力の前には外さない
    func testLeakWithStaleCursorPutsLetterAfterText() {
        func type(_ keys: String, unmarkAtStart: Bool) -> (text: String, cursor: Int) {
            let host = StaleCursorHostProxy()
            let displayed = DisplayedTextManager(isLiveConversionEnabled: false, isMarkedTextEnabled: true)
            displayed.setTextDocumentProxy(.mainProxy(host))
            var composing = ComposingText()
            for (index, key) in keys.enumerated() {
                if index == 0 && unmarkAtStart {
                    displayed.unmarkStaleMarkedText()
                }
                composing.insertAtCursorPosition(String(key), inputStyle: .roman2kana)
                displayed.updateComposingText(composingText: composing, newLiveConversionText: nil)
            }
            return (host.wholeText, host.cursorOffset)
        }
        let broken = type("kyouha", unmarkAtStart: true)
        XCTAssertEqual(broken.text, "きょうはk", "漏れた k がカーソルの右に残り、あとの字はその左に入る (1204u の型 F)")
        XCTAssertEqual(broken.cursor, 4)
        let fixed = type("kyouha", unmarkAtStart: false)
        XCTAssertEqual(fixed.text, "きょうは")
        XCTAssertEqual(fixed.cursor, 4)
    }

    /// キーボードが自分で下線の字を置いている間は、外さない (中の入力中の字が空に見える道でも)
    func testDoesNotUnmarkOwnMarkedText() {
        let host = HostProxy()
        let displayed = DisplayedTextManager(isLiveConversionEnabled: true, isMarkedTextEnabled: true)
        displayed.setTextDocumentProxy(.mainProxy(host))
        // 入力中の字は空で、見せている字だけがある (1 段目の左のキーの入力の道の見せ方)
        displayed.updateComposingText(composingText: ComposingText(), newLiveConversionText: "か")
        XCTAssertTrue(displayed.hasOwnMarkedText)
        displayed.unmarkStaleMarkedText()
        XCTAssertEqual(host.unmarkCalls, 0)
        XCTAssertEqual(host.markedText, "か")
        // 確定すると印は下りる
        displayed.updateComposingText(composingText: ComposingText(), completedPrefix: "か", isSelected: false)
        XCTAssertFalse(displayed.hasOwnMarkedText)
        XCTAssertEqual(host.committedText, "か")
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
