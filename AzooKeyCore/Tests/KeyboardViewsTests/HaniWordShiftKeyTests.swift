//
//  HaniWordShiftKeyTests.swift
//  HaniWord: iPad の純正に合わせた shift の状態の移り方 (HaniWordShiftKey) を、時刻を差し替えて確かめる。
//  iPad のシミュレーター (KeyboardViewsTests) と Linux (LocalPackages/HaniWordKeyboardLogicLinux、このファイルへのリンク) の両方で流す。
//

import Foundation
#if canImport(KeyboardViews)
@testable import KeyboardViews
#else
@testable import HaniWordKeyboardLogic
#endif
import XCTest

final class HaniWordShiftKeyTests: XCTestCase {
    private let t0 = Date(timeIntervalSinceReferenceDate: 1_000)

    private func at(_ seconds: TimeInterval) -> Date {
        t0.addingTimeInterval(seconds)
    }

    /// 1 回押す: 押した瞬間に大文字、離しても大文字のまま、1 字打つと戻る
    func testSingleTapUppercasesNextCharacterOnly() {
        var shift = HaniWordShiftKey()
        shift.touchDown(at: at(0))
        XCTAssertEqual(shift.mode, .once)
        XCTAssertTrue(shift.isUppercase)
        shift.touchUp(at: at(0.08))
        XCTAssertEqual(shift.mode, .once)
        shift.didType()
        XCTAssertEqual(shift.mode, .off)
        shift.didType()
        XCTAssertEqual(shift.mode, .off)
    }

    /// すばやく 2 回押すと固定。何字打っても大文字のまま、もう一度押すと解除
    func testDoubleTapLocksAndNextTapUnlocks() {
        var shift = HaniWordShiftKey()
        shift.touchDown(at: at(0))
        shift.touchUp(at: at(0.08))
        shift.touchDown(at: at(0.23))
        XCTAssertEqual(shift.mode, .locked)
        shift.touchUp(at: at(0.31))
        XCTAssertEqual(shift.mode, .locked)
        for _ in 0..<5 {
            shift.didType()
            XCTAssertEqual(shift.mode, .locked)
        }
        shift.touchDown(at: at(3))
        XCTAssertEqual(shift.mode, .off)
        shift.touchUp(at: at(3.1))
        XCTAssertEqual(shift.mode, .off)
    }

    /// 純正の実測 (12-05): 離してから 0.15 秒で押すと固定、0.25 秒では固定にならない
    func testDoubleTapIntervalMatchesNativeMeasurement() {
        var fast = HaniWordShiftKey()
        fast.touchDown(at: at(0))
        fast.touchUp(at: at(0.06))
        fast.touchDown(at: at(0.06 + 0.15))
        XCTAssertEqual(fast.mode, .locked)
        var slow = HaniWordShiftKey()
        slow.touchDown(at: at(0))
        slow.touchUp(at: at(0.06))
        slow.touchDown(at: at(0.06 + 0.25))
        XCTAssertNotEqual(slow.mode, .locked)
    }

    /// 2 回目が遅ければ固定にせず、1 回押しの解除
    func testSlowSecondTapCancels() {
        var shift = HaniWordShiftKey()
        shift.touchDown(at: at(0))
        shift.touchUp(at: at(0.08))
        shift.touchDown(at: at(0.08 + HaniWordShiftKey.doubleTapInterval + 0.01))
        XCTAssertEqual(shift.mode, .off)
        shift.touchUp(at: at(0.6))
        XCTAssertEqual(shift.mode, .off)
    }

    /// 2 回押しの間隔の境目 (内側は固定、外側は解除)
    func testDoubleTapIntervalBoundary() {
        var inside = HaniWordShiftKey()
        inside.touchDown(at: at(0))
        inside.touchUp(at: at(0.1))
        inside.touchDown(at: at(0.1 + HaniWordShiftKey.doubleTapInterval - 0.001))
        XCTAssertEqual(inside.mode, .locked)

        var outside = HaniWordShiftKey()
        outside.touchDown(at: at(0))
        outside.touchUp(at: at(0.1))
        outside.touchDown(at: at(0.1 + HaniWordShiftKey.doubleTapInterval + 0.001))
        XCTAssertEqual(outside.mode, .off)
    }

