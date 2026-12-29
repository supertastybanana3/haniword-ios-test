//
//  VariableStates.swift
//  Keyboard
//
//  Created by ensan on 2021/02/06.
//  Copyright © 2021 ensan. All rights reserved.
//

import CustardKit
import Foundation
import enum KanaKanjiConverterModule.InputStyle
import enum KanaKanjiConverterModule.KeyboardLanguage
import SwiftUI
import SwiftUIUtils
import SwiftUtils
import UIKit

/// 実行中変更され、かつViewがvariationSpace(variableStates: VariableStates)変更を検知できるべき値。
public final class VariableStates: ObservableObject {
    @MainActor public init(
        interfaceWidth: CGFloat? = nil,
        orientation: KeyboardOrientation? = nil,
        clipboardHistoryManagerConfig: any ClipboardHistoryManagerConfiguration,
        tabManagerConfig: any TabManagerConfiguration,
        userDefaults: UserDefaults,
        sharedUserDefaults: UserDefaults? = nil,
        layoutIdiom: KeyboardLayoutIdiom? = nil
    ) {
        self.layoutIdiom = layoutIdiom ?? .current
        self.tabManager = TabManager(config: tabManagerConfig)
        self.clipboardHistoryManager = ClipboardHistoryManager(config: clipboardHistoryManagerConfig)
        self.keyboardInternalSettingManager = KeyboardInternalSettingManager(userDefaults: userDefaults)
        self.reportSuggestionState = if let sharedUserDefaults {
            ReportSuggestionState(storageUserDefaults: sharedUserDefaults)
        } else {
            nil
        }
        if let interfaceWidth {
            self.setContainerWidth(interfaceWidth, orientation: orientation ?? .vertical)
        } else if let orientation {
            // 小さめの値を適当に入れる
            self.setContainerWidth(200, orientation: orientation)
        }
    }

    @MainActor
    public func setTabForPreview(_ tab: KeyboardTab.ExistentialTab) {
        self.tabManager.moveTab(
            to: .existential(tab),
            variableStates: self
        )
    }

    public struct BoolStates: CustardExpressionEvaluatorContext {
        public func getValue(for key: String) -> ExpressionValue? {
            if let boolValue = self[key] {
                return .bool(boolValue)
            }
            return nil
        }

        var isTextMagnifying = false
        var hasUpsideComponent = false
        public var isCapsLocked = false
        public var isShifted = false
        /// iPad の純正の、空白キーの長押しのトラックパッドの間
        public var isNativePadTrackpadActive = false
        /// 1 段目の左の切り替えのキーで選ぶ入力の道がオンか
        public var isModeK = false

        static let isCapsLockedKey = "isCapsLocked"
        public static let isShiftedKey = "isShifted"
        static let hasUpsideComponentKey = "is_screen_expanded"
        static let hasFullAccessKey = "has_full_access"
        // ビルトインのステートとカスタムのステートの両方を適切に扱いたい
        fileprivate var custardStates: [String: Bool] = [:]

        public func evaluateExpression(_ compiledExpression: CompiledExpression) -> Bool? {
            debug(self.custardStates)
            do {
                let condition = try CustardExpressionEvaluator(context: self).evaluate(compiledExpression: compiledExpression)
                if case let .bool(value) = condition {
                    return value
                }
                return nil
            } catch {
                debug("evaluateExpression", error)
                return nil
            }
        }

        mutating func initializeState(_ key: String, with value: Bool) {
            if !self.custardStates.keys.contains(key) {
                self.custardStates[key] = value
            }
        }

