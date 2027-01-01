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
                    // 動きは付けない (次の 1 字を打つと消えるので、候補が出るのと重なる)
                    if newValue.first?.textChangedCount == newValue.second {
                        self.undoButtonAction = newValue.first
                    } else {
                        self.undoButtonAction = nil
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
                    ResultCandidateList<Extension>(
                        variableStates: variableStates,
                        model: variableStates.resultModel,
                        selectionState: variableStates.resultSelection,
                        buttonHeight: buttonHeight,
                        hitHeight: hitHeight
                    )
                    .zIndex(0)
                }
            }
        }
        // 候補欄には動きを付けない: 打つたびに候補が差し替わるので、動きの途中の候補の絵を残さないため
        .transaction { $0.animation = nil }
    }

    private func expand() {
        self.isResultViewExpanded = true
    }
}

/// HaniWord: 横に並ぶ候補。選ばれた候補の位置が替わったときは、ここだけを描き直す (ほかの画面・全部のキーは描き直さない)。
/// テーマの比べと設定の読み出しは候補ごとに行わず、ここで 1 回だけ行って候補に渡す
@MainActor
private struct ResultCandidateList<Extension: ApplicationSpecificKeyboardViewExtension>: View {
    @Environment(Extension.Theme.self) private var theme
    let variableStates: VariableStates
    /// 候補の中身。選択の位置は古いことがあるので、selectionState の方を見る
    let model: ResultModel
    @ObservedObject var selectionState: ResultSelectionState
    let buttonHeight: CGFloat
    let hitHeight: CGFloat

    var body: some View {
        // iPad の純正の見た目のテーマか
        let usesNativePadStyle = theme == Extension.ThemeExtension.nativePad && theme != Extension.ThemeExtension.native
        let fontSizePreference = Extension.SettingProvider.resultViewFontSize
        let selection = selectionState.selection
        ScrollView(.horizontal, showsIndicators: false) {
            ScrollViewReader {scrollViewProxy in
                // 純正の iPad は候補の字の間が約 40pt（候補の左右の 10pt ずつに 20pt を足す）
                LazyHStack(spacing: usesNativePadStyle ? 20 : 0) {
                    ForEach(model.resultData, id: \.id) {(data: ResultData) in
                        ResultCandidateRow<Extension>(
                            data: data,
                            variableStates: variableStates,
                            appearance: .init(
                                id: data.id,
                                contentRevision: model.contentRevision,
                                selected: .init(selection: selection, index: data.id),
                                buttonHeight: buttonHeight,
                                hitHeight: hitHeight,
                                fontSizePreference: fontSizePreference,
                                usesNativePadStyle: usesNativePadStyle
                            )
                        )
                        .equatable()
                        .id(data.id)
                    }
                }
                .onChange(of: model.updateResult) { (_, _) in
                    variableStates.candidateScroll.reset()
                    scrollViewProxy.scrollTo(0, anchor: .trailing)
                }
                .onChange(of: selection) { (_, newValue) in
                    if let newValue {
                        // 純正の iPad は、スペースで選んだ候補が候補欄の左端に来るよう送る
                        scrollViewProxy.scrollTo(newValue, anchor: usesNativePadStyle ? .leading : .center)
                    }
                }
            }
        }
        .modifier(CandidateScrollReporter(scroll: variableStates.candidateScroll, list: .row))
        // HaniWord: 候補を押した位置 (削除キーのつもりで真上の候補を押したときの取り消しの見分け)
        .simultaneousGesture(SpatialTapGesture(coordinateSpace: .global).onEnded { value in
            HaniWordCandidateTap.note(location: value.location)
        })
    }
}

/// HaniWord: 候補の列 (横) と広げた一覧 (縦) に指が触れているか・送った位置を HaniWordCandidateScroll に書く
/// (iOS 17 では分からないので書かない)
struct CandidateScrollReporter: ViewModifier {
    let scroll: HaniWordCandidateScroll
    let list: HaniWordCandidateScroll.List

    func body(content: Content) -> some View {
        if #available(iOS 18.0, macOS 15.0, *) {
            content
                .onScrollPhaseChange { _, phase, context in
                    // 触れた時・離した時は、位置もその場で読む (下の位置の知らせが抜けていると、先頭の位置を取り違える)
                    scroll.setOffset(self.offset(of: context.geometry), in: list)
                    scroll.setMoving(phase == .tracking || phase == .interacting || phase == .decelerating, in: list)
                }
                .onScrollGeometryChange(for: Double.self) { geometry in
                    self.offset(of: geometry)
                } action: { _, offset in
                    scroll.setOffset(offset, in: list)
                }
                .onDisappear {
                    scroll.disappear(list)
                }
        } else {
            content
        }
    }

    /// 送った位置 (中身の左端・上端が欄の端にあるとき 0)
    @available(iOS 18.0, macOS 15.0, *)
    nonisolated private func offset(of geometry: ScrollGeometry) -> Double {
        switch list {
        case .row: Double(geometry.contentOffset.x + geometry.contentInsets.leading)
        case .expanded: Double(geometry.contentOffset.y + geometry.contentInsets.top)
        }
    }
}

