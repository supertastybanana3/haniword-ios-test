import AzooKeyUtils
import KanaKanjiConverterModuleWithDefaultDictionary
@testable import KeyboardViews
import UIKit
import XCTest

/// HaniWord: 手が止まったあとの AI の清書を画面と別の糸で走らせる形 (InputManager.refineInBackground) を、本物の InputManager で見る。
/// - 候補の列を送っている間は一覧を替えない。送り終わったら清書を入れる
/// - 次のキーが先に来たら、清書を入れてから進む。答えは画面の糸で清書したときと同じ
/// - 清書の間、画面の糸が止まらない (記録は HANIWORD_REFINE の行)
@MainActor
final class HaniWordBackgroundRefineTests: XCTestCase {
    private final class TextDocumentProxy: NSObject, UITextDocumentProxy {
        private var text = ""
        private var cursor = 0
        var documentIdentifier = UUID()
        var documentInputMode: UITextInputMode? { nil }
        var selectedText: String? { nil }
        var hasText: Bool { !text.isEmpty }
        var documentContextBeforeInput: String? { (text as NSString).substring(to: cursor) }
        var documentContextAfterInput: String? { (text as NSString).substring(from: cursor) }

        func insertText(_ insertedText: String) {
            text = documentContextBeforeInput! + insertedText + documentContextAfterInput!
            cursor += insertedText.utf16.count
        }

        func deleteBackward() {
            let before = String(documentContextBeforeInput!.dropLast())
            text = before + documentContextAfterInput!
            cursor = before.utf16.count
        }

        func adjustTextPosition(byCharacterOffset offset: Int) {
            cursor = max(0, min(cursor + offset, text.utf16.count))
        }

        func setMarkedText(_ markedText: String, selectedRange: NSRange) {}
        func unmarkText() {}
    }

    /// 候補の一覧を受け取る所 (画面の代わり)
    private final class Screen {
        private(set) var model = ResultModel()
        private(set) var updates = 0

        func update(_ body: (inout ResultModel) -> Void) {
            body(&self.model)
            self.updates += 1
        }

        var texts: [String] {
            self.model.resultData.map { ($0.candidate as? Candidate)?.text ?? "" }
        }
    }

    @MainActor private struct Keyboard {
        let manager = InputManager()
        let proxy = TextDocumentProxy()
        let screen = Screen()
        let scroll = HaniWordCandidateScroll()

        init() {
            self.manager.setTextDocumentProxy(.mainProxy(self.proxy))
            self.manager.setCandidateScroll(self.scroll)
            let screen = self.screen
            self.manager.setUpdateResult { screen.update($0) }
        }
    }

    private static let sentences = ["あさはやくえきまえでまっています", "あたらしいかさをかったかえりみち", "このへやはとてもしずかですね"]

    private func pause(_ milliseconds: UInt64) async throws {
        try await Task.sleep(nanoseconds: milliseconds * 1_000_000)
    }

    private func wait(for updates: Int, on screen: Screen, seconds: Double = 30) async throws {
        let limit = Date().addingTimeInterval(seconds)
        while screen.updates < updates, Date() < limit {
            try await self.pause(10)
        }
    }

    private func withSettings(_ body: @MainActor () async throws -> Void) async throws {
        @KeyboardSetting(.zenzaiEnable) var zenzaiOn
        @KeyboardSetting(.liveConversion) var liveConversion
        @KeyboardSetting(.markedTextSetting) var markedTextSetting
        @KeyboardSetting(.haniwordNeighborKeyCandidates) var neighbor
        let before = (zenzaiOn, liveConversion, markedTextSetting, neighbor)
        (zenzaiOn, liveConversion, markedTextSetting, neighbor) = (true, true, .disabled, false)
        defer {
            (zenzaiOn, liveConversion, markedTextSetting, neighbor) = before
        }
        // 重みはキーボードの部品の中にある (試験を載せるアプリには無い)
        InputManager.zenzDirectoryURL = Bundle.main.bundleURL.appendingPathComponent("PlugIns/Keyboard.appex", isDirectory: true)
        let weight = InputManager.zenzSmallWeightURL
        let size = (try? FileManager.default.attributesOfItem(atPath: weight.path)[.size] as? NSNumber)?.intValue ?? -1
        print("HANIWORD_REFINE weight size=\(size)")
        try XCTSkipIf(size < 1_000_000, "zenz の重みが無い")
        InputManager().preloadZenzIfEnabled()
        let limit = Date().addingTimeInterval(60)
        while !HaniWordAIStatus.shared.loaded, Date() < limit {
            try await self.pause(50)
        }
        XCTAssertTrue(HaniWordAIStatus.shared.loaded, "zenz の重みを読めない")
        try await body()
    }

    func testListStaysWhileCandidatesAreScrolled() async throws {
        try await self.withSettings {
            let keyboard = Keyboard()
            keyboard.manager.input(text: Self.sentences[0], inputStyle: .direct)
            XCTAssertEqual(keyboard.screen.updates, 1)
            keyboard.scroll.setMoving(true, in: .row)
            try await self.pause(1500)
            XCTAssertEqual(keyboard.screen.updates, 1, "送っている間に一覧が替わった")
            // 指を離しても、先頭から離れた所を見ている間は替えない
            keyboard.scroll.setOffset(300, in: .row)
            keyboard.scroll.setMoving(false, in: .row)
            try await self.pause(500)
            XCTAssertEqual(keyboard.screen.updates, 1, "先頭から離れた所を見ている間に一覧が替わった")
            keyboard.scroll.setOffset(0, in: .row)
            try await self.wait(for: 2, on: keyboard.screen)
            XCTAssertEqual(keyboard.screen.updates, 2, "送り終わっても清書が入らない")
        }
    }