        public subscript(_ key: String) -> Bool? {
            get {
                if key == "isTextMagnifying" {
                    return self.isTextMagnifying
                } else if key == Self.hasFullAccessKey {
                    return SemiStaticStates.shared.hasFullAccess
                } else if key == Self.isCapsLockedKey {
                    return self.isCapsLocked
                } else if key == Self.isShiftedKey {
                    return self.isShifted
                } else if key == Self.hasUpsideComponentKey {
                    return self.hasUpsideComponent
                }
                return custardStates[key]
            }
            set {
                if let newValue {
                    if key == Self.hasFullAccessKey || key == Self.hasUpsideComponentKey {
                        // subscript経由ではRead Onlyにする
                        return
                    } else if key == "isTextMagnifying" {
                        self.isTextMagnifying = newValue
                    } else if key == Self.isShiftedKey {
                        self.isCapsLocked = self.isCapsLocked && !newValue
                        self.isShifted = newValue
                    } else if key == Self.isCapsLockedKey {
                        self.isShifted = self.isShifted && !newValue
                        self.isCapsLocked = newValue
                    } else {
                        custardStates[key] = newValue
                    }
                }
            }
        }
    }
    @MainActor private(set) public var inputStyle: InputStyle = .direct
    @Published private(set) public var tabManager: TabManager
    @Published public var keyboardInternalSettingManager: KeyboardInternalSettingManager
    @Published public var clipboardHistoryManager: ClipboardHistoryManager

    @Published public var keyboardLanguage: KeyboardLanguage = .ja_JP
    @Published private(set) public var keyboardOrientation: KeyboardOrientation = .vertical
    public let layoutIdiom: KeyboardLayoutIdiom

    public var layoutContext: KeyboardLayoutContext {
        KeyboardLayoutContext(
            containerWidth: containerWidth,
            orientation: keyboardOrientation,
            idiom: layoutIdiom
        )
    }

    @MainActor private(set) public var keyboardType: UIKeyboardType = .default
    @MainActor @Published private(set) public var textContentType: UITextContentType?

    /// `ResultModel`の変数
    /// HaniWord: 選ばれた候補の位置だけが替わったときは、この状態を見る画面の全部 (全部のキーなど) には知らせず、resultSelection だけで知らせる
    public var resultModel = ResultModel() {
        willSet {
            if !newValue.differsOnlyInSelection(from: self.resultModel) {
                self.objectWillChange.send()
            }
        }
        didSet {
            self.resultSelection.update(self.resultModel.selection)
        }
    }
    let resultSelection = ResultSelectionState()
    /// HaniWord: 候補の列を指で送っているか。変換の側 (InputManager) が、その間に一覧を替えないように見る
    public let candidateScroll = HaniWordCandidateScroll()

    // Bool値の変数はここにまとめる
    @Published public var boolStates = BoolStates()

    /// HaniWord: shift の押し方 (押したまま・2 回押し) の記録。大文字にするかは boolStates に書く (VariableStates+HaniWordShift.swift)
    public var shiftKey = HaniWordShiftKey()

    // 片手モードの実行時、キーボードの幅はinterfaceSizeによって決定できる。
    @Published private(set) public var containerWidth: CGFloat = 0
    @Published public var interfaceSize: CGSize = .zero
    @Published public var interfacePosition: CGPoint = .zero
    @Published public var interfaceBottomOffset: CGFloat = 0

    /// 外部では利用しないが、`enterKeyState`の更新時に必要になる
    @MainActor private(set) public var returnKeyType: UIReturnKeyType = .default
    @Published private(set) var enterKeyState: EnterKeyState = .return(.default)

    @Published public var barState: BarState = .none

    @Published var magnifyingText = ""

    @Published public var upsideComponent: UpsideComponent?

    @MainActor public func setHasUpsideComponent(_ value: Bool) {
        self.boolStates.hasUpsideComponent = value
    }

    /// 片手モード編集状態
    @Published public var resizingState: ResizingState = .fullwidth

    @Published public var maximumHeight: CGFloat = 0

    @Published public var heightScaleFromKeyboardHeightSetting: CGFloat = 1

    /// 周囲のテキストが変化した場合にインクリメントする値。変化の検出に利用する。
    /// - note: この値がどれだけ変化するかは実装によるので、変化量は意味をなさない。
    /// HaniWord: 替わったときだけ知らせる (キーを押すたびに同じ値でも書かれ、そのたびに画面の全部が描き直されていた)
    public var textChangedCount: Int = 0 {
        willSet {
            if newValue != self.textChangedCount {
                self.objectWillChange.send()
            }
        }
    }

