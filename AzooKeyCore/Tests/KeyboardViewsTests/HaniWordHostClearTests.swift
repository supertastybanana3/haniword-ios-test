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
}
