//
//  HaniWordMistapUndoTests.swift
//  HaniWord: 削除キーのつもりで真上の候補を押したときに、次の削除キーで確定を取り消すかの決まり。
//  iPad のシミュレーター (KeyboardViewsTests) と Linux (LocalPackages/HaniWordKeyboardLogicLinux) の両方で流す。
//

import Foundation
#if canImport(KeyboardViews)
@testable import KeyboardViews
#else
@testable import HaniWordKeyboardLogic
#endif
import XCTest

final class HaniWordMistapUndoTests: XCTestCase {
    private let key = CGRect(x: 1000, y: 60, width: 90, height: 60)
    private let start = Date(timeIntervalSinceReferenceDate: 1000)

    private func undo(x: Double = 1040, y: Double = 30, tapAfter: TimeInterval = 0, deleteAfter: TimeInterval = 0.5) -> Bool {
        HaniWordMistapUndo.shouldUndo(
            tap: .init(location: CGPoint(x: x, y: y), at: self.start.addingTimeInterval(tapAfter)),
            deleteKey: self.key, committedAt: self.start, now: self.start.addingTimeInterval(deleteAfter)
        )
    }

    /// 真上の候補を押した直後だけ。ほかの所の候補・時間がたったあとは、ふつうに 1 字消す
    func testOnlyRightAfterTapAboveDeleteKey() {
        XCTAssertTrue(self.undo())
        XCTAssertTrue(self.undo(x: 995))
        XCTAssertTrue(self.undo(x: 1095))
        XCTAssertFalse(self.undo(x: 980))
        XCTAssertFalse(self.undo(x: 200))
        XCTAssertTrue(self.undo(deleteAfter: 3))
        XCTAssertFalse(self.undo(deleteAfter: 3.1))
        XCTAssertFalse(self.undo(deleteAfter: -1))
    }

    /// 押した位置の知らせは、確定の前に来ても後に来てもよい。前の候補を押したときの位置は使わない
    func testTapBelongsToCommit() {
        XCTAssertTrue(self.undo(tapAfter: -0.3))
        XCTAssertTrue(self.undo(tapAfter: 0.3))
        XCTAssertFalse(self.undo(tapAfter: -1.5))
        XCTAssertFalse(HaniWordMistapUndo.shouldUndo(tap: nil, deleteKey: self.key, committedAt: self.start, now: self.start))
    }

    /// 削除キーの枠が分からないとき・位置が数でないとき・キーより下のときは取り消さない
    func testBrokenGeometry() {
        let tap = HaniWordMistapUndo.Tap(location: CGPoint(x: 1040, y: 30), at: self.start)
        XCTAssertFalse(HaniWordMistapUndo.shouldUndo(tap: tap, deleteKey: nil, committedAt: self.start, now: self.start))
        XCTAssertFalse(HaniWordMistapUndo.shouldUndo(tap: tap, deleteKey: .zero, committedAt: self.start, now: self.start))
        XCTAssertFalse(self.undo(x: .nan))
        XCTAssertFalse(self.undo(y: 200))
    }
}