    public struct UndoAction: Equatable {
        public init(action: ActionType, textChangedCount: Int) {
            self.action = action
            self.textChangedCount = textChangedCount
        }

        var action: ActionType
        var textChangedCount: Int
    }

    @Published public var undoAction: UndoAction?

    public struct SurroundingText: Equatable, Hashable, Sendable {
        public var leftSideText: String = ""
        public var centerText: String = ""
        public var rightSideText: String = ""
    }
    @Published private(set) public var surroundingText = SurroundingText()

    @Published public var temporalMessage: TemporalMessage?

    @Published public var reportSuggestionState: ReportSuggestionState?
    @Published public var reportDetailState: ReportDetailState?

    public func setSurroundingText(leftSide: String, center: String, rightSide: String) {
        // HaniWord: 同じ値を書いても画面の全部が描き直されるので、替わったときだけ書く (候補を送るだけのときは替わらない)
        let newValue = SurroundingText(leftSideText: leftSide, centerText: center, rightSideText: rightSide)
        if self.surroundingText != newValue {
            self.surroundingText = newValue
        }
    }

    @MainActor public var isShowingPrimaryResults: Bool {
        self.resultModel.displayState == .results
    }

    @MainActor public func primaryResultCandidate(at index: Int) -> (any ResultViewItemData)? {
        guard self.resultModel.displayState == .results else { return nil }
        guard self.resultModel.resultData.indices.contains(index) else { return nil }
        return self.resultModel.resultData[index].candidate
    }

    @MainActor public func setResizingMode(_ state: ResizingState) {
        let baseHeight = Design.keyboardHeight(context: layoutContext)
        switch state {
        case .fullwidth:
            let storedHeight = keyboardInternalSettingManager.oneHandedModeSetting.heightItem(orientation: keyboardOrientation).height
            let height = Design.usesNativePadMetrics(context: layoutContext) ? nil : storedHeight
            interfaceSize = .init(
                width: containerWidth,
                height: (height ?? baseHeight) * self.heightScaleFromKeyboardHeightSetting
            )
            interfacePosition = .zero
            interfaceBottomOffset = 0

        case .onehanded:
            break

        case .resizing:
            // リサイズ開始時は、保存された値から初期状態を読み込むので変更なし
            let item = keyboardInternalSettingManager.oneHandedModeSetting.item(orientation: keyboardOrientation)
            let height = keyboardInternalSettingManager.oneHandedModeSetting.heightItem(orientation: keyboardOrientation).height
            interfaceSize = CGSize(width: min(item.width, containerWidth), height: (height ?? baseHeight) * heightScaleFromKeyboardHeightSetting)
            interfacePosition = CGPoint(x: item.position.x, y: 0)
            interfaceBottomOffset = keyboardInternalSettingManager.oneHandedModeSetting.bottomOffset(
                orientation: keyboardOrientation
            )
        }

        // 以下の処理は全ケースで共通
        self.maximumHeight = interfaceSize.height + interfaceBottomOffset
        self.resizingState = state
        keyboardInternalSettingManager.update(\.oneHandedModeSetting) {value in
            value.update(orientation: keyboardOrientation) {value in
                value.isLastOnehandedMode = state != .fullwidth
            }
        }
    }

    @MainActor public func initialize() {
        self.tabManager.initialize(variableStates: self)
        // HaniWord: キーボードを出し直したら、欄の種類の決まり (始めのタブ) をかけ直す (同じ欄でも、出し直しでタブが戻るため)
        self.textContentType = nil
        self.fieldPolicyTabApplied = false
        HaniWordFieldPolicy.currentFieldLearns = true
    }

    @MainActor public func closeKeyboard() {
        self.tabManager.closeKeyboard()
        self.upsideComponent = nil
        // 変更する
        self.textChangedCount += 1
        // このタイミングでクリップボードを確認する
        self.clipboardHistoryManager.checkUpdate()
        // 保存処理を行う
        self.clipboardHistoryManager.save()
    }

