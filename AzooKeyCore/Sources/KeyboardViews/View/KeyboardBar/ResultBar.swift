//
//  ResultBar.swift
//  azooKey
//
//  Created by ensan on 2023/03/19.
//  Copyright © 2023 ensan. All rights reserved.
//

import SwiftUI
import SwiftUIUtils
import SwiftUtils

private struct EquatablePair<First: Equatable, Second: Equatable>: Equatable {
    var first: First
    var second: Second
}

private extension Equatable {
    func and<T: Equatable>(_ value: T) -> EquatablePair<Self, T> {
        .init(first: self, second: value)
    }
}

@MainActor
struct ResultBar<Extension: ApplicationSpecificKeyboardViewExtension>: View {
    @Environment(Extension.Theme.self) private var theme
    @Environment(\.userActionManager) private var action
    @EnvironmentObject private var variableStates: VariableStates
    @Binding private var isResultViewExpanded: Bool
    @State private var undoButtonAction: VariableStates.UndoAction?
    /// HaniWord: 何も打っていないとき、クリップボードの文字を「貼り付け」で出すか (HaniWordPasteSuggestion)
    @State private var pasteAvailable = false
    private var displayTabBarButton: Bool {
        Extension.SettingProvider.displayTabBarButton
    }

    private var buttonWidth: CGFloat {
        Design.keyboardBarHeight(
            interfaceHeight: variableStates.interfaceSize.height,
            context: variableStates.layoutContext
        ) * 0.5
    }
    private var buttonHeight: CGFloat {
        Design.keyboardBarHeight(
            interfaceHeight: variableStates.interfaceSize.height,
            context: variableStates.layoutContext
        ) * 0.6
    }

    private var hitHeight: CGFloat {
        Design.keyboardBarHeight(
            interfaceHeight: variableStates.interfaceSize.height,
            context: variableStates.layoutContext
        ) + 12
    }

    init(isResultViewExpanded: Binding<Bool>) {
        self._isResultViewExpanded = isResultViewExpanded
    }

    /// iPad の純正の見た目のテーマか
    private var usesNativePadStyle: Bool {
        theme == Extension.ThemeExtension.nativePad && theme != Extension.ThemeExtension.native
    }

    /// 純正の iPad の候補の字の大きさ（漢字の高さ約 18.5pt から）。設定で大きさを決めていればそれを使う
    private var nativePadCandidateFontSize: CGFloat {
        let preference = Extension.SettingProvider.resultViewFontSize
        return preference == -1 ? 21 : CGFloat(preference)
    }

    /// HaniWord: 今出してよい「取り消す」(登録したあと文書が変わっていないもの)
    private var currentUndoAction: VariableStates.UndoAction? {
        guard let undo = variableStates.undoAction, undo.textChangedCount == variableStates.textChangedCount else {
            return nil
        }
        return undo
    }

    private var tabBarButton: some View {
        TabBarButton<Extension>()
            .zIndex(10)
    }

