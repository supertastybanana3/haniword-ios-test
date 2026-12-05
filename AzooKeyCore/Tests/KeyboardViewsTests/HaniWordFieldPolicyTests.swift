//
//  HaniWordFieldPolicyTests.swift
//  HaniWord: 入力欄の種類ごとの始めのタブと学習の決まり (HaniWordFieldPolicy)。
//  iPad のシミュレーター (KeyboardViewsTests) と Linux (LocalPackages/HaniWordKeyboardLogicLinux、このファイルへのリンク) の両方で流す。
//

#if canImport(KeyboardViews)
@testable import KeyboardViews
#else
@testable import HaniWordKeyboardLogic
#endif
import XCTest

final class HaniWordFieldPolicyTests: XCTestCase {
    func testLatinFieldsStartInLatinAndDoNotLearn() {
        for kind in [HaniWordFieldKind.username, .password, .newPassword, .emailAddress] {
            XCTAssertEqual(HaniWordFieldPolicy.rule(kind), .init(tab: .latin, learns: false), "\(kind)")
        }
    }

    func testCodeFieldsStartInNumberPadAndDoNotLearn() {
        for kind in [HaniWordFieldKind.oneTimeCode, .creditCardNumber, .creditCardSecurityCode, .creditCardExpiration] {
            XCTAssertEqual(HaniWordFieldPolicy.rule(kind), .init(tab: .numberPad, learns: false), "\(kind)")
        }
    }

    func testOrdinaryFieldsKeepTheTabAndLearn() {
        XCTAssertNil(HaniWordFieldPolicy.rule(nil))
    }
}
