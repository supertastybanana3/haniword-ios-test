//
//  Design.swift
//  Keyboard
//
//  Created by ensan on 2020/12/25.
//  Copyright © 2020 ensan. All rights reserved.
//

import Foundation
import KeyboardThemes
import SwiftUI
import SwiftUIUtils

/// タブに依存するデザイン上の数値を計算する構造体
public struct TabDependentDesign {
    let horizontalKeyCount: CGFloat
    let verticalKeyCount: CGFloat
    let orientation: KeyboardOrientation
    let layoutContext: KeyboardLayoutContext

    private var interfaceWidth: CGFloat
    private var interfaceHeight: CGFloat

    /// Keep the total key and spacing ratios at the standard QWERTY layout once
    /// the layout has more than ten horizontal keys.
    private var horizontalKeyCountForSizing: CGFloat {
        min(horizontalKeyCount, 10)
    }

    public init(
        width: Int,
        height: Int,
        interfaceSize: CGSize,
        layoutContext: KeyboardLayoutContext
    ) {
        self.horizontalKeyCount = CGFloat(width)
        self.verticalKeyCount = CGFloat(height)
        self.orientation = layoutContext.orientation
        self.layoutContext = layoutContext
        self.interfaceWidth = interfaceSize.width
        self.interfaceHeight = interfaceSize.height
    }

    public init(
        width: CGFloat,
        height: CGFloat,
        interfaceSize: CGSize,
        layoutContext: KeyboardLayoutContext
    ) {
        self.horizontalKeyCount = width
        self.verticalKeyCount = height
        self.orientation = layoutContext.orientation
        self.layoutContext = layoutContext
        self.interfaceWidth = interfaceSize.width
        self.interfaceHeight = interfaceSize.height
    }

    /// iPad（縦・横）で、純正キーボードの寸法に合わせるか
    private var usesNativePadMetrics: Bool {
        Design.usesNativePadMetrics(context: layoutContext)
    }

    /// 向きに合った純正の寸法
    private var nativePadMetrics: Design.NativePadMetrics {
        Design.NativePadMetrics.forOrientation(orientation)
    }

    /// 純正の寸法を、キーボードの高さの設定に合わせて伸び縮みさせる比
    private var nativePadVerticalScale: CGFloat {
        max(0, interfaceHeight - 12) / nativePadMetrics.baseHeight
    }

    /// screenWidthとhorizontalKeyCountに依存
    var keyViewWidth: CGFloat {
        if usesNativePadMetrics {
            // 左右の余白と、キーの間の空きを純正の値に固定し、残りを列の数で割る
            let metrics = nativePadMetrics
            let pitch = (interfaceWidth - metrics.sideMargin * 2 + metrics.horizontalGap) / max(horizontalKeyCount, 1)
            return max(0, pitch - metrics.horizontalGap)
        }
        let horizontalKeyCountForSizing = self.horizontalKeyCountForSizing
        let coefficient: CGFloat
        switch orientation {
        case .vertical:
            coefficient = 5 / (5.1 + horizontalKeyCountForSizing / 10)
        case .horizontal:
            coefficient = 10 / (10.2 + horizontalKeyCountForSizing * 0.28)
        }
        return interfaceWidth / horizontalKeyCount * coefficient
    }

    /// This property calculate suitable height for normal keyView.
    @MainActor var keyViewHeight: CGFloat {
        if usesNativePadMetrics {
            // 下の余白を残して、段を上から詰める
            let bottomMargin = nativePadMetrics.keysBottomMargin * nativePadVerticalScale
            return max(0, (keysHeight - bottomMargin - (verticalKeyCount - 1) * verticalSpacing) / verticalKeyCount)
        }
        let keyHeight = (keysHeight - (verticalKeyCount - 1) * verticalSpacing) / verticalKeyCount
        return keyHeight
    }

    var keysWidth: CGFloat {
        keyViewWidth * horizontalKeyCount + horizontalSpacing * (horizontalKeyCount - 1)
    }

    // resultViewの幅を全体から引いたもの。キーを配置して良い部分の高さ。
    @MainActor var keysHeight: CGFloat {
        interfaceHeight - (Design.keyboardBarHeight(interfaceHeight: interfaceHeight, context: layoutContext) + 12)
    }

    /// This property is equivarent to `CGSize(width: keyViewWidth, height: keyViewHeight)`. if you want to use only either of two, call `keyViewWidth` or `keyViewHeight` directly.
    @MainActor var keyViewSize: CGSize {
        CGSize(width: keyViewWidth, height: keyViewHeight)
    }

