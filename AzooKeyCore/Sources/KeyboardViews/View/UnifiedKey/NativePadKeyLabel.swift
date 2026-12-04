import Foundation
import SwiftUI

/// iPad の純正の並び（縦・横）で、キーの字をどう置くか。
/// 寸法は iPadOS 27 の純正キーボード（11 インチの縦・横）の画面の取り込みから（pt）。
public enum NativePadLabelPlacement: Sendable, Equatable {
    /// 字のキー: 主の字を下寄りに、上の中央に小さな灰のフリックの字
    case letter(main: String, hint: String?)
    /// 「!、」「?。」のキー: 2 字を同じ大きさで上下に
    case stacked(top: String, bottom: String)
    /// 特殊キー: 印をキーの下の、左右の外側の端に寄せる
    case corner
    /// 字の特殊キー（abc・.?123・あいう など）: 字をキーの下の、左右の外側の端に寄せる
    case cornerText
    /// 空白キー: 字を出さず、右下に小さく入力の言語の字
    case space(String)
    /// 今までどおり中央
    case center
}

struct NativePadKeyLabelMetrics: Sendable {
    /// 主の字の大きさ（縦は小文字の x の高さ 11.5pt、横は 14pt から）
    let mainFontSize: CGFloat
    /// 主の字の箱の下端から、キーの下端まで（ベースラインがキーの下端から 縦 約 9.5pt・横 約 15pt になる）。
    /// 縦はシミュレーターの絵と純正の画面の取り込みを画素で比べて、5 から 4 に直した（字が 2px 高かった）
    let mainBottomPadding: CGFloat
    /// フリックの字の大きさ（数字の高さ 縦 約 8.75pt・横 10.5pt から）
    let hintFontSize: CGFloat
    /// フリックの字の箱の上端から、キーの上端まで（字の上端がキーの上端から 縦 約 10pt・横 14.5pt になる）
    let hintTopPadding: CGFloat
    /// 特殊キーの印の箱の、キーの左右の端からの距離（印の絵そのものは端から 縦 約 7pt・横 10pt になる）
    let cornerHorizontalPadding: CGFloat
    /// 特殊キーの印の箱の、キーの下端からの距離（印の絵の下端はキーの下端から 縦 約 5pt・横 約 9.25pt）
    let cornerBottomPadding: CGFloat
    /// 字の特殊キーの字の、キーの左右の端からの距離（純正は端から 縦 8pt・横 11pt ほど）
    let cornerTextHorizontalPadding: CGFloat
    /// 字の特殊キーの字の箱の、キーの下端からの距離（純正の字の下端はキーの下端から 縦 約 8pt・横 13.5pt）
    let cornerTextBottomPadding: CGFloat
    /// 字の特殊キー（abc・.?123 など）の字の大きさの決め方（縦は .small で 15pt、横は 19pt）
    let cornerTextSize: Design.Fonts.LabelFontSizeStrategy
    /// 特殊キーの印の大きさ。純正の印は縦で tab 45×34px・削除 49×41px・改行 47×41px・隠す 56×47px で、
    /// azooKey の 20pt の印より約 1.15 倍大きい。横はさらに約 1.04 倍
    let cornerIconFontSize: CGFloat
    /// 「!、」「?。」の上の字（! ?）の大きさ（純正の字の高さ 縦 28px・横 43px から）
    let stackedTopFontSize: CGFloat
    /// 「!、」「?。」の下の字（、 。）の大きさ（純正の「。」の 縦 11×12px・横 16px 四方から）
    let stackedBottomFontSize: CGFloat
    /// 「!、」「?。」の上の字の箱の上端から、キーの上端まで
    let stackedTopPadding: CGFloat
    /// 「!、」「?。」の下の字の箱の下端から、キーの下端まで
    let stackedBottomPadding: CGFloat
    /// 全角の句読点（、。）は字の枠の左下に字があるので、純正のようにキーの中央に見えるよう右へずらす
    let fullWidthPunctuationOffset: CGFloat
    /// 空白キーの右下の字の大きさ（16pt 四方ほど。縦も横も同じ大きさ）
    let spaceFontSize: CGFloat
    /// 空白キーの右下の字の、右端・下端からの距離
    let spacePadding: CGFloat

