//
//  HaniWordConverterWorkTests.swift
//  HaniWord: 変換器の長い計算を別の糸で走らせる係 (HaniWordConverterWork) と、候補の列を送っている間の印 (HaniWordCandidateScroll)。
//  iPad のシミュレーター (KeyboardViewsTests) と Linux (LocalPackages/HaniWordKeyboardLogicLinux、このファイルへのリンク) の両方で流す。
//

#if canImport(KeyboardViews)
@testable import KeyboardViews
#else
@testable import HaniWordKeyboardLogic
#endif
import Foundation
import XCTest

@MainActor
final class HaniWordConverterWorkTests: XCTestCase {
    /// 計算の側で止めておき、画面の側から進める
    private final class Latch: @unchecked Sendable {
        private let semaphore = DispatchSemaphore(value: 0)
        func open() { self.semaphore.signal() }
        func pass() { self.semaphore.wait() }
    }

    private func wait(until condition: () -> Bool) async throws {
        for _ in 0 ..< 500 where !condition() {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(condition())
    }

    func testAnswerIsAppliedOnMainAfterBackgroundWork() async throws {
        let work = HaniWordConverterWork()
        var applied: [Bool] = []
        work.start({ Thread.isMainThread }) { ranOnMain in
            XCTAssertTrue(Thread.isMainThread)
            applied.append(ranOnMain)
        }
        try await self.wait { !applied.isEmpty }
        XCTAssertEqual(applied, [false])
        XCTAssertFalse(work.isRunning)
    }

    func testMainIsFreeWhileWorkRuns() async throws {
        let work = HaniWordConverterWork()
        let latch = Latch()
        var applied = 0
        work.start({ latch.pass() }) { applied += 1 }
        try await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertTrue(work.isRunning)
        XCTAssertEqual(applied, 0)
        latch.open()
        try await self.wait { applied == 1 }
    }

    func testSettleWaitsAndAppliesOnce() async throws {
        let work = HaniWordConverterWork()
        var applied: [Int] = []
        work.start({
            Thread.sleep(forTimeInterval: 0.05)
            return 7
        }) { applied.append($0) }
        work.settle()
        XCTAssertEqual(applied, [7])
        XCTAssertFalse(work.isRunning)
        work.settle()
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(applied, [7])
    }

    func testWaitDoesNotApply() async throws {
        let work = HaniWordConverterWork()
        var applied = 0
        work.start({ Thread.sleep(forTimeInterval: 0.05) }) { applied += 1 }
        work.wait()
        XCTAssertFalse(work.isRunning)
        XCTAssertEqual(applied, 0)
        try await self.wait { applied == 1 }
    }

    func testDiscardedAnswerIsNotApplied() async throws {
        let work = HaniWordConverterWork()
        var applied = 0
        work.start({ Thread.sleep(forTimeInterval: 0.02) }) { applied += 1 }
        work.cancel()
        work.wait()
        work.settle()
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(applied, 0)
    }

    /// やめさせられるまで続く計算
    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        func raise() { self.lock.withLock { self.value = true } }
        var isRaised: Bool { self.lock.withLock { self.value } }
    }

    private func startEndless(_ work: HaniWordConverterWork, _ flag: Flag, apply: @escaping @MainActor () -> Void) {
        work.start({
            while !flag.isRaised {
                Thread.sleep(forTimeInterval: 0.001)
            }
        }, stop: { flag.raise() }) { apply() }
    }

    func testCancelStopsRunningWork() async throws {
        let work = HaniWordConverterWork()
        let flag = Flag()
        var applied = 0
        self.startEndless(work, flag) { applied += 1 }
        XCTAssertTrue(work.isRunning)
        work.cancel()
        work.wait()
        work.settle()
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(flag.isRaised)
        XCTAssertEqual(applied, 0)
    }

    func testStartStopsPreviousWork() async throws {
        let work = HaniWordConverterWork()
        var applied: [Int] = []
        self.startEndless(work, Flag()) { applied.append(1) }
        work.start({ 2 }) { applied.append($0) }
        try await self.wait { !applied.isEmpty }
        try await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertEqual(applied, [2])
    }

    func testSettleIfDoneAppliesOnlyFinishedAnswer() async throws {
        let work = HaniWordConverterWork()
        var applied: [Int] = []
        // 終わっていて、入れるのを待っているだけの答えは入れる
        work.start({ 1 }, heldWhile: { true }) { applied.append($0) }
        work.wait()
        work.settleIfDone()
        XCTAssertEqual(applied, [1])
        // まだ続いている計算は、待たずにやめさせて捨てる
        let flag = Flag()
        self.startEndless(work, flag) { applied.append(2) }
        work.settleIfDone()
        work.wait()
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(flag.isRaised)
        XCTAssertEqual(applied, [1])
    }

