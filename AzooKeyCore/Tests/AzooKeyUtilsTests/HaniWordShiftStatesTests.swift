import AzooKeyUtils
@testable import KeyboardViews
import UIKit
import XCTest

/// HaniWord: iPad の shift の押し方 (VariableStates+HaniWordShift) が、大文字にするかの印 (boolStates) に正しく書かれるか。
/// 大文字は今までどおり boolStates の isShifted・isCapsLocked を見て KeyboardActionManager が付け、英字の打ち分けへ渡る。
@MainActor
final class HaniWordShiftStatesTests: XCTestCase {
    private func makeStates(idiom: KeyboardLayoutIdiom) -> VariableStates {
        VariableStates(
            interfaceWidth: 834,
            orientation: .vertical,
            clipboardHistoryManagerConfig: ClipboardHistoryManagerConfig(),
            tabManagerConfig: TabManagerConfig(),
            userDefaults: UserDefaults(suiteName: "HaniWordShiftStatesTests.\(UUID().uuidString)")!,
            layoutIdiom: idiom
        )
    }

    private let t0 = Date(timeIntervalSinceReferenceDate: 2_000)

    func testPadSingleTapHoldAndDoubleTap() {
        let states = makeStates(idiom: .pad)
        XCTAssertTrue(states.usesNativeShiftBehavior)

        // 1 回押し: 押した瞬間に大文字、1 字で戻る
        states.shiftKeyTouchDown(at: t0)
        XCTAssertTrue(states.boolStates.isShifted)
        states.shiftKeyTouchUp(at: t0.addingTimeInterval(0.08))
        XCTAssertTrue(states.boolStates.isShifted)
        states.shiftKeyDidType()
        XCTAssertFalse(states.boolStates.isShifted)
        XCTAssertFalse(states.boolStates.isCapsLocked)

        // 押したまま打つ: 押している間は大文字、離すと戻る
        states.shiftKeyTouchDown(at: t0.addingTimeInterval(2))
        states.shiftKeyDidType()
        states.shiftKeyDidType()
        XCTAssertTrue(states.boolStates.isShifted)
        states.shiftKeyTouchUp(at: t0.addingTimeInterval(3))
        XCTAssertFalse(states.boolStates.isShifted)

        // 2 回押し: 固定 (印は isCapsLocked)。打っても固定のまま、もう一度押すと解除
        states.shiftKeyTouchDown(at: t0.addingTimeInterval(5))
        states.shiftKeyTouchUp(at: t0.addingTimeInterval(5.08))
        states.shiftKeyTouchDown(at: t0.addingTimeInterval(5.25))
        XCTAssertTrue(states.boolStates.isCapsLocked)
        XCTAssertFalse(states.boolStates.isShifted)
        states.shiftKeyTouchUp(at: t0.addingTimeInterval(5.33))
        states.shiftKeyDidType()
        XCTAssertTrue(states.boolStates.isCapsLocked)
        states.shiftKeyTouchDown(at: t0.addingTimeInterval(8))
        states.shiftKeyTouchUp(at: t0.addingTimeInterval(8.1))
        XCTAssertFalse(states.boolStates.isCapsLocked)
        XCTAssertFalse(states.boolStates.isShifted)
    }

    /// Aa のキーなど、外で isShifted を入れたときも、字を打てば戻る (今までの「shift を切る」と同じ)
    func testExternalShiftIsClearedByTyping() {
        let states = makeStates(idiom: .phone)
        XCTAssertFalse(states.usesNativeShiftBehavior)
        states.boolStates.isShifted = true
        states.shiftKeyDidType()
        XCTAssertFalse(states.boolStates.isShifted)
        states.boolStates.isCapsLocked = true
        states.shiftKeyDidType()
        XCTAssertTrue(states.boolStates.isCapsLocked)
    }

    /// shift の印: 1 回押しは塗った矢印、固定は下線つきの塗った矢印 (純正の shift.fill・capslock.fill)
    func testShiftKeyModelUsesNativeLifecycleOnPad() {
        let model = QwertyShiftKeyModel<AzooKeyKeyboardViewExtension>()
        let pad = makeStates(idiom: .pad)
        XCTAssertTrue(model.handlesPressLifecycle(variableStates: pad))
        XCTAssertTrue(model.longPressActions(variableStates: pad).isEmpty, "iPad では長押しで固定にしない")
        let phone = makeStates(idiom: .phone)
        XCTAssertFalse(model.handlesPressLifecycle(variableStates: phone))
        XCTAssertFalse(model.longPressActions(variableStates: phone).isEmpty)
    }
}