    @MainActor public func setKeyboardType(_ type: UIKeyboardType?) {
        debug("setKeyboardType:", type.debugDescription)
        guard let type else {
            return
        }
        self.keyboardType = type
        switch type {
        case .default, .asciiCapable:
            return
        case .numbersAndPunctuation:
            return
        case .URL:
            self.setTab(.user_dependent(.english), temporary: true)
        case .numberPad:
            self.setTab(.existential(.custard(.numberPad)), temporary: true)
        case .phonePad:
            self.setTab(.existential(.custard(.phonePad)), temporary: true)
        case .namePhonePad:
            return
        case .emailAddress:
            self.setTab(.user_dependent(.english), temporary: true)
        case .decimalPad:
            self.setTab(.existential(.custard(.decimalPad)), temporary: true)
        case .twitter:
            return
        case .webSearch:
            return
        case .asciiCapableNumberPad:
            return
        @unknown default:
            return
        }
    }

    @MainActor public func setTextContentType(_ type: UITextContentType?) {
        guard self.textContentType != type else {
            return
        }
        self.textContentType = type
        // HaniWord: ユーザー名・パスワード・メールアドレスの欄は英字のタブ、ワンタイムコード・カードの番号の欄は数字のキーボードで始め、どれも学習しない
        // (HaniWordFieldPolicy)。始めのタブは一時の切り替え (keyboardType の .URL・.numberPad と同じ。利用者が自分でタブを替えたらそれに従う)。
        // 決まりのある欄を離れたら、その切り替えを戻す (利用者が替えていなければ)
        let rule = HaniWordFieldPolicy.rule(Self.fieldKind(type))
        HaniWordFieldPolicy.currentFieldLearns = rule?.learns ?? true
        if let rule {
            let tab: KeyboardTab = switch rule.tab {
            case .latin: .user_dependent(.english)
            case .numberPad: .existential(.custard(.numberPad))
            }
            // keyboardType で数字・英字のキーボードにしてある欄はそのまま
            let plainKeyboards: [UIKeyboardType] = [.default, .asciiCapable, .namePhonePad, .twitter, .webSearch]
            if plainKeyboards.contains(self.keyboardType) {
                self.setTab(tab, temporary: true)
                self.fieldPolicyTabApplied = true
            }
        } else if self.fieldPolicyTabApplied {
            // 利用者が自分でタブを替えていれば一時の切り替えはもう無い (moveTab が消す) ので、何もしない
            self.tabManager.clearTemporalTab(variableStates: self)
            self.fieldPolicyTabApplied = false
        }
    }

    /// HaniWord: 欄の種類の決まりで一時にタブを切り替えたか (欄を離れたときに戻す)
    @MainActor private var fieldPolicyTabApplied = false