    /// 縦（2026-12-03 実測）
    static let portrait = NativePadKeyLabelMetrics(
        mainFontSize: 22,
        mainBottomPadding: 4,
        hintFontSize: 12.5,
        hintTopPadding: 7,
        cornerHorizontalPadding: 4.5,
        cornerBottomPadding: 3.5,
        cornerTextHorizontalPadding: 7,
        cornerTextBottomPadding: 4.5,
        cornerTextSize: .small,
        cornerIconFontSize: 23,
        stackedTopFontSize: 19,
        stackedBottomFontSize: 21,
        stackedTopPadding: 8,
        stackedBottomPadding: 6.5,
        fullWidthPunctuationOffset: 4.5,
        spaceFontSize: 13,
        spacePadding: 3
    )

    /// 横（2026-12-04 実測、画面 1210pt）。字は縦の約 1.22 倍、フリックの字は約 1.24 倍、「!、」「?。」は約 1.5 倍、
    /// 字の特殊キーの字は約 1.27 倍、印は約 1.04 倍。空白キーの「あ」は縦と同じ大きさ・位置
    static let landscape = NativePadKeyLabelMetrics(
        mainFontSize: 27,
        mainBottomPadding: 8.25,
        hintFontSize: 15.5,
        hintTopPadding: 10,
        cornerHorizontalPadding: 7.5,
        cornerBottomPadding: 7.75,
        cornerTextHorizontalPadding: 9.5,
        cornerTextBottomPadding: 9,
        cornerTextSize: .scaled(0.88),
        cornerIconFontSize: 24,
        stackedTopFontSize: 29,
        stackedBottomFontSize: 30,
        stackedTopPadding: 7,
        stackedBottomPadding: 10.3,
        fullWidthPunctuationOffset: 6.5,
        spaceFontSize: 13,
        spacePadding: 3
    )

    static func forOrientation(_ orientation: KeyboardOrientation) -> NativePadKeyLabelMetrics {
        switch orientation {
        case .vertical:
            portrait
        case .horizontal:
            landscape
        }
    }

    /// フリックの字の灰。ライト P3 (192, 193, 195)、ダーク (126, 126, 126)
    static var hintColor: Color {
        Color(uiColor: UIColor { trait in
            if trait.userInterfaceStyle == .dark {
                return UIColor(displayP3Red: 126 / 255, green: 126 / 255, blue: 126 / 255, alpha: 1)
            }
            return UIColor(displayP3Red: 192 / 255, green: 193 / 255, blue: 195 / 255, alpha: 1)
        })
    }

    /// 空白キーの右下の字の灰。ライト P3 (206, 206, 209)、ダークは測っていないのでフリックの字と同じ
    static var spaceLabelColor: Color {
        Color(uiColor: UIColor { trait in
            if trait.userInterfaceStyle == .dark {
                return UIColor(displayP3Red: 126 / 255, green: 126 / 255, blue: 126 / 255, alpha: 1)
            }
            return UIColor(displayP3Red: 206 / 255, green: 206 / 255, blue: 209 / 255, alpha: 1)
        })
    }
}

/// 字のキーの字（主の字とフリックの字）
struct NativePadLetterLabel: View {
    let main: String
    let hint: String?
    let textColor: Color
    let metrics: NativePadKeyLabelMetrics
    /// HaniWord: キーフリックの引き具合 (0〜1)。0 は止まっているときの置き方
    var flickProgress: CGFloat = 0
    /// キーの高さ (引き具合に合わせてフリックの字を主の字の場所へ降ろすのに使う)
    var keyHeight: CGFloat?

