//
//  ExpandedResultView.swift
//  Keyboard
//
//  Created by ensan on 2020/09/05.
//  Copyright © 2020 ensan. All rights reserved.
//

import Foundation
import SwiftUI
import SwiftUIUtils

@MainActor
struct ExpandedResultView<Extension: ApplicationSpecificKeyboardViewExtension>: View {
    @EnvironmentObject private var variableStates: VariableStates
    @Binding private var isResultViewExpanded: Bool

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

    @Environment(Extension.Theme.self) private var theme
    @Environment(\.userActionManager) private var action

    init(isResultViewExpanded: Binding<Bool>) {
        self._isResultViewExpanded = isResultViewExpanded
    }

    /// iPad の純正の見た目のテーマか
    private var usesNativePadStyle: Bool {
        theme == Extension.ThemeExtension.nativePad && theme != Extension.ThemeExtension.native
    }

    /// 候補の字の大きさ。純正の iPad は候補欄と同じ約 21pt、行の高さ約 55pt
    private var candidateFontSize: CGFloat {
        let preference = Extension.SettingProvider.resultViewFontSize
        if usesNativePadStyle {
            return preference == -1 ? 21 : CGFloat(preference)
        }
        return Design.fonts.resultViewFontSize(userPrefrerence: preference)
    }

    var body: some View {
        GeometryReader { geometry in
            let bounds = CGRect(origin: .zero, size: geometry.size)
            let frame = AvailableLayoutRegion.largest(
                in: bounds,
                avoiding: AvailableLayoutRegion.obstacles(in: geometry)
            )
            let rowWidth = frame == bounds ? variableStates.interfaceSize.width : max(0, frame.width - 30)
            content(availableWidth: rowWidth)
                .frame(width: frame.width, height: frame.height)
                .clipped()
                .allowsHitTesting(!frame.isEmpty)
                .accessibilityHidden(frame.isEmpty)
                .position(x: frame.midX, y: frame.midY)
        }
        .frame(height: variableStates.interfaceSize.height)
    }

    private func content(availableWidth: CGFloat) -> some View {
        VStack {
            HStack(alignment: .center) {
                // 候補をしまうボタン (HaniWord: 候補欄の広げるボタンと同じ左端)
                Button {
                    self.collapse()
                } label: {
                    ZStack {
                        Color(white: 1, opacity: 0.001)
                            .frame(width: buttonWidth)
                        Image(systemName: "chevron.up")
                            .font(Design.fonts.iconImageFont(keyViewFontSizePreference: Extension.SettingProvider.keyViewFontSize, theme: theme))
                            .frame(height: 18)
                    }
                }
                .buttonStyle(ResultButtonStyle<Extension>(height: buttonHeight))
                .accessibilityLabel("変換候補を閉じる")
                .padding(.leading, 10)
                Spacer()
                    .frame(height: 18)
            }
            .padding(.top, 10)
            ScrollView {
                LazyVStack(alignment: .leading) {
                    ForEach(Self.registerResults(results: variableStates.resultModel.results, interfaceWidth: availableWidth, fontSize: candidateFontSize, extraWidth: usesNativePadStyle ? 40 : 20, numbered: Set(variableStates.resultModel.numberLabels.keys)), id: \.id) {results in
                        Divider()
                        HStack(spacing: usesNativePadStyle ? 20 : nil) {
                            ForEach(results.results, id: \.id) {datum in
                                Button {
                                    self.pressed(data: datum)
                                } label: {
                                    switch datum.candidate.label {
                                    case .text(let value):
                                        HStack(alignment: .lastTextBaseline, spacing: 2) {
                                            // HaniWord: 番号のキーで選べる候補は、字の前に小さな番号 (候補欄と同じ)
                                            if let label = variableStates.resultModel.numberLabels[datum.id] {
                                                ResultNumberLabelView(label: label, large: usesNativePadStyle)
                                            }
                                            if usesNativePadStyle {
                                                Text(Design.fonts.forceJapaneseFont(text: value))
                                                    .font(.system(size: candidateFontSize).weight(theme.textFont.weight))
                                            } else {
                                                Text(Design.fonts.forceJapaneseFont(text: value))
                                            }
                                        }
                                    case .systemImage(let name, let accessibilityLabel):
                                        Image(systemName: name)
                                            .accessibilityLabel(accessibilityLabel ?? name)
                                    }
                                }
                                .buttonStyle(ResultButtonStyle<Extension>(height: usesNativePadStyle ? 30 : 18))
                                .contextMenu {
                                    ResultContextMenuView(candidate: datum.candidate, displayResetLearningButton: Extension.SettingProvider.canResetLearningForCandidate)
                                }
                            }
                        }
                        .frame(minHeight: usesNativePadStyle ? 50 : nil)
                    }
                }
                .padding(.vertical, 3)
                .padding(.leading, 15)
            }
        }
        .frame(maxHeight: .infinity, alignment: .bottom)
    }

    private func pressed(data: ResultData) {
        self.action.prepareReportSuggestion(candidate: data.candidate, index: data.id, variableStates: variableStates)
        self.action.notifyComplete(data.candidate, variableStates: variableStates)
        self.collapse()
    }

    private func collapse() {
        isResultViewExpanded = false
    }

    /// numbered は前に番号を出す候補の位置 (番号の幅を足す)
    private static func registerResults(results: [ResultData], interfaceWidth: CGFloat, fontSize: CGFloat, extraWidth: CGFloat, numbered: Set<Int> = []) -> [SplitedResultData] {
        var curSum: CGFloat = .zero
        var splited: [SplitedResultData] = []
        var curResult: [ResultData] = []
        let font = UIFont.systemFont(ofSize: fontSize + 1)
        results.forEach {[unowned font] datum in
            let width: CGFloat
            switch datum.candidate.label {
            case .text(let value):
                width = value.size(withAttributes: [.font: font]).width + extraWidth + (numbered.contains(datum.id) ? 12 : 0)
            case .systemImage:
                width = 44
            }
            if curResult.isEmpty || (curSum + width) <= interfaceWidth {
                curResult.append(datum)
                curSum += width
            } else {
                splited.append(SplitedResultData(id: splited.count, results: curResult))
                curSum = width
                curResult = [datum]
            }
        }
        splited.append(SplitedResultData(id: splited.count, results: curResult))
        return splited
    }

}

private struct SplitedResultData: Identifiable {
    let id: Int
    let results: [ResultData]
}