    var verticalSpacing: CGFloat {
        if usesNativePadMetrics {
            return nativePadMetrics.verticalGap * nativePadVerticalScale
        }
        let spacing = switch orientation {
        case .vertical:
            interfaceWidth / 50
        case .horizontal:
            interfaceWidth / 107
        }
        guard verticalKeyCount > 4 else {
            return spacing
        }
        return spacing * 3 / (verticalKeyCount - 1)
    }

    /// screenWidthとhorizontalKeyCountとkeyViewWidthに依存
    var horizontalSpacing: CGFloat {
        if horizontalKeyCount <= 1 {
            return 0
        }
        if usesNativePadMetrics {
            return nativePadMetrics.horizontalGap
        }
        let horizontalKeyCountForSizing = self.horizontalKeyCountForSizing
        let coefficient: CGFloat
        switch orientation {
        case .vertical:
            coefficient = (5 + horizontalKeyCountForSizing) / (7.5 + horizontalKeyCountForSizing)
        case .horizontal:
            coefficient = (8 + horizontalKeyCountForSizing) / (10 + horizontalKeyCountForSizing * 1.3)
        }
        return (interfaceWidth - keyViewWidth * horizontalKeyCount) / (horizontalKeyCount - 1) * coefficient
    }

    func keyViewWidth(widthCount: CGFloat) -> CGFloat {
        keyViewWidth * widthCount + horizontalSpacing * (widthCount - 1)
    }

    @MainActor func keyViewHeight(heightCount: CGFloat) -> CGFloat {
        keyViewHeight * heightCount + verticalSpacing * (heightCount - 1)
    }
}

/// タブに依存せず、キーボード全体で共通するデザイン上の数値を切り出した構造体。
public enum Design {
    public static let colors = Colors.default
    public static let fonts = Fonts.default
    public static let language = Language.default

    /// レイアウトのモード
    private enum LayoutMode {
        case phoneVertical
        case phoneHorizontal
        case padVertical
        case padHorizontal
    }

    /// レイアウトモードを決定する
    /// 特に、iPadでフローティングキーボードを利用する場合は`phoneVertical`になる。
    private static func layoutMode(context: KeyboardLayoutContext) -> LayoutMode {
        if context.idiom == .pad, context.containerWidth < 400 {
            return .phoneVertical
        }
        switch (context.orientation, context.idiom) {
        case (.vertical, .phone):
            return .phoneVertical
        case (.vertical, .pad):
            return .padVertical
        case (.horizontal, .phone):
            return .phoneHorizontal
        case (.horizontal, .pad):
            return .padHorizontal
        }
    }
    public static var keyboardScreenBottomPadding: CGFloat {
        2
    }

    /// iPad の縦・横（浮かせた形を除く）で、純正キーボードの寸法に合わせるか
    public static func usesNativePadMetrics(context: KeyboardLayoutContext) -> Bool {
        switch layoutMode(context: context) {
        case .padVertical, .padHorizontal:
            true
        case .phoneVertical, .phoneHorizontal:
            false
        }
    }

    /// iPad の純正キーボード（11 インチ iPad Pro、iPadOS 27、日本語ローマ字）の実測の寸法（pt）。
    /// 他社のキーボードでは、OS が上に取り消し・貼り付けの帯を、下にも帯を自分で描く（縦は上 約 55・下 約 23、横は上 約 53・下 22.5）。
    /// そのぶん、こちらの候補欄は 52pt に縮め、下の余白は OS の帯と合わせて純正の下の余白に近くなるようにする。
    public struct NativePadMetrics: Sendable {
        /// 左右の余白
        public let sideMargin: CGFloat
        /// キーの間の横の空き
        public let horizontalGap: CGFloat
        /// 段の間の縦の空き
        public let verticalGap: CGFloat
        /// キーの高さ
        public let keyHeight: CGFloat
        /// 4 段目の下端からキーの領域の下端まで（この下に keyboardScreenBottomPadding の 2 と、OS の帯が付く）
        public let keysBottomMargin: CGFloat
        /// 上の帯（候補欄）の高さ。上下の 6 ずつを除いた値
        public let barHeight: CGFloat
        /// キーの角の丸み（画面の取り込みの角の画素に円弧を当てはめた値。連続的な角の形は合わなかった）
        public let keyCornerRadius: CGFloat

