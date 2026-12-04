//
//  HaniWordKeyFlickTests.swift
//  HaniWord: iPad のキーフリック (下へ引くと上の小さな字) の引き具合・入る字・長押しの一覧をやめる所を、座標を差し替えて確かめる。
//  iPad のシミュレーター (KeyboardViewsTests) と Linux (LocalPackages/HaniWordKeyboardLogicLinux) の両方で流す。
//

import Foundation
#if canImport(KeyboardViews)
@testable import KeyboardViews
#else
@testable import HaniWordKeyboardLogic
#endif
import XCTest

final class HaniWordKeyFlickTests: XCTestCase {
    private let threshold = 25.0

    /// まっすぐ下へ: しきい値までは引き具合が比例し、しきい値で上の字
    func testStraightDownProgressAndCommit() {
        XCTAssertEqual(HaniWordKeyFlick.progress(dx: 0, dy: 0, threshold: threshold), 0)
        XCTAssertEqual(HaniWordKeyFlick.progress(dx: 0, dy: 12.5, threshold: threshold), 0.5, accuracy: 1e-9)
        XCTAssertFalse(HaniWordKeyFlick.commits(dx: 0, dy: 24.9, threshold: threshold))
        XCTAssertTrue(HaniWordKeyFlick.commits(dx: 0, dy: 25, threshold: threshold))
        XCTAssertEqual(HaniWordKeyFlick.progress(dx: 0, dy: 80, threshold: threshold), 1)
    }

    /// 途中で戻す: しきい値を越えたあと上へ戻せば、元の字 (引き具合も戻る)
    func testPullBackCancels() {
        let path: [(Double, Double)] = [(0, 10), (0, 30), (0, 18), (0, 4)]
        let commits = path.map { HaniWordKeyFlick.commits(dx: $0.0, dy: $0.1, threshold: threshold) }
        XCTAssertEqual(commits, [false, true, false, false])
        XCTAssertEqual(HaniWordKeyFlick.progress(dx: 0, dy: 4, threshold: threshold), 0.16, accuracy: 1e-9)
    }

    /// 斜め: 横の動きが縦の 1.5 倍までは下へ引いたと見なす。それより横なら元の字。上へは何もしない
    func testDiagonalAndOtherDirections() {
        XCTAssertTrue(HaniWordKeyFlick.commits(dx: 30, dy: 25, threshold: threshold))
        XCTAssertTrue(HaniWordKeyFlick.commits(dx: -37.5, dy: 25, threshold: threshold))
        XCTAssertFalse(HaniWordKeyFlick.commits(dx: 40, dy: 25, threshold: threshold))
        XCTAssertEqual(HaniWordKeyFlick.progress(dx: 60, dy: 5, threshold: threshold), 0)
        XCTAssertEqual(HaniWordKeyFlick.progress(dx: 0, dy: -30, threshold: threshold), 0)
    }

    /// 下へ少し引いたら長押しの一覧をやめる。押したままの小さな揺れや横の動きではやめない
    func testLongPressCancel() {
        XCTAssertFalse(HaniWordKeyFlick.cancelsLongPress(dx: 2, dy: 4))
        XCTAssertFalse(HaniWordKeyFlick.cancelsLongPress(dx: 30, dy: 10))
        XCTAssertFalse(HaniWordKeyFlick.cancelsLongPress(dx: 0, dy: -20))
        XCTAssertTrue(HaniWordKeyFlick.cancelsLongPress(dx: 0, dy: HaniWordKeyFlick.longPressCancelDistance))
        XCTAssertTrue(HaniWordKeyFlick.cancelsLongPress(dx: 8, dy: 12))
    }

    /// しきい値の設定 (キーフリックの感度) が違っても同じ割合
    func testThresholdScales() {
        XCTAssertEqual(HaniWordKeyFlick.progress(dx: 0, dy: 20, threshold: 40), 0.5, accuracy: 1e-9)
        XCTAssertFalse(HaniWordKeyFlick.commits(dx: 0, dy: 30, threshold: 40))
        XCTAssertEqual(HaniWordKeyFlick.progress(dx: 0, dy: 10, threshold: 0), 0)
    }
}
