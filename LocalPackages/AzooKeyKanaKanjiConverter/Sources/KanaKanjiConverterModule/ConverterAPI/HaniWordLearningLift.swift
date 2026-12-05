//
//  HaniWordLearningLift.swift
//  HaniWord (iPad、2026-12-05 学習の効きすぎの根の直し): 学習の語の点を、その語の辞書の値からの上限つきの持ち上げに抑える。
//  azooKey の学習の点 (−1 − 4/読みの字数 − 3(1 − 回数/255)³) は辞書の値を見ない固定の点なので、1 回選んだまれな語や短い読みの語が、
//  別の文の部分の読みにも割り込む。本体の辞書 (ほかの辞書も) に同じ読み・同じ字の語がある学習の語は、点を
//  「その語の辞書の値 ＋ 持ち上げ」までに抑える (今の点は上限に残す)。持ち上げは 1 回目で firstLift、回数とともに少しずつ増えて maxLift まで。
//  となりとつないだ要素 (文節の二つ組)・辞書に無い語は、同じ並びでしか当たらないので今の点のまま。
//  回数は確定の仕方ごとの単位で数える (ふつう 2・弱め 1・強め 3。Strength)
//

import Foundation

public enum HaniWordLearningLift {
    /// 抑えるか (試験で前後を比べるため。既定は真)
    nonisolated(unsafe) public static var enabled = true
    /// ふつうの確定 1 回目の持ち上げ (2026-12-05 の比べの組 (Windows 版の t69 の 261 項目＋自作の 6 項目、辞書だけ) で、先に決めた決まり
    /// 〈同じ並びで 1 番目が今の式の 95% 以上・一覧の 2 番目までが今の式以上、を満たす組のうち悪が最少〉で選んだ値)
    nonisolated(unsafe) public static var firstLift: Float = 4.0
    /// 持ち上げの上限 (同じ決まりで選んだ値)
    nonisolated(unsafe) public static var maxLift: Float = 4.0
    /// 上限に届く回数 (ふつうの確定の回数で数える)
    nonisolated(unsafe) public static var selectionsToMax: Float = 4

    /// 確定の仕方 (学習の回数に足す単位)
    public enum Strength: Sendable {
        /// ライブ変換が自分で確定した頭の文節
        case weak
        /// 候補を叩いた・空白で選んで確定した
        case normal
        /// 確定したものを消して同じ読みを打ち直し、別の候補を選んだ (選び直し)
        case strong

        public var units: UInt8 {
            switch self {
            case .weak: 1
            case .normal: HaniWordLearningLift.unitsPerSelection
            case .strong: 3
            }
        }
    }

    /// ふつうの確定 1 回で回数に足す数 (回数はこの単位で持つ)
    public static let unitsPerSelection: UInt8 = 2

    /// 回数 (単位つき) からの持ち上げ
    public static func lift(units: Float) -> Float {
        let n = units / Float(unitsPerSelection)
        guard n > 0 else {
            return 0
        }
        if n < 1 {
            return firstLift * n
        }
        let t: Float = selectionsToMax <= 1 ? 1 : min(1, (n - 1) / (selectionsToMax - 1))
        return firstLift + (max(maxLift, firstLift) - firstLift) * t
    }

    /// azooKey の学習の点から回数 (単位つき) を戻す (点は −1 − 4/読みの字数 − 3(1 − 回数/255)³ に、並びの差の 0.001 ほど)
    public static func units(fromLearnedValue value: Float, rubyCount: Int) -> Float {
        guard rubyCount > 0 else {
            return 0
        }
        let x = max(0, (-1 - 4 / Float(rubyCount) - value) / 3)
        let d = min(1, Float(Foundation.pow(Double(x), 1.0 / 3.0)))
        return max(0, min(255, 255 * (1 - d)))
    }
}
