import Foundation
import KeyboardThemes
import SwiftUI

struct QwertyShiftKeyModel<Extension: ApplicationSpecificKeyboardViewExtension>: UnifiedKeyModelProtocol {
    func pressActions(variableStates: VariableStates) -> [ActionType] {
        if variableStates.boolStates.isCapsLocked {
            return [.setBoolState(VariableStates.BoolStates.isCapsLockedKey, .off)]
        } else if variableStates.boolStates.isShifted {
            return [.setBoolState(VariableStates.BoolStates.isShiftedKey, .off)]
        } else {
            return [.setBoolState(VariableStates.BoolStates.isShiftedKey, .on)]
        }
    }

    func longPressActions(variableStates: VariableStates) -> LongpressActionType {
        // HaniWord: iPad の純正は長押しで固定にしない (押したまま字を打てる)
        if variableStates.usesNativeShiftBehavior {
            return .none
        }
        return .init(start: [.setBoolState(VariableStates.BoolStates.isCapsLockedKey, .toggle)])
    }

    /// HaniWord: iPad では押した瞬間に入れ、離したときに押したまま打ったかで戻す (HaniWordShiftKey)
    func handlesPressLifecycle(variableStates: VariableStates) -> Bool {
        variableStates.usesNativeShiftBehavior
    }

    @MainActor func pressBegan(variableStates: VariableStates, at time: Date) {
        variableStates.shiftKeyTouchDown(at: time)
    }

    @MainActor func pressEnded(variableStates: VariableStates, at time: Date) {
        variableStates.shiftKeyTouchUp(at: time)
    }

    func doublePressActions(variableStates: VariableStates) -> [ActionType] {
        if variableStates.boolStates.isCapsLocked {
            return []
        } else {
            return [.setBoolState(VariableStates.BoolStates.isCapsLockedKey, .on)]
        }
    }

    func variationSpace(variableStates _: VariableStates) -> UnifiedVariationSpace {
        .none
    }

    func label<ThemeExtension>(width: CGFloat, theme _: ThemeData<ThemeExtension>, states: VariableStates, color: Color?) -> KeyLabel<Extension> where ThemeExtension: ApplicationSpecificKeyboardViewExtensionLayoutDependentDefaultThemeProvidable {
        if states.boolStates.isCapsLocked {
            return KeyLabel(.image("capslock.fill"), width: width, textColor: color)
        } else if states.boolStates.isShifted {
            return KeyLabel(.image("shift.fill"), width: width, textColor: color)
        } else {
            return KeyLabel(.image("shift"), width: width, textColor: color)
        }
    }

    func backgroundStyleWhenUnpressed<ThemeExtension>(states _: VariableStates, theme: ThemeData<ThemeExtension>) -> UnifiedKeyBackgroundStyleValue where ThemeExtension: ApplicationSpecificKeyboardViewExtensionLayoutDependentDefaultThemeProvidable {
        (theme.specialKeyFillColor.color, theme.specialKeyFillColor.blendMode)
    }

    func feedback(variableStates _: VariableStates) {
        KeyboardFeedback<Extension>.tabOrOtherKey()
    }

    func usesSpecialPressedColor(variableStates _: VariableStates) -> Bool {
        true
    }
}