        /// keyboardHeight から 12 を除いた高さ（(帯 + 12) + キー×4 + 段の間×3 + 下の余白 から 12 を除く）
        public var baseHeight: CGFloat {
            barHeight + keyHeight * 4 + verticalGap * 3 + keysBottomMargin
        }

        /// 縦。純正のパネルの高さ 340.5、上の帯 63.5、キー 56×55.5、キーの間 横 10・縦 9、左右の余白 9、下の余白 28。
        /// 下の余白は 4＋2 に OS の帯 約 23 が付いて約 29。角は半径 19.5px の円弧がいちばん合う
        public static let portrait = NativePadMetrics(
            sideMargin: 9,
            horizontalGap: 10,
            verticalGap: 9,
            keyHeight: 55.5,
            keysBottomMargin: 4,
            barHeight: 40,
            keyCornerRadius: 10
        )

        /// 横（2026-12-04 実測、画面 1210pt）。純正のパネルの高さ 427.5、上の帯 65.5、キー 81.5×73.75、
        /// キーの間 横 14.5・縦 12、左右の余白 15、下の余白 31。下の余白は 6.5＋2 に OS の帯 22.5 が付いて 31。
        /// 角は半径 23px の円弧がいちばん合う（同じやり方で縦は 20〜20.5px）
        public static let landscape = NativePadMetrics(
            sideMargin: 15,
            horizontalGap: 14.5,
            verticalGap: 12,
            keyHeight: 73.75,
            keysBottomMargin: 6.5,
            barHeight: 40,
            keyCornerRadius: 11.5
        )

        public static func forOrientation(_ orientation: KeyboardOrientation) -> NativePadMetrics {
            switch orientation {
            case .vertical:
                portrait
            case .horizontal:
                landscape
            }
        }
    }

    /// This property calculate suitable width for normal keyView.
    public static func keyboardScreenHeight(
        context: KeyboardLayoutContext,
        upsideComponent: UpsideComponent?
    ) -> CGFloat {
        keyboardHeight(context: context, upsideComponent: upsideComponent) + keyboardScreenBottomPadding
    }

    /// screenWidthに依存して決定する
    /// 12はresultViewのpadding
    public static func keyboardHeight(
        context: KeyboardLayoutContext,
        upsideComponent: UpsideComponent? = nil
    ) -> CGFloat {
        let scale: CGFloat
        if let upsideComponent {
            switch context.orientation {
            case .vertical:
                scale = min(2.2, 1.0 + upsideComponentScale(upsideComponent).vertical)
            case .horizontal:
                scale = min(2.2, 1.0 + upsideComponentScale(upsideComponent).horizontal)
            }
        } else {
            scale = 1
        }
        let width = max(0, context.containerWidth)
        switch layoutMode(context: context) {
        case .phoneVertical:
            return 51 / 74 * width * scale + 12
        case .padVertical:
            // 純正の実測のキーの寸法に合わせる（OS の上下の帯の分を除いて 305pt）。keyboardScreenBottomPadding の 2 は別に付く
            return NativePadMetrics.portrait.baseHeight * scale + 12
        case .phoneHorizontal:
            return 17 / 56 * width * scale + 12
        case .padHorizontal:
            // 横も純正の実測のキーの寸法に合わせる（OS の上下の帯の分を除いて 389.5pt）
            return NativePadMetrics.landscape.baseHeight * scale + 12
        }
    }

    private static func upsideComponentScale(_ component: UpsideComponent) -> (vertical: CGFloat, horizontal: CGFloat) {
        switch component {
        case .search:
            return (vertical: 0.5, horizontal: 0.5)
        case .supplementaryCandidates:
            return (vertical: 0.15, horizontal: 0.15)
        case .reportSuggestion:
            return (vertical: 0.2, horizontal: 0.2)
        }
    }

    public static func upsideComponentHeight(
        _ component: UpsideComponent,
        context: KeyboardLayoutContext
    ) -> CGFloat {
        Design.keyboardHeight(context: context, upsideComponent: component)
            - Design.keyboardHeight(context: context, upsideComponent: nil)
    }
    /// バー部分の高さは`interfaceHeight`に基づいて決定する
    static func keyboardBarHeight(
        interfaceHeight: CGFloat,
        context: KeyboardLayoutContext
    ) -> CGFloat {
        switch layoutMode(context: context) {
        case .phoneVertical:
            return (interfaceHeight - 12) * 37 / 204
        // return screenWidth / 8
        case .padVertical:
            return (interfaceHeight - 12) * NativePadMetrics.portrait.barHeight / NativePadMetrics.portrait.baseHeight
        // return screenWidth / 12
        case .phoneHorizontal:
            return (interfaceHeight - 12) * 28 / 153
        // return screenWidth / 18
        case .padHorizontal:
            return (interfaceHeight - 12) * NativePadMetrics.landscape.barHeight / NativePadMetrics.landscape.baseHeight
        // return screenWidth / 22
        }
    }

