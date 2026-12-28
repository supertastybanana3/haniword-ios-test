//
//  HaniWordKeyFlick.swift
//  HaniWord: iPad の「キーフリック」(字のキーを下へ引くと、キーの上の小さな字が入る) の引き具合の計算。
//
//  純正 (2026-12-03 の録画): 引くにつれて上の小さな字が大きく・黒くなりながらキーの中央へ降り、元の字は薄れて下へ消える。
//  - 引き具合は下への動きに比例 (しきい値で 1)。しきい値まで引いて離すと上の字、届かずに離すと元の字
//  - しきい値まで引いてから戻して離すと、何も入らない (取り消し。12-05 の実機 iPadOS 27.2 の実測: 押した所まで戻す・半分戻すとも)
//  - しきい値は 50pt (12-05 の実測: 下へ 40pt・45pt は元の字、55pt で上の字)
//  - 斜めでも、横の動きが縦の 1.5 倍までなら下への動きとして数える
//  - 下へ少し動かしたら、長押しのアクセントの一覧は出さない (ゆっくり引いても一覧にならない)。
//    長押しの一覧が出たあとでも、しきい値まで下へ引けば上の字 (12-05 の実測: a を 0.7 秒押してから下へ → @)
//  座標は呼ぶ側が渡す (試験で差し替えられるように)。Foundation だけに頼る (Linux でも試す)。
//

import Foundation

public enum HaniWordKeyFlick {
    /// 上の字になる下への距離 (pt)。純正の実測 (12-05) で 45pt は元の字、55pt は上の字だったので、その間
    public static let threshold: Double = 50

    /// 離したときに入るもの
    public enum Outcome: Equatable, Sendable {
        /// 元の字 (しきい値に届かなかった)
        case original
        /// 上の字
        case flicked
        /// 取り消し (しきい値まで引いてから戻した)
        case cancelled
    }

    /// 押した所からの指の動きの列 (dx, dy) から、離したときに入るもの。キーの見た目の側 (UnifiedGenericKeyView) と同じ決まり
    public static func outcome(path: [(dx: Double, dy: Double)], threshold: Double = HaniWordKeyFlick.threshold) -> Outcome {
        var reached = false
        for point in path {
            if commits(dx: point.dx, dy: point.dy, threshold: threshold) {
                reached = true
            } else if reached {
                return .cancelled
            }
        }
        return reached ? .flicked : .original
    }

    /// 横の動きが縦のこの倍までなら、下へ引いたと見なす
    public static let maxHorizontalRatio: Double = 1.5
    /// 下へこれだけ動かしたら、長押しの一覧をやめる (pt)。純正の値は分からない (推)
    public static let longPressCancelDistance: Double = 10

    /// 字が動き始めるまでの下への遊び (pt)。タップの指の小さなずれでは、キーの字を動かさない。
    /// 長押しの一覧をやめる距離とそろえる (ここから先は下へ引いていると見なす)。純正の値は分からない (推)
    public static let visualSlop: Double = longPressCancelDistance

    /// 引き具合 (0〜1)。dx・dy は押した所からの指の動き (下が正)、threshold は上の字になる下への距離
    public static func progress(dx: Double, dy: Double, threshold: Double) -> Double {
        guard dy > 0, threshold > 0, dx.magnitude <= dy * maxHorizontalRatio else {
            return 0
        }
        return Swift.min(dy / threshold, 1)
    }

    /// キーの字の動きに使う引き具合 (0〜1)。遊びの中は 0、しきい値で 1 (離したときに入る字の決まり commits と同じ所)
    public static func visualProgress(dx: Double, dy: Double, threshold: Double) -> Double {
        let progress = progress(dx: dx, dy: dy, threshold: threshold)
        guard progress > 0, progress < 1, threshold > visualSlop else {
            return progress
        }
        return Swift.max(0, (dy - visualSlop) / (threshold - visualSlop))
    }

    /// 今離すと上の字が入るか (しきい値まで引いている)
    public static func commits(dx: Double, dy: Double, threshold: Double) -> Bool {
        progress(dx: dx, dy: dy, threshold: threshold) >= 1
    }

    /// 長押しの一覧をやめるか (下へ引き始めた)
    public static func cancelsLongPress(dx: Double, dy: Double) -> Bool {
        dy >= longPressCancelDistance && dx.magnitude <= dy * maxHorizontalRatio
    }
}
