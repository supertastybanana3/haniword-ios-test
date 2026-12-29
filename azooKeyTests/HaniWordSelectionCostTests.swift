#if HANIWORD_DRAW_COUNT
import AzooKeyUtils
@testable import KeyboardViews
import SwiftUI
import UIKit
import XCTest

/// HaniWord: 次候補で選択を 1 つ進めるとき・候補欄を横に送るときの、メインの糸の計算の時間と、キー・候補の body が呼ばれる回数を数える。
/// 時間はシミュレーターの物なので、直す前と後の比だけを見る。成否は、選択を進めてもキーが描き直されないことだけを見る。記録は HANIWORD_SELECT の行
@MainActor
final class HaniWordSelectionCostTests: XCTestCase {
    private struct CandidateMock: ResultViewItemData {
        let inputable = true
        let text: String
        var label: ResultViewItemLabelStyle { .text(text) }
        #if DEBUG
        func getDebugInformation() -> String { text }
        #endif
    }

    private static let words = ["天気", "転機が", "電気店の前", "伝記", "てんき", "テンキ", "転記した", "店", "山と川", "朝の空気", "音楽", "図書館で"]
    private let width: CGFloat = 834

    /// メインの糸が使った計算の時間 (ミリ秒。待っている間は進まない)
    private func cpuTime() -> Double {
        var value = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &value)
        return Double(value.tv_sec) * 1000 + Double(value.tv_nsec) / 1_000_000
    }

    private func pause(_ milliseconds: UInt64) async throws {
        try await Task.sleep(nanoseconds: milliseconds * 1_000_000)
    }

    private func scrollView(in view: UIView, vertical: Bool = false) -> UIScrollView? {
        if let found = view as? UIScrollView,
           vertical ? found.contentSize.height > found.bounds.height : found.contentSize.width > found.bounds.width {
            return found
        }
        for child in view.subviews {
            if let found = scrollView(in: child, vertical: vertical) {
                return found
            }
        }
        return nil
    }

    private func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        return sorted.isEmpty ? 0 : sorted[sorted.count / 2]
    }

    private func withKeyboard(_ body: @MainActor (VariableStates, UIWindow) async throws -> Void) async throws {
        var scene: UIWindowScene?
        for _ in 0 ..< 100 where scene == nil {
            scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }
            try await pause(100)
        }
        let suite = "HaniWordSelectionCostTests.\(UUID().uuidString)"
        let states = VariableStates(
            interfaceWidth: width,
            orientation: .vertical,
            clipboardHistoryManagerConfig: ClipboardHistoryManagerConfig(),
            tabManagerConfig: TabManagerConfig(),
            userDefaults: try XCTUnwrap(UserDefaults(suiteName: suite)),
            layoutIdiom: .pad
        )
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        states.setTabForPreview(.qwerty_hira)
        let height = Design.keyboardScreenHeight(context: states.layoutContext, upsideComponent: nil)
        let window = UIWindow(windowScene: try XCTUnwrap(scene, "画面が無い"))
        window.frame = CGRect(x: 0, y: 200, width: width, height: height)
        window.windowLevel = .alert
        window.rootViewController = UIHostingController(rootView: KeyboardView<AzooKeyKeyboardViewExtension>(defaultTab: .qwerty_hira)
            .themeEnvironment(AzooKeySpecificTheme.nativePad)
            .environment(\.showMessage, false)
            .environmentObject(states)
            .frame(width: width, height: height)
            .ignoresSafeArea())
        window.isHidden = false
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        try await pause(800)
        try await body(states, window)
    }

    /// 選択をしないで、出たばかりの候補を指で横に送るのと同じ動き: 右へ 60 コマ、左へ 60 コマ
    private func measureSwipe(count: Int) async throws {
        try await withKeyboard { states, window in
            for round in 0 ..< 8 {
                states.resultModel.setResults((0 ..< count).map { CandidateMock(text: Self.words[$0 % Self.words.count] + "\($0)") })
                try await pause(500)
                let scroll = try XCTUnwrap(scrollView(in: window), "候補欄が無い")
                let limit = scroll.contentSize.width - scroll.bounds.width
                let steps = Array(1 ... 60).filter { CGFloat($0) * 30 < limit }
                for (name, order) in [("swipe", steps), ("swipe_back", steps.reversed())] {
                    HaniWordDrawCount.reset()
                    let start = cpuTime()
                    for step in order {
                        scroll.contentOffset.x = CGFloat(step) * 30
                        try await pause(16)
                    }
                    let frames = Double(max(order.count, 1))
                    print("HANIWORD_SELECT \(name) count=\(count) round=\(round) frames=\(order.count) cpu_ms_per_frame=\((cpuTime() - start) / frames) keys=\(HaniWordDrawCount.keys) candidates=\(HaniWordDrawCount.candidates)")
                }
            }
        }
    }

    private func measure(count: Int) async throws {
        try await withKeyboard { states, window in
            try await self.measure(count: count, states: states, window: window)
        }
    }

    private func measure(count: Int, states: VariableStates, window: UIWindow) async throws {
        /// 次候補のキーの処理 (KeyboardActionManager) が、選んだあとに同じ値のまま書く状態
        func selectNextLikeKey() {
            states.resultModel.setSelectionRequest(.offset(1))
            states.setSurroundingText(leftSide: "朝の", center: "", rightSide: "山")
            states.setEnterKeyState(.complete)
            states.textChangedCount = 1
        }

        for round in 0 ..< 3 {
            states.resultModel.setResults((0 ..< count).map { CandidateMock(text: Self.words[$0 % Self.words.count] + "\($0)") })
            try await pause(500)
            // 1 回目は、空白のキーの字なども替わるので分ける
            HaniWordDrawCount.reset()
            var start = cpuTime()
            states.resultModel.setSelectionRequest(.offset(1))
            try await pause(150)
            print("HANIWORD_SELECT first count=\(count) round=\(round) cpu_ms=\(cpuTime() - start) keys=\(HaniWordDrawCount.keys) candidates=\(HaniWordDrawCount.candidates)")
            HaniWordDrawCount.reset()
            var times: [Double] = []
            for _ in 0 ..< 30 {
                start = cpuTime()
                states.resultModel.setSelectionRequest(.offset(1))
                try await pause(100)
                times.append(cpuTime() - start)
            }
            let keys = HaniWordDrawCount.keys
            print("HANIWORD_SELECT step count=\(count) round=\(round) cpu_ms_median=\(median(times)) cpu_ms_total=\(times.reduce(0, +)) keys=\(keys) candidates=\(HaniWordDrawCount.candidates) selection=\(states.resultModel.selection ?? -1)")
            XCTAssertEqual(states.resultModel.selection, min(30, count - 1))
            XCTAssertEqual(keys, 0, "選択を進めただけでキーが描き直された")
            // 次候補のキーと同じ書き方 (選んだあとに、前後の字・改行のキー・字の数の状態も書く)
            states.resultModel.setSelectionRequest(.first)
            selectNextLikeKey()
            try await pause(300)
            HaniWordDrawCount.reset()
            times = []
            for _ in 0 ..< 30 {
                start = cpuTime()
                selectNextLikeKey()
                try await pause(100)
                times.append(cpuTime() - start)
            }
            let actionKeys = HaniWordDrawCount.keys
            print("HANIWORD_SELECT action count=\(count) round=\(round) cpu_ms_median=\(median(times)) cpu_ms_total=\(times.reduce(0, +)) keys=\(actionKeys) candidates=\(HaniWordDrawCount.candidates) selection=\(states.resultModel.selection ?? -1)")
            XCTAssertEqual(states.resultModel.selection, min(31, count - 1))
            XCTAssertEqual(actionKeys, 0, "次候補のキーの道で、選択を進めただけでキーが描き直された")
            // 何もしない間の時間 (差し引いて見るため)
            start = cpuTime()
            try await pause(3000)
            print("HANIWORD_SELECT idle count=\(count) round=\(round) cpu_ms_per_100ms=\((cpuTime() - start) / 30)")
            // 連打: 間を置かずに 30 回
            states.resultModel.setSelectionRequest(.first)
            try await pause(300)
            HaniWordDrawCount.reset()
            start = cpuTime()
            for _ in 0 ..< 30 {
                states.resultModel.setSelectionRequest(.offset(1))
                try await pause(16)
            }
            try await pause(300)
            print("HANIWORD_SELECT burst count=\(count) round=\(round) cpu_ms_total=\(cpuTime() - start) keys=\(HaniWordDrawCount.keys) candidates=\(HaniWordDrawCount.candidates)")

            // 横に送る: 候補欄の送りの位置を 1 コマ 30pt ずつ
            states.resultModel.setSelectionRequest(.first)
            try await pause(300)
            guard let scroll = scrollView(in: window) else {
                print("HANIWORD_SELECT scroll count=\(count) round=\(round) none")
                continue
            }
            let limit = scroll.contentSize.width - scroll.bounds.width
            HaniWordDrawCount.reset()
            start = cpuTime()
            var frames = 0
            for step in 1 ... 60 where CGFloat(step) * 30 < limit {
                scroll.contentOffset.x = CGFloat(step) * 30
                frames += 1
                try await pause(16)
            }
            print("HANIWORD_SELECT scroll count=\(count) round=\(round) frames=\(frames) cpu_ms_per_frame=\((cpuTime() - start) / Double(max(frames, 1))) keys=\(HaniWordDrawCount.keys) candidates=\(HaniWordDrawCount.candidates)")
        }
    }

    /// longFirst: 1 番目の候補を、候補欄より長い文にする
    private func show(_ count: Int, longFirst: Bool = false, in states: VariableStates) async throws {
        states.resultModel.setResults((0 ..< count).map {
            CandidateMock(text: longFirst && $0 == 0 ? String(repeating: "山の上の空気", count: 12) : Self.words[$0 % Self.words.count] + "\($0)")
        })
        try await pause(500)
    }

    /// 指で送る代わり: 指が触れた印を付けて位置を動かし、離した印にする (本物の指の印は azooKeyUITests の test13_FingerScrollHolds)
    private func drag(_ scroll: UIScrollView, to offset: CGPoint, list: HaniWordCandidateScroll.List, in states: VariableStates) async throws {
        // 触れた時の位置を先に渡す (アプリでは onScrollPhaseChange が同じ順で渡す)。一覧が替わって先頭へ戻った知らせは、来ない OS がある (27.2)
        states.candidateScroll.setOffset(list == .row ? scroll.contentOffset.x : scroll.contentOffset.y, in: list)
        states.candidateScroll.setMoving(true, in: list)
        var isThere = false
        for attempt in 0 ..< 3 where !isThere {
            scroll.contentOffset = offset
            let set = scroll.contentOffset
            try await pause(100)
            isThere = abs(scroll.contentOffset.x - offset.x) < 1 && abs(scroll.contentOffset.y - offset.y) < 1
            if !isThere {
                print("HANIWORD_SELECT put_back attempt=\(attempt) target=\(offset) set=\(set) after=\(scroll.contentOffset) \(states.candidateScroll.trace)")
            }
        }
        XCTAssertTrue(states.candidateScroll.isHeld, "指が触れているのに待たない")
        states.candidateScroll.setMoving(false, in: list)
        if !isThere, #available(iOS 27.0, *) {
            // 指でなくプログラムで動かした位置を、画面の側が元へ戻す。本物の指の動きは test13_FingerScrollHolds で見る
            throw XCTSkip("この OS では、指を使わずに列を動かせない")
        }
    }

    /// 1 番目の候補が候補欄より長いと、列は触らなくても 0 でない位置から出る。それを「送っている」として清書を待たせ続けないこと
    func testLongFirstCandidateIsNotHeld() async throws {
        guard #available(iOS 18.0, *) else {
            throw XCTSkip("列の動きは iOS 18 から分かる")
        }
        try await withKeyboard { states, window in
            for round in 0 ..< 3 {
                try await self.show(50, in: states)
                XCTAssertFalse(states.candidateScroll.isHeld, "短い一覧で待っている (\(round))")
                // 打って (reset) 長い一覧が出る
                states.candidateScroll.reset()
                try await self.show(50, longFirst: true, in: states)
                let scroll = try XCTUnwrap(self.scrollView(in: window), "候補欄が無い")
                let head = scroll.contentOffset.x
                print("HANIWORD_SELECT long round=\(round) head=\(head) held=\(states.candidateScroll.isHeld)")
                XCTAssertGreaterThan(head, 8, "試験の前提: 長い 1 番目は 0 でない位置から出る (\(round))")
                XCTAssertFalse(states.candidateScroll.isHeld, "触っていない長い一覧で待っている (\(round))")
                try await self.drag(scroll, to: CGPoint(x: head + 200, y: 0), list: .row, in: states)
                XCTAssertTrue(states.candidateScroll.isHeld, "長い一覧を送っても待たない (\(round))")
                try await self.drag(scroll, to: CGPoint(x: head, y: 0), list: .row, in: states)
                XCTAssertFalse(states.candidateScroll.isHeld, "元の所に戻しても待っている (\(round))")
                // 清書で一覧が替わる (打っていないので reset は候補欄がする)
                try await self.show(50, longFirst: true, in: states)
                XCTAssertFalse(states.candidateScroll.isHeld, "清書の入った長い一覧で待っている (\(round))")
            }
        }
    }

    /// 候補の列を先頭から動かすと「一覧を替えずに待つ」の印が付き、先頭に戻す・新しい一覧を出す・選択を進めて先頭に戻ると外れること。
    /// 止まっているのに印が付いたままだと、手が止まったあとの清書がいつまでも入らない
    func testScrolledListIsHeld() async throws {
        guard #available(iOS 18.0, *) else {
            throw XCTSkip("列の動きは iOS 18 から分かる")
        }
        try await withKeyboard { states, window in
            for round in 0 ..< 3 {
                try await self.show(50, in: states)
                XCTAssertFalse(states.candidateScroll.isHeld, "出しただけの一覧で待っている (\(round))")
                let scroll = try XCTUnwrap(self.scrollView(in: window), "候補欄が無い")
                let head = scroll.contentOffset.x
                print("HANIWORD_SELECT held round=\(round) shown x=\(scroll.contentOffset.x) \(states.candidateScroll.trace)")
                try await self.drag(scroll, to: CGPoint(x: head + 4, y: 0), list: .row, in: states)
                XCTAssertFalse(states.candidateScroll.isHeld, "先頭が見えているのに待っている (\(round))")
                try await self.drag(scroll, to: CGPoint(x: head + 300, y: 0), list: .row, in: states)
                print("HANIWORD_SELECT held round=\(round) moved x=\(scroll.contentOffset.x) same_view=\(scroll === self.scrollView(in: window)) \(states.candidateScroll.trace)")
                XCTAssertTrue(states.candidateScroll.isHeld, "列を送っても待たない (\(round))")
                try await self.drag(scroll, to: CGPoint(x: head, y: 0), list: .row, in: states)
                XCTAssertFalse(states.candidateScroll.isHeld, "先頭に戻しても待っている (\(round))")
                // 送ったまま、打って新しい一覧が出たとき (打ったときは InputManager.prepareConversion が reset する)
                try await self.drag(scroll, to: CGPoint(x: head + 300, y: 0), list: .row, in: states)
                states.candidateScroll.reset()
                try await self.show(50, in: states)
                print("HANIWORD_SELECT held round=\(round) head=\(head) offset_after_new_list=\(scroll.contentOffset.x) held=\(states.candidateScroll.isHeld)")
                XCTAssertFalse(states.candidateScroll.isHeld, "新しい一覧を先頭から出しても待っている (\(round))")
                // 候補が少なく、送れない一覧
                try await self.show(2, in: states)
                print("HANIWORD_SELECT held round=\(round) few x=\(scroll.contentOffset.x) \(states.candidateScroll.trace)")
                XCTAssertFalse(states.candidateScroll.isHeld, "送れない一覧で待っている (\(round))")
            }
        }
    }

    /// 広げた一覧を縦に送っても、横の列と同じに待つこと
    func testScrolledExpandedListIsHeld() async throws {
        guard #available(iOS 18.0, *) else {
            throw XCTSkip("一覧の動きは iOS 18 から分かる")
        }
        try await withKeyboard { states, window in
            try await self.show(200, in: states)
            let size = window.bounds.size
            window.rootViewController = UIHostingController(rootView: ExpandedResultView<AzooKeyKeyboardViewExtension>(isResultViewExpanded: .constant(true))
                .themeEnvironment(AzooKeySpecificTheme.nativePad)
                .environmentObject(states)
                .frame(width: size.width, height: size.height)
                .ignoresSafeArea())
            try await self.pause(500)
            XCTAssertFalse(states.candidateScroll.isHeld, "開いただけの一覧で待っている")
            let scroll = try XCTUnwrap(self.scrollView(in: window, vertical: true), "広げた一覧が無い")
            let head = scroll.contentOffset.y
            try await self.drag(scroll, to: CGPoint(x: 0, y: head + 300), list: .expanded, in: states)
            XCTAssertTrue(states.candidateScroll.isHeld, "一覧を送っても待たない")
            try await self.drag(scroll, to: CGPoint(x: 0, y: head), list: .expanded, in: states)
            XCTAssertFalse(states.candidateScroll.isHeld, "先頭に戻しても待っている")
            try await self.drag(scroll, to: CGPoint(x: 0, y: head + 300), list: .expanded, in: states)
            window.rootViewController = UIViewController()
            try await self.pause(300)
            print("HANIWORD_SELECT expanded head=\(head) held_after_close=\(states.candidateScroll.isHeld)")
            XCTAssertFalse(states.candidateScroll.isHeld, "一覧を閉じても待っている")
        }
    }

    func testCost10() async throws { try await measure(count: 10) }
    func testCost50() async throws { try await measure(count: 50) }
    func testCost200() async throws { try await measure(count: 200) }
    func testSwipe50() async throws { try await measureSwipe(count: 50) }
    func testSwipe200() async throws { try await measureSwipe(count: 200) }
}
#endif