    @MainActor static func largeTextViewFontSize(
        _ text: String,
        upsideComponent: UpsideComponent?,
        context: KeyboardLayoutContext
    ) -> CGFloat {
        let font = UIFont.systemFont(ofSize: 10)
        let size = text.size(withAttributes: [.font: font])
        // 閉じるボタンの高さの分
        return (self.keyboardScreenHeight(context: context, upsideComponent: upsideComponent) * 0.85) / size.height * 10
    }

    public enum Fonts: Sendable {
        case `default`
        func azooKeyIconFont(fixedSize: CGFloat) -> Font {
            Font.custom("AzooKeyIcon-Regular", fixedSize: fixedSize)
        }

        public func azooKeyIconFont(_ size: CGFloat, relativeTo style: Font.TextStyle = .body) -> Font {
            Font.custom("AzooKeyIcon-Regular", size: size, relativeTo: style)
        }

        @MainActor public func iconFontSize(keyViewFontSizePreference: CGFloat) -> CGFloat {
            if keyViewFontSizePreference != -1 {
                return UIFontMetrics.default.scaledValue(for: keyViewFontSizePreference)
            }
            return UIFontMetrics.default.scaledValue(for: 20)
        }

        @MainActor func iconImageFont(keyViewFontSizePreference: CGFloat, theme: ThemeData<some ApplicationSpecificTheme>) -> Font {
            Font.system(size: self.iconFontSize(keyViewFontSizePreference: keyViewFontSizePreference), weight: theme.textFont.weight)
        }

        func resultViewFontSize(userPrefrerence: CGFloat) -> CGFloat {
            userPrefrerence == -1 ? 18 : userPrefrerence
        }

        func resultViewFont(theme: ThemeData<some ApplicationSpecificTheme>, userSizePrefrerence: CGFloat, fontSize: CGFloat? = nil) -> Font {
            Font.system(size: fontSize ?? resultViewFontSize(userPrefrerence: userSizePrefrerence)).weight(theme.textFont.weight)
        }

        func forceJapaneseFont(text: String) -> AttributedString {
            var attributedString = AttributedString(text)
            attributedString.languageIdentifier = "ja"
            return attributedString
        }

        func forceJapaneseFont(text: String, theme: ThemeData<some ApplicationSpecificTheme>, userSizePrefrerence: CGFloat) -> AttributedString {
            let baseFont = self.resultViewFont(theme: theme, userSizePrefrerence: userSizePrefrerence)

            var attributedString = AttributedString(text)
            attributedString.languageIdentifier = "ja"
            attributedString.font = baseFont

            return attributedString
        }

        enum LabelFontSizeStrategy: Sendable {
            case max
            case xlarge
            case large
            case medium
            case small
            case xsmall
            case xxsmall
            /// 倍率を直に決める（iPad の横の純正の寸法の、字の特殊キーの字など）
            case scaled(CGFloat)

            var scale: CGFloat {
                switch self {
                case let .scaled(value):
                    return value
                case .xlarge:
                    return 1.2
                case .large, .max:
                    return 1
                case .medium:
                    return 0.8
                case .small:
                    return 0.7
                case .xsmall:
                    return 0.6
                case .xxsmall:
                    return 0.5
                }
            }
        }

        private func getMaximumFontSize(for text: String, width: CGFloat, maxFontSize: Int) -> CGFloat {
            var lowerBound = 9
            var upperBound = maxFontSize
            var mid = 0
            while lowerBound < upperBound {
                mid = (lowerBound + upperBound + 1) / 2
                let size = UIFontMetrics.default.scaledValue(for: CGFloat(mid))
                let font = UIFont.systemFont(ofSize: size, weight: .regular)
                let title_size = text.size(withAttributes: [.font: font])
                if title_size.width < width * 0.95 {
                    lowerBound = mid
                } else {
                    upperBound = mid - 1
                }
            }
            let size = UIFontMetrics.default.scaledValue(for: CGFloat(lowerBound))
            return size
        }

