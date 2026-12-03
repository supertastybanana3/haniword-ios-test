import Foundation
import SwiftUI

/// iPad の純正の並び（縦）で、キーの字をどう置くか。
/// 寸法は iPadOS 27 の純正キーボード（11 インチ縦）の画面の取り込みから（pt）。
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

enum NativePadKeyLabelMetrics {
    /// 主の字の大きさ（小文字の x の高さ 11.5pt から）
    static let mainFontSize: CGFloat = 22
    /// 主の字の箱の下端から、キーの下端まで（ベースラインがキーの上端から約 45.5pt になる）。
    /// シミュレーターの絵と純正の画面の取り込みを画素で比べて、5 から 4 に直した（字が 2px 高かった）
    static let mainBottomPadding: CGFloat = 4
    /// フリックの字の大きさ（数字の高さ約 8.75pt から）
    static let hintFontSize: CGFloat = 12.5
    /// フリックの字の箱の上端から、キーの上端まで（字の上端がキーの上端から約 10pt になる）
    static let hintTopPadding: CGFloat = 7
    /// 特殊キーの印の箱の、キーの左右の端からの距離（印の絵そのものは端から約 7pt になる）
    static let cornerHorizontalPadding: CGFloat = 4.5
    /// 特殊キーの印の箱の、キーの下端からの距離（印の絵の下端はキーの下端から約 5pt、「abc」などの字は約 7pt）
    static let cornerBottomPadding: CGFloat = 3.5
    /// 字の特殊キーの字の、キーの左右の端からの距離（純正は端から 8pt ほど）
    static let cornerTextHorizontalPadding: CGFloat = 7
    /// 字の特殊キーの字の箱の、キーの下端からの距離（純正の字の下端はキーの下端から約 8pt）
    static let cornerTextBottomPadding: CGFloat = 4.5
    /// 特殊キーの印の大きさ。純正の印は tab 45×34px・削除 49×41px・改行 47×41px・隠す 56×47px で、
    /// azooKey の 20pt の印より約 1.15 倍大きい
    static let cornerIconFontSize: CGFloat = 23
    /// 「!、」「?。」の上の字（! ?）の大きさ（純正の字の高さ 26px から）
    static let stackedTopFontSize: CGFloat = 19
    /// 「!、」「?。」の下の字（、 。）の大きさ（純正の「。」の 10px 四方から）
    static let stackedBottomFontSize: CGFloat = 21
    /// 「!、」「?。」の上の字の箱の上端から、キーの上端まで
    static let stackedTopPadding: CGFloat = 8
    /// 「!、」「?。」の下の字の箱の下端から、キーの下端まで
    static let stackedBottomPadding: CGFloat = 6.5
    /// 全角の句読点（、。）は字の枠の左下に字があるので、純正のようにキーの中央に見えるよう右へずらす
    static let fullWidthPunctuationOffset: CGFloat = 4.5
    /// 空白キーの右下の字の大きさ（16pt 四方ほど）
    static let spaceFontSize: CGFloat = 13
    /// 空白キーの右下の字の、右端・下端からの距離
    static let spacePadding: CGFloat = 3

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

    var body: some View {
        ZStack {
            if let hint {
                Text(hint)
                    .font(.system(size: NativePadKeyLabelMetrics.hintFontSize))
                    .foregroundStyle(NativePadKeyLabelMetrics.hintColor)
                    .lineLimit(1)
                    .padding(.top, NativePadKeyLabelMetrics.hintTopPadding)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            Text(main)
                .font(.system(size: NativePadKeyLabelMetrics.mainFontSize))
                .foregroundStyle(textColor)
                .lineLimit(1)
                .padding(.bottom, NativePadKeyLabelMetrics.mainBottomPadding)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
        .allowsHitTesting(false)
    }
}

/// 「!、」「?。」のキーの字（純正は 2 字とも黒で同じくらいの大きさ）
struct NativePadStackedLabel: View {
    let top: String
    let bottom: String
    let textColor: Color

    var body: some View {
        ZStack {
            Text(top)
                .font(.system(size: NativePadKeyLabelMetrics.stackedTopFontSize))
                .padding(.top, NativePadKeyLabelMetrics.stackedTopPadding)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            Text(bottom)
                .font(.system(size: NativePadKeyLabelMetrics.stackedBottomFontSize))
                .offset(x: Self.isFullWidthPunctuation(bottom) ? NativePadKeyLabelMetrics.fullWidthPunctuationOffset : 0)
                .padding(.bottom, NativePadKeyLabelMetrics.stackedBottomPadding)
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

    var body: some View {
        Text(text)
            .font(.system(size: NativePadKeyLabelMetrics.spaceFontSize))
            .foregroundStyle(NativePadKeyLabelMetrics.spaceLabelColor)
            .padding(.trailing, NativePadKeyLabelMetrics.spacePadding)
            .padding(.bottom, NativePadKeyLabelMetrics.spacePadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            .allowsHitTesting(false)
    }
}