    /// 押したまま字を打つと、その間は何字でも大文字。離すと戻る
    func testHoldWhileTypingUppercasesOnlyWhileHeld() {
        var shift = HaniWordShiftKey()
        shift.touchDown(at: at(0))
        XCTAssertTrue(shift.isHeld)
        for _ in 0..<3 {
            shift.didType()
            XCTAssertEqual(shift.mode, .once)
            XCTAssertTrue(shift.isUppercase)
        }
        shift.touchUp(at: at(1.5))
        XCTAssertFalse(shift.isHeld)
        XCTAssertEqual(shift.mode, .off)
    }

    /// 長く押してから何も打たずに離したときは、1 回押しと同じ (次の 1 字が大文字)。長押しで固定にはしない
    func testLongHoldWithoutTypingActsAsSingleTap() {
        var shift = HaniWordShiftKey()
        shift.touchDown(at: at(0))
        shift.touchUp(at: at(1.2))
        XCTAssertEqual(shift.mode, .once)
        shift.didType()
        XCTAssertEqual(shift.mode, .off)
    }

    /// 押したまま打ったあとに続けて押しても、2 回押し (固定) にはならない
    func testHoldTypingDoesNotStartDoubleTap() {
        var shift = HaniWordShiftKey()
        shift.touchDown(at: at(0))
        shift.didType()
        shift.touchUp(at: at(0.15))
        XCTAssertEqual(shift.mode, .off)
        shift.touchDown(at: at(0.25))
        XCTAssertEqual(shift.mode, .once)
    }

    /// 1 回押しのあとに字を打ってから押し直したのは、2 回押しではない
    func testTypingBetweenTapsBreaksDoubleTap() {
        var shift = HaniWordShiftKey()
        shift.touchDown(at: at(0))
        shift.touchUp(at: at(0.08))
        shift.didType()
        XCTAssertEqual(shift.mode, .off)
        shift.touchDown(at: at(0.2))
        XCTAssertEqual(shift.mode, .once)
    }

    /// 押す・離すの重なり: shift を押す → 字を押す → shift を離す → 字を離す (字は離したときに入る)
    func testRolloverTyping() {
        var shift = HaniWordShiftKey()
        shift.touchDown(at: at(0))
        shift.touchUp(at: at(0.1))
        // 字は shift を離したあとに入る
        XCTAssertTrue(shift.isUppercase)
        shift.didType()
        XCTAssertEqual(shift.mode, .off)
    }

    /// 外で状態が替わったとき (Aa のキーなど) に合わせる。押している間は合わせない
    func testSyncFromOutside() {
        var shift = HaniWordShiftKey()
        shift.sync(mode: .locked)
        XCTAssertEqual(shift.mode, .locked)
        shift.touchDown(at: at(0))
        XCTAssertEqual(shift.mode, .off)
        shift.sync(mode: .locked)
        XCTAssertEqual(shift.mode, .off, "押している間は外の状態で上書きしない")
        shift.touchUp(at: at(0.1))
        shift.sync(mode: .once)
        XCTAssertEqual(shift.mode, .once)
        // 外から 1 回押しにされたあとの押しは 2 回押しの 2 回目にはならない (解除)
        shift.touchDown(at: at(0.2))
        XCTAssertEqual(shift.mode, .off)
    }

    /// 取り消し (指がキーボードの外へ) は離したのと同じ
    func testCancelBehavesLikeRelease() {
        var shift = HaniWordShiftKey()
        shift.touchDown(at: at(0))
        shift.didType()
        shift.touchCancelled(at: at(0.5))
        XCTAssertFalse(shift.isHeld)
        XCTAssertEqual(shift.mode, .off)
    }
}