        @MainActor func keyLabelFont(text: String, width: CGFloat, fontSize: LabelFontSizeStrategy, userDecidedSize: CGFloat, theme: ThemeData<some ApplicationSpecificTheme>) -> Font {
            if case .max = fontSize {
                let size = self.getMaximumFontSize(for: text, width: width, maxFontSize: 100)
                return Font.system(size: size, weight: theme.textFont.weight, design: .default)
            }

            if userDecidedSize != -1 {
                return .system(size: userDecidedSize * fontSize.scale, weight: theme.textFont.weight, design: .default)
            }
            let maxFontSize = if text.count == 1 {
                Int(25 * fontSize.scale)
            } else {
                Int(22 * fontSize.scale)
            }
            let size = self.getMaximumFontSize(for: text, width: width, maxFontSize: maxFontSize)
            return Font.system(size: size, weight: theme.textFont.weight, design: .default)
        }
    }

    public enum Colors: Sendable {
        case `default`

        public var backGroundColor: Color {
            Color("BackGroundColor_iOS15")
        }

        public var nativeSpecialKeyColor: Color {
            Color("NativeSpecialKeyColor")
        }

        public var specialEnterKeyColor: Color {
            Color("OpenKeyColor")
        }

        public var normalKeyColor: Color {
            Color("NormalKeyColor")
        }

        public var specialKeyColor: Color {
            Color("TabKeyColor_iOS15")
        }

        public var highlightedKeyColor: Color {
            Color("HighlightedKeyColor")
        }

        public var suggestKeyColor: Color {
            .white
        }

        // iPad の純正キーボード（iPadOS 27、縦、日本語ローマ字）に合わせた色。
        // 値は画面の取り込みの画素値（Display P3）。ダークは灰なので P3 と sRGB でほぼ同じ。

        /// パネルの地。ライト P3 (226, 228, 232)、ダーク (31, 31, 31)。
        public var nativePadBackgroundColor: Color {
            Self.dynamicP3(light: (226, 228, 232), dark: (31, 31, 31))
        }

        /// キーの地。文字キーも特殊キーも同じ。ライト白、ダーク (68, 68, 68)。
        public var nativePadKeyColor: Color {
            Self.dynamicP3(light: (255, 255, 255), dark: (68, 68, 68))
        }

        /// 文字キーを押している間の地。パネルの地と同じ灰に沈む（ダークは測っていないので同じ規則を当てた）。
        public var nativePadPressedKeyColor: Color {
            Self.dynamicP3(light: (226, 228, 232), dark: (31, 31, 31))
        }

        /// 特殊キー（削除など）を押している間の地。ライト P3 (196, 197, 201)、ダークは測っていない仮の値。
        public var nativePadSpecialPressedKeyColor: Color {
            Self.dynamicP3(light: (196, 197, 201), dark: (98, 98, 98))
        }

        /// スペースで選んだ候補の地。ライト P3 (248, 248, 250)、ダークは測っていないのでキーの色と同じ
        public var nativePadSelectedCandidateColor: Color {
            Self.dynamicP3(light: (248, 248, 250), dark: (68, 68, 68))
        }

        private static func dynamicP3(light: (CGFloat, CGFloat, CGFloat), dark: (CGFloat, CGFloat, CGFloat)) -> Color {
            Color(uiColor: UIColor { trait in
                let value = trait.userInterfaceStyle == .dark ? dark : light
                return UIColor(displayP3Red: value.0 / 255, green: value.1 / 255, blue: value.2 / 255, alpha: 1)
            })
        }
    }

    public enum Language: Sendable {
        case `default`

        func getEnterKeyText(_ state: EnterKeyState) -> String {
            switch state {
            case .complete:
                return "確定"
            case let .return(type):
                switch type {
                case .default:
                    return "改行"
                case .go:
                    return "開く"
                case .google:
                    return "ググる"
                case .join:
                    return "参加"
                case .next:
                    return "次へ"
                case .route:
                    return "経路"
                case .search:
                    return "検索"
                case .send:
                    return "送信"
                case .yahoo:
                    return "Yahoo!"
                case .done:
                    return "完了"
                case .emergencyCall:
                    return "緊急連絡"
                case .continue:
                    return "続行"
                @unknown default:
                    return "改行"
                }
            }
        }
    }
}
