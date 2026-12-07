//
//  HaniWordRechoiceTests.swift
//  HaniWord: 選び直しの見分け (HaniWordRechoice)。例は自作。
//  iPad のシミュレーター (KeyboardViewsTests) と Linux (LocalPackages/HaniWordKeyboardLogicLinux、このファイルへのリンク) の両方で流す。
//

import Foundation
#if canImport(KeyboardViews)
@testable import KeyboardViews
#else
@testable import HaniWordKeyboardLogic
#endif
import XCTest

final class HaniWordRechoiceTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_000_000)

    private func check(reading: String = "かがく", text: String = "化学", after seconds: TimeInterval = 10, left: String = "きょうの") -> Bool {
        HaniWordRechoice.isRechoice(previousReading: "かがく", previousText: "科学", previousAt: self.start,
                                    reading: reading, text: text, now: self.start.addingTimeInterval(seconds), leftText: left)
    }

    func testRechoiceAfterDeletingTheFirstChoice() {
        XCTAssertTrue(self.check())
    }

    func testSameChoiceAgainIsNotRechoice() {
        XCTAssertFalse(self.check(text: "科学"))
    }

    func testOtherReadingIsNotRechoice() {
        XCTAssertFalse(self.check(reading: "かがくの"))
    }

    func testTooLateIsNotRechoice() {
        XCTAssertTrue(self.check(after: 60))
        XCTAssertFalse(self.check(after: 61))
    }

    /// 前の字が左に残っている (消さずに続けて同じ読みを打った) なら選び直しでない
    func testFirstChoiceStillThereIsNotRechoice() {
        XCTAssertFalse(self.check(left: "きょうの科学"))
    }

    /// T1 を確定したときの左の文脈と今の左の文脈が同じとき (T1 を消して同じ所に打ち直した) だけ。T1 のあとに字を足してから打ったときは違う
    func testSamePlaceOnly() {
        func check(left: String) -> Bool {
            HaniWordRechoice.isRechoice(previousReading: "かがく", previousText: "科学", previousAt: self.start, previousLeft: "きょうの",
                                        reading: "かがく", text: "化学", now: self.start.addingTimeInterval(5), leftText: left)
        }
        XCTAssertTrue(check(left: "きょうの"))
        XCTAssertFalse(check(left: "きょうの科学、"))
    }
}