    var body: some View {
        let progress: CGFloat = Swift.min(Swift.max(flickProgress, 0), 1)
        ZStack {
            if let hint {
                if progress > 0 {
                    self.movingHint(hint, progress: progress)
                } else {
                    Text(hint)
                        .font(.system(size: metrics.hintFontSize))
                        .foregroundStyle(NativePadKeyLabelMetrics.hintColor)
                        .lineLimit(1)
                        .padding(.top, metrics.hintTopPadding)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
            }
            Text(main)
                .font(.system(size: metrics.mainFontSize))
                .foregroundStyle(textColor)
                .lineLimit(1)
                .padding(.bottom, metrics.mainBottomPadding)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                // 引くにつれて薄れながら下へ消える
                .opacity(self.mainOpacity(progress: progress))
                .offset(y: self.mainOffset(progress: progress))
        }
        .allowsHitTesting(false)
    }

    private func mainOpacity(progress: CGFloat) -> Double {
        guard hint != nil else {
            return 1
        }
        return Double(Swift.max(0, 1 - progress * 1.6))
    }

    private func mainOffset(progress: CGFloat) -> CGFloat {
        guard hint != nil else {
            return 0
        }
        return progress * metrics.mainFontSize * 0.45
    }

    /// 引いている間のフリックの字: 上の小さな灰の字が、大きく・黒くなりながら主の字の場所へ降りる
    private func movingHint(_ hint: String, progress: CGFloat) -> some View {
        let startScale: CGFloat = metrics.hintFontSize / metrics.mainFontSize
        let scale: CGFloat = startScale + (1 - startScale) * progress
        // 字の真ん中がキーの真ん中に来るまで降ろす (純正の録画 kb_m_r09 では、引き切った字はキーの上下の真ん中。字の箱の高さはおよそ字の大きさの 1.2 倍)
        var travel: CGFloat = 0
        if let keyHeight {
            travel = Swift.max(0, keyHeight / 2 - metrics.mainFontSize * 0.6 - metrics.hintTopPadding)
        }
        return ZStack {
            Text(hint)
                .foregroundStyle(NativePadKeyLabelMetrics.hintColor)
                .opacity(Double(1 - progress))
            Text(hint)
                .foregroundStyle(self.textColor)
                .opacity(Double(progress))
        }
        .font(.system(size: metrics.mainFontSize))
        .lineLimit(1)
        .scaleEffect(scale, anchor: .top)
        .offset(y: travel * progress)
        .padding(.top, metrics.hintTopPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

/// 「!、」「?。」のキーの字（純正は 2 字とも黒で同じくらいの大きさ）
struct NativePadStackedLabel: View {
    let top: String
    let bottom: String
    let textColor: Color
    let metrics: NativePadKeyLabelMetrics

    var body: some View {
        ZStack {
            Text(top)
                .font(.system(size: metrics.stackedTopFontSize))
                .padding(.top, metrics.stackedTopPadding)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            Text(bottom)
                .font(.system(size: metrics.stackedBottomFontSize))
                .offset(x: Self.isFullWidthPunctuation(bottom) ? metrics.fullWidthPunctuationOffset : 0)
                .padding(.bottom, metrics.stackedBottomPadding)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
        .foregroundStyle(textColor)
        .lineLimit(1)
        .allowsHitTesting(false)
    }

    /// CJK の記号と句読点（U+3000〜U+303F）か
    private static func isFullWidthPunctuation(_ text: String) -> Bool {
        guard let scalar = text.unicodeScalars.first else {
            return false
        }
        return (0x3000...0x303F).contains(scalar.value)
    }
}

/// 空白キーの右下の小さな字
struct NativePadSpaceLabel: View {
    let text: String
    let metrics: NativePadKeyLabelMetrics

    var body: some View {
        Text(text)
            .font(.system(size: metrics.spaceFontSize))
            .foregroundStyle(NativePadKeyLabelMetrics.spaceLabelColor)
            .padding(.trailing, metrics.spacePadding)
            .padding(.bottom, metrics.spacePadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            .allowsHitTesting(false)
    }
}
