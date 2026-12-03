import Foundation
import KeyboardThemes
import SwiftUI

struct QwertySpaceKeyModel<Extension: ApplicationSpecificKeyboardViewExtension>: UnifiedKeyModelProtocol {
    func pressActions(variableStates _: VariableStates) -> [ActionType] {
        [.input(" ")]
    }
    func longPressActions(variableStates: VariableStates) -> LongpressActionType {
        if usesTrackpad(variableStates: variableStates) {
            // 長押しはトラックパッドにする（UnifiedGenericKeyView が扱う）
            return .none
        }
        return .init(start: [.setCursorBar(.toggle)])
    }

    func usesTrackpad(variableStates: VariableStates) -> Bool {
        Design.usesNativePadMetrics(context: variableStates.layoutContext)
    }
    func variationSpace(variableStates _: VariableStates) -> UnifiedVariationSpace {
        .none
    }

    func label<ThemeExtension>(width: CGFloat, theme _: ThemeData<ThemeExtension>, states: VariableStates, color: Color?) -> KeyLabel<Extension> where ThemeExtension: ApplicationSpecificKeyboardViewExtensionLayoutDependentDefaultThemeProvidable {
        switch states.keyboardLanguage {
        case .el_GR:
            return KeyLabel(.text("διάστημα"), width: width, textSize: .small, textColor: color)
        case .en_US:
            return KeyLabel(.text("space"), width: width, textSize: .small, textColor: color)
        case .ja_JP, .none:
            return KeyLabel(.text("空白"), width: width, textSize: .small, textColor: color)
        }
    }

    func backgroundStyleWhenUnpressed<ThemeExtension>(states _: VariableStates, theme: ThemeData<ThemeExtension>) -> UnifiedKeyBackgroundStyleValue where ThemeExtension: ApplicationSpecificKeyboardViewExtensionLayoutDependentDefaultThemeProvidable {
        (theme.normalKeyFillColor.color, theme.normalKeyFillColor.blendMode)
    }
    func feedback(variableStates _: VariableStates) {
        KeyboardFeedback<Extension>.click()
    }

    func nativePadLabelPlacement(variableStates: VariableStates) -> NativePadLabelPlacement {
        // 純正の iPad の空白キーは字を出さず、右下に小さく入力の言語を出す
        switch variableStates.keyboardLanguage {
        case .en_US:
            .space("EN")
        case .el_GR:
            .space("EL")
        case .ja_JP, .none:
            .space("あ")
        }
    }
}