/// HaniWord: 候補欄の候補 1 つ。見た目を決める値 (appearance) が替わったときだけ描き直す
@MainActor
private struct ResultCandidateRow<Extension: ApplicationSpecificKeyboardViewExtension>: View, Equatable {
    struct Appearance: Equatable, Sendable {
        var id: Int
        /// 候補の中身の番号。同じ番号なら、同じ id の候補は同じ物
        var contentRevision: Int
        var selected: ResultSelectionAppearance
        var buttonHeight: CGFloat
        var hitHeight: CGFloat
        var fontSizePreference: Double
        var usesNativePadStyle: Bool
    }

    @Environment(Extension.Theme.self) private var theme
    @Environment(\.userActionManager) private var action
    let data: ResultData
    /// 押したときに渡すだけなので、替わったことの知らせは受け取らない
    let variableStates: VariableStates
    let appearance: Appearance

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.appearance == rhs.appearance
    }

    private var buttonStyle: ResultButtonStyle<Extension> {
        .init(
            height: appearance.buttonHeight,
            hitHeight: appearance.hitHeight,
            selected: appearance.selected,
            userSizePreference: appearance.fontSizePreference,
            usesNativePadStyle: appearance.usesNativePadStyle
        )
    }

    private func attributedText(_ value: String) -> AttributedString {
        Design.fonts.forceJapaneseFont(text: value, theme: theme, userSizePrefrerence: appearance.fontSizePreference)
    }

    var body: some View {
        #if HANIWORD_DRAW_COUNT
        let _ = (HaniWordDrawCount.candidates += 1)
        #endif
        switch data.candidate.label {
        case .text(let value):
            if data.candidate.inputable {
                Button(action: self.pressed) {
                    self.textLabel(value)
                }
                .buttonStyle(self.buttonStyle)
                .accessibilityIdentifier("keyboard-candidate-\(data.id)")
                .contextMenu {
                    ResultContextMenuView(candidate: data.candidate, displayResetLearningButton: Extension.SettingProvider.canResetLearningForCandidate, index: data.id)
                }
            } else {
                Text(self.attributedText(value))
                    .underline(true, color: .accentColor)
            }
        case .systemImage(let name, let accessibilityLabel):
            Button(action: self.pressed) {
                Image(systemName: name)
                    .accessibilityLabel(accessibilityLabel ?? name)
                    .font(Design.fonts.resultViewFont(theme: theme, userSizePrefrerence: appearance.fontSizePreference))
            }
            .buttonStyle(self.buttonStyle)
            .accessibilityIdentifier("keyboard-candidate-\(data.id)")
        }
    }

    private func textLabel(_ value: String) -> some View {
        // HaniWord: 「直」「読」の印の候補は、候補の字の全体に細い下線 (空白では選ばれず、タップで選ぶ候補だと分かるように)
        let marked = data.candidate.typoMark || data.candidate.misreadingNote != nil
        return HStack(alignment: .lastTextBaseline, spacing: 2) {
            if appearance.usesNativePadStyle {
                // 純正の iPad の候補の字の大きさ（漢字の高さ約 18.5pt から）。設定で大きさを決めていればそれを使う
                Text(Design.fonts.forceJapaneseFont(text: value))
                    .font(.system(size: appearance.fontSizePreference == -1 ? 21 : CGFloat(appearance.fontSizePreference)).weight(theme.textFont.weight))
                    .underline(marked, pattern: .solid, color: Color.secondary.opacity(0.6))
            } else {
                Text(self.attributedText(value))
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
    }

    private func pressed() {
        KeyboardFeedback<Extension>.click()
        self.action.prepareReportSuggestion(candidate: data.candidate, index: data.id, variableStates: variableStates)
        HaniWordCandidateTap.pressing {
            self.action.notifyComplete(data.candidate, variableStates: variableStates)
        }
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

/// 候補の選ばれ方 (何も選んでいない・この候補・ほかの候補)
enum ResultSelectionAppearance: Equatable, Sendable {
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

struct ResultButtonStyle<Extension: ApplicationSpecificKeyboardViewExtension>: ButtonStyle {
    private let height: CGFloat
    private let hitHeight: CGFloat?
    private let userSizePreference: Double
    private let selected: ResultSelectionAppearance
    /// 呼ぶ側で調べてあるときの値 (候補が多い所で、テーマの比べを候補ごとに繰り返さないため)
    private let knownNativePadStyle: Bool?

    @Environment(Extension.Theme.self) private var theme

    @MainActor init(height: CGFloat, hitHeight: CGFloat? = nil, selected: ResultSelectionAppearance = .nothing, userSizePreference: Double? = nil, usesNativePadStyle: Bool? = nil) {
        self.userSizePreference = userSizePreference ?? Extension.SettingProvider.resultViewFontSize
        self.knownNativePadStyle = usesNativePadStyle
        self.height = height
        self.hitHeight = hitHeight
        self.selected = selected
    }

    /// iPad の純正の見た目のテーマか
    private var usesNativePadStyle: Bool {
        knownNativePadStyle ?? (theme == Extension.ThemeExtension.nativePad && theme != Extension.ThemeExtension.native)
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