    func testSameListAsRefiningOnMainThread() async throws {
        try await self.withSettings {
            for sentence in Self.sentences {
                var lists: [[String]] = []
                for background in [true, false] {
                    InputManager.refinesInBackground = background
                    defer {
                        InputManager.refinesInBackground = true
                    }
                    let keyboard = Keyboard()
                    keyboard.manager.input(text: sentence, inputStyle: .direct)
                    try await self.wait(for: 2, on: keyboard.screen)
                    XCTAssertEqual(keyboard.screen.updates, 2)
                    lists.append([keyboard.proxy.documentContextBeforeInput ?? ""] + keyboard.screen.texts)
                }
                XCTAssertEqual(lists[0], lists[1], sentence)
                XCTAssertGreaterThan(lists[0].count, 1)
            }
        }
    }

    func testNextKeyAppliesRefineFirst() async throws {
        try await self.withSettings {
            for delay: UInt64 in [205, 230, 260, 400] {
                let keyboard = Keyboard()
                keyboard.manager.input(text: Self.sentences[1], inputStyle: .direct)
                try await self.pause(delay)
                keyboard.manager.finishBackgroundRefine(.wait)
                let applied = keyboard.screen.updates
                keyboard.manager.input(text: "で", inputStyle: .direct)
                XCTAssertEqual(keyboard.screen.updates, applied + 1)
                let reading = keyboard.manager.composingText.convertTarget
                XCTAssertEqual(reading, Self.sentences[1] + "で")
                // 前の入力の清書が、あとから入らない (新しい入力の清書の 1 回だけ)
                try await self.wait(for: applied + 2, on: keyboard.screen)
                try await self.pause(600)
                XCTAssertEqual(keyboard.screen.updates, applied + 2)
                // 捨てたときも同じ
                keyboard.manager.input(text: "す", inputStyle: .direct)
                try await self.pause(delay)
                let shown = keyboard.screen.updates
                keyboard.manager.finishBackgroundRefine(.discard)
                try await self.pause(1500)
                XCTAssertLessThanOrEqual(keyboard.screen.updates, shown + 1)
            }
        }
    }

    /// 清書の途中で次の字を打つと、残りの計算を待たない。終わりの一覧は、手を止めずに打ったときと同じ
    func testTypingStopsRefineWithoutWaiting() async throws {
        try await self.withSettings {
            for sentence in Self.sentences {
                var lists: [[String]] = []
                for stops in [false, true] {
                    let keyboard = Keyboard()
                    keyboard.manager.input(text: sentence, inputStyle: .direct)
                    if stops {
                        try await self.pause(215)
                    }
                    let shown = keyboard.screen.updates
                    let started = ProcessInfo.processInfo.systemUptime
                    keyboard.manager.finishBackgroundRefine(.applyIfDone)
                    keyboard.manager.input(text: "ね", inputStyle: .direct)
                    let waited = Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
                    let updates = keyboard.screen.updates
                    print("HANIWORD_REFINE typed stops=\(stops) shown=\(shown) waited_ms=\(waited)")
                    try await self.wait(for: updates + 1, on: keyboard.screen)
                    try await self.pause(600)
                    XCTAssertEqual(keyboard.screen.updates, updates + 1)
                    lists.append([keyboard.proxy.documentContextBeforeInput ?? ""] + keyboard.screen.texts)
                }
                XCTAssertEqual(lists[0], lists[1], sentence)
            }
        }
    }

    /// 清書の間に画面の糸が続けて止まる長さ (前の形と比べる)
    func testMainThreadKeepsRunningWhileRefining() async throws {
        try await self.withSettings {
            var stops: [Bool: [Double]] = [:]
            for sentence in Self.sentences {
                for background in [false, true] {
                    InputManager.refinesInBackground = background
                    defer {
                        InputManager.refinesInBackground = true
                    }
                    let keyboard = Keyboard()
                    keyboard.manager.input(text: sentence, inputStyle: .direct)
                    let started = ProcessInfo.processInfo.systemUptime
                    var last = started
                    var longest = 0.0
                    while keyboard.screen.updates < 2, last - started < 30 {
                        try await self.pause(2)
                        let now = ProcessInfo.processInfo.systemUptime
                        longest = max(longest, now - last)
                        last = now
                    }
                    print("HANIWORD_REFINE background=\(background) total_ms=\(Int((last - started) * 1000)) longest_stop_ms=\(Int(longest * 1000)) updates=\(keyboard.screen.updates)")
                    XCTAssertEqual(keyboard.screen.updates, 2)
                    stops[background, default: []].append(longest)
                }
            }
            let (before, after) = (stops[false]!.reduce(0, +), stops[true]!.reduce(0, +))
            XCTAssertLessThan(after, before / 2, "別の糸に出しても画面の糸が止まっている")
        }
    }
}
