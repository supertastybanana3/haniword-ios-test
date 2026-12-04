//
//  AltInputFactoryTests.swift
//  HaniWord: 中身が入っていない組み立てでは、入力の道を作らない
//

import HaniWordAltInput
import HaniWordAltInputCore
import XCTest

final class AltInputFactoryTests: XCTestCase {
    func testToggleStates() {
        var on = false
        on = AltInputToggle.next(on, .key(available: false))
        XCTAssertFalse(on)
        on = AltInputToggle.next(on, .key(available: true))
        XCTAssertTrue(on)
        on = AltInputToggle.next(on, .language(.ja_JP))
        XCTAssertTrue(on)
        on = AltInputToggle.next(on, .language(.none))
        XCTAssertTrue(on)
        on = AltInputToggle.next(on, .language(.en_US))
        XCTAssertFalse(on)
        on = AltInputToggle.next(on, .language(.ja_JP))
        XCTAssertFalse(on)
        on = AltInputToggle.next(on, .key(available: true))
        XCTAssertTrue(on)
        XCTAssertFalse(AltInputToggle.next(on, .language(.el_GR)))
        XCTAssertFalse(AltInputToggle.next(on, .key(available: true)))
    }
}