    var body: some View {
        Group {
            if variableStates.resultModel.displayState == .nothing {
                HStack {
                    if displayTabBarButton {
                        tabBarButton
                        if undoButtonAction != nil || pasteAvailable {
                            Spacer()
                        }
                    }
                }
                .overlay {
                    // HaniWord: 空いた欄に並べる順は「取り消す」(確定の直後) が先、「貼り付け」(クリップボードの文字) が後
                    HStack(spacing: 12) {
                        if let undoButtonAction {
                            Button("取り消す", systemImage: "arrow.uturn.backward") {
                                KeyboardFeedback<Extension>.click()
                                self.action.registerAction(undoButtonAction.action, variableStates: variableStates)
                            }
                            .buttonStyle(ResultButtonStyle<Extension>(height: buttonHeight))
                        }
                        if pasteAvailable {
                            Button(HaniWordPasteSuggestion.label(), systemImage: "doc.on.clipboard") {
                                KeyboardFeedback<Extension>.click()
                                HaniWordPasteSuggestion.markUsed()
                                self.pasteAvailable = false
                                self.action.registerAction(.paste, variableStates: variableStates)
                            }
                            .buttonStyle(ResultButtonStyle<Extension>(height: buttonHeight))
                        }
                    }
                }
                .onAppear {
                    self.pasteAvailable = HaniWordPasteSuggestion.isAvailable(hasFullAccess: SemiStaticStates.shared.hasFullAccess)
                    if variableStates.undoAction?.textChangedCount == variableStates.textChangedCount {
                        self.undoButtonAction = variableStates.undoAction
                    } else {
                        self.undoButtonAction = nil
                    }
                }
                .onChange(of: variableStates.textChangedCount) { (_, _) in
                    self.pasteAvailable = HaniWordPasteSuggestion.isAvailable(hasFullAccess: SemiStaticStates.shared.hasFullAccess)
                }
                .onChange(of: variableStates.undoAction.and(variableStates.textChangedCount)) { (_, newValue) in
                    withAnimation(.easeInOut(duration: 0.2)) {
                        if newValue.first?.textChangedCount == newValue.second {
                            self.undoButtonAction = newValue.first
                        } else {
                            self.undoButtonAction = nil
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(.sRGB, white: 1, opacity: 0.001))
                .onLongPressGesture {
                    self.action.registerAction(.setTabBar(.toggle), variableStates: variableStates)
                }
            } else {
                HStack {
                    if variableStates.resultModel.displayState == .predictions && displayTabBarButton {
                        tabBarButton
                        Spacer()
                    }
                    if variableStates.resultModel.displayState == .results {
                        // 候補を展開するボタン (HaniWord: 候補欄の左端。広げた一覧の閉じるボタンも左端)
                        Button {
                            self.expand()
                        } label: {
                            ZStack {
                                Color(white: 1, opacity: 0.001)
                                    .frame(width: buttonWidth)
                                Image(systemName: "chevron.down")
                                    .font(Design.fonts.iconImageFont(keyViewFontSizePreference: Extension.SettingProvider.keyViewFontSize, theme: theme))
                                    .frame(height: 18)
                            }
                        }
                        .buttonStyle(ResultButtonStyle<Extension>(height: buttonHeight))
                        .accessibilityLabel("変換候補を広げる")
                        .padding(.leading, 10)
                    }
                    // HaniWord: 確定の直後で、次の語の予測が出ているときも「取り消す」を出す
                    if variableStates.resultModel.displayState == .predictions, let undo = currentUndoAction {
                        Button("取り消す", systemImage: "arrow.uturn.backward") {
                            KeyboardFeedback<Extension>.click()
                            self.action.registerAction(undo.action, variableStates: variableStates)
                        }
                        .buttonStyle(ResultButtonStyle<Extension>(height: buttonHeight))
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        ScrollViewReader {scrollViewProxy in
                            // 純正の iPad は候補の字の間が約 40pt（候補の左右の 10pt ずつに 20pt を足す）
                            LazyHStack(spacing: usesNativePadStyle ? 20 : 0) {
                                ForEach(variableStates.resultModel.resultData, id: \.id) {(data: ResultData) in
                                    switch data.candidate.label {
                                    case .text(let value):
                                        if data.candidate.inputable {
                                            Button(action: {
                                                KeyboardFeedback<Extension>.click()
                                                self.pressed(data)
                                            }, label: {
                                                // HaniWord: 「直」「読」の印の候補は、候補の字の全体に細い下線 (空白では選ばれず、タップで選ぶ候補だと分かるように)
                                                let marked = data.candidate.typoMark || data.candidate.misreadingNote != nil
                                                HStack(alignment: .lastTextBaseline, spacing: 2) {
                                                    // HaniWord: 番号のキーで選べる候補は、字の前に小さな番号
                                                    if variableStates.resultModel.displayState == .results, let label = variableStates.resultModel.numberLabels[data.id] {
                                                        ResultNumberLabelView(label: label, large: usesNativePadStyle)
                                                    }
                                                    if usesNativePadStyle {
                                                        Text(Design.fonts.forceJapaneseFont(text: value))
                                                            .font(.system(size: nativePadCandidateFontSize).weight(theme.textFont.weight))
                                                            .underline(marked, pattern: .solid, color: Color.secondary.opacity(0.6))
                                                    } else {
                                                        Text(
                                                            Design.fonts.forceJapaneseFont(
                                                                text: value,
                                                                theme: theme,
                                                                userSizePrefrerence: Extension.SettingProvider.resultViewFontSize
                                                            )
                                                        )
                                                        .underline(marked, pattern: .solid, color: Color.secondary.opacity(0.6))
                                                    }
                                                    // HaniWord: 隣のキーの打ち間違いを直した候補の印
                                                    if data.candidate.typoMark {
                                                        Text("直")
                                                            .font(.system(size: 10))
                                                            .foregroundStyle(.secondary)
                                                            .accessibilityLabel("打ち間違いを直した候補")
                                                    }
                                                    // HaniWord: 読み間違いの本来の形の候補の印 (注記の全文は長押しの一覧)
                                                    if let note = data.candidate.misreadingNote {
                                                        Text("読")
                                                            .font(.system(size: 10))
                                                            .foregroundStyle(.secondary)
                                                            .accessibilityLabel(note)
                                                    }
                                                }
                                            })
                                            .buttonStyle(ResultButtonStyle<Extension>(height: buttonHeight, hitHeight: hitHeight, selected: .init(selection: variableStates.resultModel.selection, index: data.id)))
                                            .accessibilityIdentifier("keyboard-candidate-\(data.id)")
                                            .contextMenu {
                                                ResultContextMenuView(candidate: data.candidate, displayResetLearningButton: Extension.SettingProvider.canResetLearningForCandidate, index: data.id)
                                            }
                                            .id(data.id)
                                        } else {
                                            Text(Design.fonts.forceJapaneseFont(text: value, theme: theme, userSizePrefrerence: Extension.SettingProvider.resultViewFontSize))
                                                .underline(true, color: .accentColor)
                                        }
                                    case .systemImage(let name, let accessibilityLabel):
                                        Button {
                                            KeyboardFeedback<Extension>.click()
                                            self.pressed(data)
                                        } label: {
                                            Image(systemName: name)
                                                .accessibilityLabel(accessibilityLabel ?? name)
                                                .font(Design.fonts.resultViewFont(theme: theme, userSizePrefrerence: Extension.SettingProvider.resultViewFontSize))
                                        }
                                        .buttonStyle(ResultButtonStyle<Extension>(height: buttonHeight, hitHeight: hitHeight, selected: .init(selection: variableStates.resultModel.selection, index: data.id)))
                                        .accessibilityIdentifier("keyboard-candidate-\(data.id)")
                                        .id(data.id)
                                    }
                                }
                            }
                            .onChange(of: variableStates.resultModel.updateResult) { (_, _) in
                                scrollViewProxy.scrollTo(0, anchor: .trailing)
                            }
                            .onChange(of: variableStates.resultModel.selection) { (_, newValue) in
                                if let newValue {
                                    withAnimation(.easeIn(duration: 0.05)) {
                                        // 純正の iPad は、スペースで選んだ候補が候補欄の左端に来るよう送る
                                        scrollViewProxy.scrollTo(newValue, anchor: usesNativePadStyle ? .leading : .center)
                                    }
                                }
                            }
                        }
                    }
                    .zIndex(0)
                }
            }
        }
        .animation(.easeIn(duration: 0.2), value: variableStates.resultModel.displayState == .nothing)
    }

    private func pressed(_ data: ResultData) {
        self.action.prepareReportSuggestion(candidate: data.candidate, index: data.id, variableStates: variableStates)
        self.action.notifyComplete(data.candidate, variableStates: variableStates)
    }

    private func expand() {
        self.isResultViewExpanded = true
    }
}

/// HaniWord: 候補の前の小さな番号 (番号のキーで選べる候補。薄い番号は働きの違う候補)
struct ResultNumberLabelView: View {
    let label: ResultNumberLabel
    let large: Bool

    var body: some View {
        Text("\(label.number)")
            .font(.system(size: large ? 12 : 10).monospacedDigit())
            .foregroundStyle(label.dimmed ? HierarchicalShapeStyle.tertiary : HierarchicalShapeStyle.secondary)
            .padding(.trailing, 1)
            .accessibilityHidden(true)
    }
}

struct ResultContextMenuView: View {
    @EnvironmentObject private var variableStates: VariableStates
    @Environment(\.userActionManager) private var action
    private let candidate: any ResultViewItemData
    private let index: Int?
    private let displayResetLearningButton: Bool

    init(candidate: any ResultViewItemData, displayResetLearningButton: Bool, index: Int? = nil) {
        self.candidate = candidate
        self.index = index
        self.displayResetLearningButton = displayResetLearningButton
    }

    var body: some View {
        // HaniWord: 読み間違いの本来の形の候補は、注記の全文 (もしかして: 正しい読み) を頭に出す (押しても何もしない)
        if let note = candidate.misreadingNote {
            Button(note, systemImage: "questionmark.circle") {}
                .disabled(true)
        }
        Button("大きな文字で表示", systemImage: "plus.magnifyingglass") {
            if let labelText = candidate.textualRepresentation {
                variableStates.magnifyingText = labelText
                variableStates.boolStates.isTextMagnifying = true
            }
        }
        if displayResetLearningButton {
            Button("この候補の学習をリセットする", systemImage: "clear") {
                action.notifyForgetCandidate(candidate, variableStates: variableStates)
            }
        }
        // HaniWord: azooKey の作者の窓口へ送る「フィードバックを送信」(意図した変換ではない・欲しい変換がない) は出さない (送り先を外したので押しても何もしない)
        #if DEBUG
        Button("デバッグ情報を表示する", systemImage: "ladybug.fill") {
            debug(self.candidate.getDebugInformation())
        }
        #endif
    }
}

struct ResultButtonStyle<Extension: ApplicationSpecificKeyboardViewExtension>: ButtonStyle {
    enum SelectionState: Sendable {
        case nothing
        case this
        case other
        init(selection: Int?, index: Int) {
            if let selection {
                if selection == index {
                    self = .this
                } else {
                    self = .other
                }
            } else {
                self = .nothing
            }
        }
    }
    private let height: CGFloat
    private let hitHeight: CGFloat?
    private let userSizePreference: Double
    private let selected: SelectionState

    @Environment(Extension.Theme.self) private var theme

    @MainActor init(height: CGFloat, hitHeight: CGFloat? = nil, selected: SelectionState = .nothing) {
        self.userSizePreference = Extension.SettingProvider.resultViewFontSize
        self.height = height
        self.hitHeight = hitHeight
        self.selected = selected
    }

    /// iPad の純正の見た目のテーマか
    private var usesNativePadStyle: Bool {
        theme == Extension.ThemeExtension.nativePad && theme != Extension.ThemeExtension.native
    }

    private func background(configuration: Configuration) -> any ShapeStyle {
        if configuration.isPressed {
            theme.pushedKeyFillColor.color.opacity(0.5)
        } else {
            switch self.selected {
            case .nothing: theme.resultBackgroundColor.color
            // 純正の iPad: スペースで選んだ候補は白に近い角丸の地
            case .this where usesNativePadStyle: Design.colors.nativePadSelectedCandidateColor
            case .this: Material.thin
            case .other: theme.resultBackgroundColor.color.opacity(0.5)
            }
        }
    }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Design.fonts.resultViewFont(theme: theme, userSizePrefrerence: self.userSizePreference))
            .frame(height: height)
            .padding(.all, 5)
            .foregroundStyle(theme.resultTextColor.color) // 文字色は常に不透明度1で描画する
            .background(AnyShapeStyle(background(configuration: configuration)))
            .cornerRadius(usesNativePadStyle ? 10.0 : 5.0)
            .compositingGroup()
            // 候補の見た目はそのままで、間の余白もタップできるようにしています。
            .padding(.horizontal, hitHeight == nil ? 0 : 5)
            .frame(minHeight: hitHeight)
            .contentShape(Rectangle())
            .animation(nil, value: configuration.isPressed)
    }
}
