//
//  HaniWordHostClearTests.swift
//  HaniWord: アプリが入力欄を空にした (送信) かの見分け (HaniWordHostClear)。
//  iPad のシミュレーター (KeyboardViewsTests) と Linux (LocalPackages/HaniWordKeyboardLogicLinux、このファイルへのリンク) の両方で流す。
//

#if canImport(KeyboardViews)
@testable import KeyboardViews
#else
@testable import HaniWordKeyboardLogic
#endif
import XCTest

final class HaniWordHostClearTests: XCTestCase {
    private func cleared(own: Bool = true, after: Bool?, now: Bool?, left: String = "", center: String = "", right: String = "") -> Bool {
        HaniWordHostClear.isHostCleared(hasOwnMarkedText: own, hasTextAfterOwnWrite: after, hasTextNow: now, left: left, center: center, right: right)
    }

    /// 替わりあり: 書いた直後は真、今は偽で、左・中・右が空 → アプリが欄を空にした
    func testChangedToFalseIsHostClear() {
        XCTAssertTrue(self.cleared(after: true, now: false))
    }

    /// 替わりなし: 書いた直後も今も真 (自分の下線の字が残っている) → 空にしていない
    func testStillTrueIsNotHostClear() {
        XCTAssertFalse(self.cleared(after: true, now: true))
    }

    /// 初めから偽: 下線の字だけで hasText が偽になる作りの欄 → 替わりが無いので何もしない
    func testFalseFromTheStartDoesNothing() {
        XCTAssertFalse(self.cleared(after: false, now: false))
        XCTAssertFalse(self.cleared(after: nil, now: false))
        XCTAssertFalse(self.cleared(after: true, now: nil))
    }

    /// 欄に字が残っている・自分の下線の字を出していないときは、空にしたとみない
    func testOtherTextOrNoOwnMarkedText() {
        XCTAssertFalse(self.cleared(after: true, now: false, left: "a"))
        XCTAssertFalse(self.cleared(after: true, now: false, center: "a"))
        XCTAssertFalse(self.cleared(after: true, now: false, right: "a"))
        XCTAssertFalse(self.cleared(own: false, after: true, now: false))
    }

    private func leftover(own: Bool = true, now: Bool? = true, elapsed: Int? = 100, other: Bool = true, left: String = "", center: String = "", right: String = "") -> Bool {
        HaniWordHostClear.isLeftoverAfterHostClear(hasOwnMarkedText: own, hasTextNow: now, millisecondsSinceOwnWrite: elapsed, hadOtherText: other, left: left, center: center, right: right)
    }

    /// ほかの字があった欄が空になり、書いたばかりの自分の下線の字だけが残った → 消す
    func testLateMarkedTextAfterHostClearIsLeftover() {
        XCTAssertTrue(self.leftover())
        XCTAssertTrue(self.leftover(elapsed: HaniWordHostClear.leftoverWindow))
    }

    /// 欄が本当に空・書いてから時間がたった・前から空の欄・ほかの字が残っている・自分の下線の字が無い → 消さない
    func testOthersAreNotLeftover() {
        XCTAssertFalse(self.leftover(now: false))
        XCTAssertFalse(self.leftover(now: nil))
        XCTAssertFalse(self.leftover(elapsed: HaniWordHostClear.leftoverWindow + 1))
        XCTAssertFalse(self.leftover(elapsed: nil))
        XCTAssertFalse(self.leftover(other: false))
        XCTAssertFalse(self.leftover(left: "a"))
        XCTAssertFalse(self.leftover(center: "a"))
        XCTAssertFalse(self.leftover(right: "a"))
        XCTAssertFalse(self.leftover(own: false))
    }
}
