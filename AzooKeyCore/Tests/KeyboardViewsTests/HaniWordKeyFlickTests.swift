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

    /// 途中で戻す: しきい値を越えたあと上へ戻せば、引き具合も戻る
    func testPullBackProgress() {
        let path: [(Double, Double)] = [(0, 10), (0, 30), (0, 18), (0, 4)]
        let commits = path.map { HaniWordKeyFlick.commits(dx: $0.0, dy: $0.1, threshold: threshold) }
        XCTAssertEqual(commits, [false, true, false, false])
        XCTAssertEqual(HaniWordKeyFlick.progress(dx: 0, dy: 4, threshold: threshold), 0.16, accuracy: 1e-9)
    }

    /// 純正の実測 (12-05、iPadOS 27.2。画素は pt の 2 倍): 台本の動きをそのまま当てる
    func testNativeMeasurement() {
        let pt = { (px: Double) in px / 2 }
        // f2: w を下へ 10〜80px は元の字、110px で上の字
        for px in [10.0, 20, 30, 40, 50, 60, 70, 80] {
            XCTAssertEqual(HaniWordKeyFlick.outcome(path: [(0, pt(px))]), .original, "\(px)px")
        }
        XCTAssertEqual(HaniWordKeyFlick.outcome(path: [(0, pt(110))]), .flicked)
        // f5: 90px はどの速さでも元の字
        XCTAssertEqual(HaniWordKeyFlick.outcome(path: [(0, pt(45)), (0, pt(90))]), .original)
        // f3: 110px 引いて押した所へ戻す・55px まで戻す → 取り消し。30px で止めてから 110px → 上の字
        XCTAssertEqual(HaniWordKeyFlick.outcome(path: [(0, pt(110)), (0, pt(0))]), .cancelled)
        XCTAssertEqual(HaniWordKeyFlick.outcome(path: [(0, pt(110)), (0, pt(55))]), .cancelled)
        XCTAssertEqual(HaniWordKeyFlick.outcome(path: [(0, pt(30)), (0, pt(110))]), .flicked)
        // f4: 斜め (±80, 80) と (120, 60) は元の字、(−40, 110) は上の字
        XCTAssertEqual(HaniWordKeyFlick.outcome(path: [(pt(80), pt(80))]), .original)
        XCTAssertEqual(HaniWordKeyFlick.outcome(path: [(pt(-80), pt(80))]), .original)
        XCTAssertEqual(HaniWordKeyFlick.outcome(path: [(pt(120), pt(60))]), .original)
        XCTAssertEqual(HaniWordKeyFlick.outcome(path: [(pt(-40), pt(110))]), .flicked)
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

    /// 字の動きの遊び: タップの小さなずれでは 0、そこから先はしきい値で 1。離したときに入る字の決まりは替わらない
    func testVisualProgressHasSlop() {
        let threshold = HaniWordKeyFlick.threshold
        let slop = HaniWordKeyFlick.visualSlop
        for dy in [-20.0, 0, 1, slop / 2, slop] {
            XCTAssertEqual(HaniWordKeyFlick.visualProgress(dx: 0, dy: dy, threshold: threshold), 0, "\(dy)")
        }
        XCTAssertEqual(HaniWordKeyFlick.visualProgress(dx: 0, dy: (threshold + slop) / 2, threshold: threshold), 0.5, accuracy: 1e-9)
        XCTAssertEqual(HaniWordKeyFlick.visualProgress(dx: 60, dy: 20, threshold: threshold), 0)
        for dy in stride(from: 0.0, through: 80, by: 0.5) {
            let visual = HaniWordKeyFlick.visualProgress(dx: 0, dy: dy, threshold: threshold)
            XCTAssertEqual(visual >= 1, HaniWordKeyFlick.commits(dx: 0, dy: dy, threshold: threshold), "\(dy)")
        }
        // しきい値が遊びより小さいときは、遊びなし
        XCTAssertEqual(HaniWordKeyFlick.visualProgress(dx: 0, dy: 4, threshold: 8), 0.5, accuracy: 1e-9)
    }

    /// しきい値の設定 (キーフリックの感度) が違っても同じ割合
    func testThresholdScales() {
        XCTAssertEqual(HaniWordKeyFlick.progress(dx: 0, dy: 20, threshold: 40), 0.5, accuracy: 1e-9)
        XCTAssertFalse(HaniWordKeyFlick.commits(dx: 0, dy: 30, threshold: 40))
        XCTAssertEqual(HaniWordKeyFlick.progress(dx: 0, dy: 10, threshold: 0), 0)
    }
}
