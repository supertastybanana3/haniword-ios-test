import Foundation
import SwiftUI

struct QwertyVariationsView<Extension: ApplicationSpecificKeyboardViewExtension>: View {
    private let model: QwertyVariationsModel
    private let selection: Int?
    @Environment(Extension.Theme.self) private var theme
    @Environment(\.colorScheme) private var colorScheme

    @Namespace private var namespace
    private let tabDesign: TabDependentDesign

    init(model: QwertyVariationsModel, selection: Int?, tabDesign: TabDependentDesign) {
        self.tabDesign = tabDesign
        self.model = model
        self.selection = selection
    }

    private var suggestColor: Color {
        theme != Extension.ThemeExtension.default ? .white : Design.colors.suggestKeyColor
    }

    private var unselectedKeyColor: Color {
        let nativeTheme = Extension.ThemeExtension.native
        // ポインテッド時の色を定義
        return switch (colorScheme, theme) {
        case (.dark, nativeTheme):
            .white
        default:
            theme.suggestLabelTextColor?.color ?? .black
        }
    }

    /// iPad の純正の見た目のテーマか。純正のアクセントの一覧は、選んだ字を灰の地で示し、字は黒のまま。
    private var isNativePadTheme: Bool {
        theme == Extension.ThemeExtension.nativePad && theme != Extension.ThemeExtension.native
    }

    private var selectedBackgroundColor: Color {
        isNativePadTheme ? Design.colors.nativePadPressedKeyColor : .blue
    }

    private var selectedTextColor: Color {
        isNativePadTheme ? unselectedKeyColor : .white
    }

    var body: some View {
        HStack(spacing: tabDesign.horizontalSpacing) {
            ForEach(model.variations.indices, id: \.self) {(index: Int) in
                ZStack {
                    if index == selection {
                        Rectangle()
                            .foregroundStyle(selectedBackgroundColor)
                            .cornerRadius(10.0)
                            .matchedGeometryEffect(id: "focus", in: namespace)
                    }
                    getLabel(model.variations[index].label, textColor: index == selection ? selectedTextColor : unselectedKeyColor)
                }
                .frame(width: tabDesign.keyViewWidth, height: tabDesign.keyViewHeight * 0.9, alignment: .center)
            }
        }
        .animation(.easeOut(duration: 0.075), value: selection)
    }

    @MainActor private func getLabel(_ labelType: KeyLabelType, textColor: Color) -> KeyLabel<Extension> {
        KeyLabel(labelType, width: tabDesign.keyViewWidth, textColor: textColor)
    }
}