    func testWorksNeverOverlapAndOnlyLastIsApplied() async throws {
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var now = 0
            private(set) var most = 0
            func enter() {
                self.lock.lock()
                self.now += 1
                self.most = max(self.most, self.now)
                self.lock.unlock()
            }
            func leave() {
                self.lock.lock()
                self.now -= 1
                self.lock.unlock()
            }
        }
        let work = HaniWordConverterWork()
        let counter = Counter()
        var applied: [Int] = []
        for i in 0 ..< 20 {
            work.start({
                counter.enter()
                Thread.sleep(forTimeInterval: 0.002)
                counter.leave()
                return i
            }) { applied.append($0) }
        }
        try await self.wait { !applied.isEmpty }
        try await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertEqual(applied, [19])
        XCTAssertEqual(counter.most, 1)
    }

    func testStartFromApply() async throws {
        let work = HaniWordConverterWork()
        var applied: [Int] = []
        work.start({ 1 }) { first in
            applied.append(first)
            work.start({ 2 }) { applied.append($0) }
        }
        try await self.wait { applied == [1, 2] }
    }

    func testAnswerWaitsWhileCandidatesAreScrolled() async throws {
        let work = HaniWordConverterWork()
        let scroll = HaniWordCandidateScroll()
        var applied = 0
        scroll.setMoving(true, in: .row)
        work.start({}, heldWhile: { scroll.isHeld }) { applied += 1 }
        work.wait()
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(applied, 0)
        // 離しても、先頭から離れた所を見ている間は待つ
        scroll.setOffset(300, in: .row)
        scroll.setMoving(false, in: .row)
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(applied, 0)
        scroll.setOffset(0, in: .row)
        try await self.wait { applied == 1 }
    }

    /// 1 番目の候補が候補欄より長いと、触っていなくても列の位置は 0 でない (1 番目の右端を欄の右端に合わせる)。これを「送っている」としない
    func testLongFirstCandidateIsNotHeld() {
        let scroll = HaniWordCandidateScroll()
        scroll.setOffset(0, in: .row)
        XCTAssertFalse(scroll.isHeld)
        scroll.reset()
        scroll.setOffset(240, in: .row)
        XCTAssertFalse(scroll.isHeld)
        // 指で右の候補へ送ると待つ。1 番目の頭を見に左へ送る・元の所へ戻すのは待たない
        scroll.setMoving(true, in: .row)
        XCTAssertTrue(scroll.isHeld)
        scroll.setOffset(500, in: .row)
        scroll.setMoving(false, in: .row)
        XCTAssertTrue(scroll.isHeld)
        scroll.setOffset(246, in: .row)
        XCTAssertFalse(scroll.isHeld)
        scroll.setOffset(0, in: .row)
        XCTAssertFalse(scroll.isHeld)
        // 新しい一覧: 位置が替わらなくても (知らせが来なくても)、替わっても、先頭とする
        scroll.setOffset(500, in: .row)
        XCTAssertTrue(scroll.isHeld)
        scroll.reset()
        XCTAssertFalse(scroll.isHeld)
        scroll.setOffset(720, in: .row)
        XCTAssertFalse(scroll.isHeld)
        // その位置から送っても待つ
        scroll.setMoving(true, in: .row)
        scroll.setOffset(900, in: .row)
        scroll.setMoving(false, in: .row)
        XCTAssertTrue(scroll.isHeld)
    }

    /// 触れただけ (押して離した) のあとに入れ替わった一覧が長くても待たない
    func testTouchWithoutScrollIsForgottenByNewList() {
        let scroll = HaniWordCandidateScroll()
        scroll.setMoving(true, in: .row)
        scroll.setMoving(false, in: .row)
        XCTAssertFalse(scroll.isHeld)
        scroll.reset()
        scroll.setOffset(300, in: .row)
        XCTAssertFalse(scroll.isHeld)
    }

    /// 広げた一覧と横の列は別に見る。片方が消えても、もう片方の印は残る
    func testRowAndExpandedListAreSeparate() {
        let scroll = HaniWordCandidateScroll()
        scroll.setMoving(true, in: .row)
        scroll.setOffset(300, in: .row)
        scroll.setMoving(false, in: .row)
        scroll.setOffset(0, in: .expanded)
        XCTAssertTrue(scroll.isHeld)
        scroll.disappear(.row)
        XCTAssertFalse(scroll.isHeld)
        scroll.setMoving(true, in: .expanded)
        scroll.setOffset(200, in: .expanded)
        scroll.setMoving(false, in: .expanded)
        XCTAssertTrue(scroll.isHeld)
        // 閉じたあとの列は、広げた一覧の位置を引き継がない
        scroll.setOffset(240, in: .row)
        scroll.disappear(.expanded)
        XCTAssertFalse(scroll.isHeld)
    }

    func testKeyPressAppliesEvenWhileScrolled() {
        let work = HaniWordConverterWork()
        let scroll = HaniWordCandidateScroll()
        var applied = 0
        scroll.setMoving(true, in: .row)
        scroll.setOffset(300, in: .row)
        scroll.setMoving(false, in: .row)
        work.start({}, heldWhile: { scroll.isHeld }) { applied += 1 }
        work.settle()
        XCTAssertEqual(applied, 1)
    }

    func testScrollSettledReturnsOnResetAndCancel() async throws {
        let scroll = HaniWordCandidateScroll()
        await scroll.settled()
        scroll.setMoving(true, in: .row)
        scroll.setOffset(300, in: .row)
        var done = 0
        let waiting = Task { @MainActor in
            await scroll.settled()
            done += 1
        }
        try await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertEqual(done, 0)
        waiting.cancel()
        try await self.wait { done == 1 }
        Task { @MainActor in
            await scroll.settled()
            done += 1
        }
        try await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertEqual(done, 1)
        scroll.reset()
        XCTAssertFalse(scroll.isHeld)
        try await self.wait { done == 2 }
    }
}