    /// HaniWord: textContentType を、決まりで見る欄の種類に
    static func fieldKind(_ type: UITextContentType?) -> HaniWordFieldKind? {
        guard let type else {
            return nil
        }
        switch type {
        case .username: return .username
        case .password: return .password
        case .newPassword: return .newPassword
        case .emailAddress: return .emailAddress
        case .oneTimeCode: return .oneTimeCode
        case .creditCardNumber: return .creditCardNumber
        default: break
        }
        if #available(iOS 17.0, *) {
            switch type {
            case .creditCardSecurityCode: return .creditCardSecurityCode
            case .creditCardExpiration, .creditCardExpirationMonth, .creditCardExpirationYear: return .creditCardExpiration
            default: break
            }
        }
        return nil
    }

    @MainActor public func setEnterKeyState(_ state: RoughEnterKeyState) {
        let newValue: EnterKeyState = switch state {
        case .return: .return(returnKeyType)
        case .complete: .complete
        }
        // HaniWord: 替わったときだけ書く (同じ値でも書くと画面の全部が描き直される)
        if self.enterKeyState != newValue {
            self.enterKeyState = newValue
        }
    }

    @MainActor private func setTab(_ tab: KeyboardTab, temporary: Bool = false) {
        if temporary {
            self.tabManager.setTemporalTab(tab, variableStates: self)
        } else {
            self.tabManager.moveTab(to: tab, variableStates: self)
        }
    }

    @MainActor public func setTab(_ tab: TabData, temporary: Bool = false) {
        let tab = tab.tab(config: self.tabManager.config)
        self.setTab(tab, temporary: temporary)
    }

    @MainActor public func setUIReturnKeyType(type: UIReturnKeyType) {
        self.returnKeyType = type
        if case let .return(prev) = self.enterKeyState, prev != type {
            self.setEnterKeyState(.return)
        }
    }

    @MainActor public func updateResizingState() {
        let isLastOnehandedMode = keyboardInternalSettingManager.oneHandedModeSetting.item(orientation: keyboardOrientation).isLastOnehandedMode
        if isLastOnehandedMode {
            self.setResizingMode(.onehanded)
        } else {
            self.setResizingMode(.fullwidth)
        }
    }

    @MainActor public func setInputStyle(_ style: InputStyle) {
        self.inputStyle = style
    }

    @MainActor public func setContainerWidth(_ width: CGFloat, orientation: KeyboardOrientation) {
        guard width > 0 else {
            return
        }
        containerWidth = width
        let updatedContext = KeyboardLayoutContext(
            containerWidth: width,
            orientation: orientation,
            idiom: layoutIdiom
        )
        let height = Design.keyboardHeight(context: updatedContext)
        if self.keyboardOrientation != orientation {
            self.keyboardOrientation = orientation
            self.updateResizingState()
        }
        // 片手モードの処理
        keyboardInternalSettingManager.update(\.oneHandedModeSetting) {value in
            value.setIfFirst(orientation: orientation, size: .init(width: width, height: height), position: .zero)
        }
        let idealHeight = keyboardInternalSettingManager.oneHandedModeSetting.heightItem(orientation: orientation).height
        // HaniWord: iPad の縦は純正の寸法で高さを決めるので、前の版で保存された高さを使わない
        // （保存された 340.5pt のままだと、寸法を変えた版でキーが縦に伸びた、12-03 実機）
        let ignoreStoredHeight = (layoutIdiom == .pad && width < 400) || Design.usesNativePadMetrics(context: updatedContext)
        let effectiveHeight = (ignoreStoredHeight ? height : (idealHeight ?? height)) * heightScaleFromKeyboardHeightSetting
        switch self.resizingState {
        case .fullwidth:
            self.interfaceSize = CGSize(width: width, height: effectiveHeight)
            self.interfaceBottomOffset = 0
        case .onehanded, .resizing:
            let item = keyboardInternalSettingManager.oneHandedModeSetting.item(orientation: orientation)
            // 安全のため、指示されたwidth, heightを超える値を許可しない。
            self.interfaceSize = CGSize(width: min(width, item.width), height: effectiveHeight)
            self.interfacePosition = ignoreStoredHeight ? .zero : CGPoint(x: item.position.x, y: 0)
            self.interfaceBottomOffset = ignoreStoredHeight
                ? 0
                : keyboardInternalSettingManager.oneHandedModeSetting.bottomOffset(orientation: orientation)
        }
    }

    @available(*, deprecated, renamed: "setContainerWidth(_:orientation:)")
    @MainActor public func setInterfaceSize(orientation: KeyboardOrientation, screenWidth: CGFloat) {
        setContainerWidth(screenWidth, orientation: orientation)
    }

    @MainActor
    func resetOneHandedModeSetting() {
        // 設定管理オブジェクトを通じて、oneHandedModeSettingを更新する
        keyboardInternalSettingManager.update(\.oneHandedModeSetting) { setting in
            // ステップ1: まず、カスタム設定をまっさらな状態にリセットする
            setting.reset(orientation: self.keyboardOrientation)

            // ステップ2: 次に、リセットされた項目に「本来のデフォルト値」を再設定する
            let defaultHeight = Design.keyboardHeight(context: layoutContext) + Design.keyboardScreenBottomPadding
            let defaultSize = CGSize(width: containerWidth, height: defaultHeight)
            setting.setIfFirst(orientation: self.keyboardOrientation, size: defaultSize, position: .zero, forced: true) // forced: trueで確実に上書きする
        }

        // `updateResizingState()`を呼んで、UIに即時反映させる
        // これにより、リセット後の正しいデフォルトサイズが画面に表示される
        DispatchQueue.main.async {
            self.updateResizingState()
        }
    }

}
