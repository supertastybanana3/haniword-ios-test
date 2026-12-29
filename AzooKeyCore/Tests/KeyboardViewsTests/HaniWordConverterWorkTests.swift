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
        work.discard()
        work.wait()
        work.settle()
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(applied, 0)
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
        scroll.setMoving(true)
        work.start({}, heldWhile: { scroll.isHeld }) { applied += 1 }
        work.wait()
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(applied, 0)
        // 離しても、先頭から離れた所を見ている間は待つ
        scroll.setAwayFromHead(true)
        scroll.setMoving(false)
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(applied, 0)
        scroll.setAwayFromHead(false)
        try await self.wait { applied == 1 }
    }

    func testKeyPressAppliesEvenWhileScrolled() {
        let work = HaniWordConverterWork()
        let scroll = HaniWordCandidateScroll()
        var applied = 0
        scroll.setAwayFromHead(true)
        work.start({}, heldWhile: { scroll.isHeld }) { applied += 1 }
        work.settle()
        XCTAssertEqual(applied, 1)
    }

    func testScrollSettledReturnsOnResetAndCancel() async throws {
        let scroll = HaniWordCandidateScroll()
        await scroll.settled()
        scroll.setMoving(true)
        scroll.setAwayFromHead(true)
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
