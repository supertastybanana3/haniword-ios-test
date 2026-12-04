import CustardKit
import Foundation
import KeyboardThemes
import SwiftUI

// A general unified key model that can expose both flick (four-way) and linear (long-press) variations.
struct UnifiedGeneralKeyModel<Extension: ApplicationSpecificKeyboardViewExtension>: UnifiedKeyModelProtocol {
    enum ColorRole {
        case normal
        case special
        case selected
        case unimportant
    }

    private let labelType: KeyLabelType
    private let centerPress: [ActionType]
    private let centerLongpress: LongpressActionType
    private let flickMap: [FlickDirection: UnifiedVariation]
    private let linearVariations: [QwertyVariationsModel.VariationElement]
    private let linearDirection: VariationsViewDirection
    private let showsBubbleFlag: Bool
    private let colorRole: ColorRole
    private let shouldUppercaseForEnglish: Bool

    init(
        labelType: KeyLabelType,
        pressActions: [ActionType],
        longPressActions: LongpressActionType,
        flick: [FlickDirection: UnifiedVariation],
        linearVariations: [QwertyVariationsModel.VariationElement],
        linearDirection: VariationsViewDirection = .center,
        showsTapBubble: Bool,
        colorRole: ColorRole,
        shouldUppercaseForEnglish: Bool = false
    ) {
        self.labelType = labelType
        self.centerPress = pressActions
        self.centerLongpress = longPressActions
        self.flickMap = flick
        self.linearVariations = linearVariations
        self.linearDirection = linearDirection
        self.showsBubbleFlag = showsTapBubble
        self.colorRole = colorRole
        self.shouldUppercaseForEnglish = shouldUppercaseForEnglish
    }

    func pressActions(variableStates: VariableStates) -> [ActionType] {
        if let shifted = shiftedPunctuation(states: variableStates) {
            return shifted.actions
        }
        return centerPress
    }

    /// HaniWord: 英語の面で shift が入っているとき、「!,」「?.」は上の字だけを見せ、押すと上の字 (純正の英語の shift、kb_v09)
    private func shiftedPunctuation(states: VariableStates) -> (text: String, actions: [ActionType])? {
        guard colorRole == .normal,
              states.keyboardLanguage == .en_US,
              states.boolStates.isShifted || states.boolStates.isCapsLocked,
              case let .symbols(symbols) = labelType, symbols.count == 2,
              let bottom = flickMap[.bottom], case let .text(text) = bottom.label, text == symbols[0] else {
            return nil
        }
        return (text, bottom.pressActions)
    }
    func longPressActions(variableStates _: VariableStates) -> LongpressActionType {
        centerLongpress
    }

    func variationSpace(variableStates _: VariableStates) -> UnifiedVariationSpace {
        if !flickMap.isEmpty {
            return .fourWay(flickMap)
        } else if !linearVariations.isEmpty {
            return .linear(linearVariations, direction: linearDirection)
        } else {
            return .none
        }
    }

    @MainActor func showsTapBubble(variableStates _: VariableStates) -> Bool {
        showsBubbleFlag
    }

    func isFlickAble(to direction: FlickDirection, variableStates _: VariableStates) -> Bool {
        flickMap.keys.contains(direction)
    }

    @MainActor func getFlickVariationMap(variableStates: VariableStates) -> [FlickDirection: UnifiedVariation] {
        guard usesUppercaseLabel(states: variableStates) else {
            return flickMap
        }
        return flickMap.mapValues { $0.uppercasedForEnglishIfInputMatches() }
    }
    @MainActor func getLinearVariations(variableStates _: VariableStates) ->
    (arr: [QwertyVariationsModel.VariationElement], direction: VariationsViewDirection) { (linearVariations, linearDirection)
    }

    func label<ThemeExtension>(width: CGFloat, theme _: ThemeData<ThemeExtension>, states: VariableStates, color _: Color?) -> KeyLabel<Extension> where ThemeExtension: ApplicationSpecificKeyboardViewExtensionLayoutDependentDefaultThemeProvidable {
        if usesUppercaseLabel(states: states) {
            return KeyLabel(
                labelType.uppercasedForEnglishIfInputMatches(
                    pressActions: centerPress,
                    flickMap: flickMap
                ),
                width: width
            )
        }
        return KeyLabel(labelType, width: width)
    }

    private func usesUppercaseLabel(states: VariableStates) -> Bool {
        shouldUppercaseForEnglish
            && (states.boolStates.isCapsLocked || states.boolStates.isShifted)
            && [.en_US, .ja_JP].contains(states.keyboardLanguage)
    }

    @MainActor
    func backgroundStyleWhenUnpressed<ThemeExtension>(states _: VariableStates, theme: ThemeData<ThemeExtension>) -> UnifiedKeyBackgroundStyleValue where ThemeExtension: ApplicationSpecificKeyboardViewExtensionLayoutDependentDefaultThemeProvidable {
        switch colorRole {
        case .normal: (theme.normalKeyFillColor.color, theme.normalKeyFillColor.blendMode)
        case .special: (theme.specialKeyFillColor.color, theme.specialKeyFillColor.blendMode)
        case .selected: (theme.pushedKeyFillColor.color, theme.pushedKeyFillColor.blendMode)
        case .unimportant: (Color(white: 0, opacity: 0.001), .normal)
        }
    }

    func feedback(variableStates: VariableStates) {
        centerPress.first?.feedback(variableStates: variableStates, extension: Extension.self)
    }

    func usesSpecialPressedColor(variableStates _: VariableStates) -> Bool {
        colorRole == .special
    }

    func nativePadLabelPlacement(variableStates: VariableStates) -> NativePadLabelPlacement {
        switch colorRole {
        case .special:
            if case .text = labelType {
                return .cornerText
            }
            return .corner
        case .selected, .unimportant:
            return .center
        case .normal:
            break
        }
        if let shifted = shiftedPunctuation(states: variableStates) {
            return .letter(main: shifted.text, hint: nil)
        }
        if case let .symbols(symbols) = labelType, symbols.count == 2 {
            return .stacked(top: symbols[0], bottom: symbols[1])
        }
        // 1 字のキーだけ、純正の字のキーの置き方にする
        guard case let .text(text) = labelType, text.count == 1 else {
            return .center
        }
        // 「ー」のように字の高さの中ほどに線がある字は、字のキーの置き方（下寄り）だとアンダーバーに見える。
        // 純正も上下の中ほどに置いているので中央にする（12-03 実機）
        if ["ー", "－", "—", "-", "〜", "~", "・"].contains(text) {
            return .center
        }
        let main = usesUppercaseLabel(states: variableStates) ? text.uppercased() : text
        var hint: String?
        if let variation = flickMap[.bottom], case let .text(flickText) = variation.label {
            hint = flickText
        }
        return .letter(main: main, hint: hint)
    }

    func firesOnTouchDown(variableStates: VariableStates) -> Bool {
        // iPad の純正の削除キーは押したときに 1 字消す（字のキーは離したときに入る）
        variableStates.layoutIdiom == .pad && centerPress == [.delete(1)]
    }
}
