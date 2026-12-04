//
//  HaniWordKeyFlick.swift
//  HaniWord: iPad の「キーフリック」(字のキーを下へ引くと、キーの上の小さな字が入る) の引き具合の計算。
//
//  純正 (2026-12-03 の録画): 引くにつれて上の小さな字が大きく・黒くなりながらキーの中央へ降り、元の字は薄れて下へ消える。
//  - 引き具合は下への動きに比例 (しきい値で 1)。しきい値まで引いて離すと上の字、届かずに離す・途中で戻すと元の字
//  - 斜めでも、横の動きが縦の 1.5 倍までなら下への動きとして数える
//  - 下へ少し動かしたら、長押しのアクセントの一覧は出さない (ゆっくり引いても一覧にならない)
//  座標は呼ぶ側が渡す (試験で差し替えられるように)。Foundation だけに頼る (Linux でも試す)。
//

import Foundation

public enum HaniWordKeyFlick {
    /// 横の動きが縦のこの倍までなら、下へ引いたと見なす
    public static let maxHorizontalRatio: Double = 1.5
    /// 下へこれだけ動かしたら、長押しの一覧をやめる (pt)。純正の値は分からない (推)
    public static let longPressCancelDistance: Double = 10

    /// 引き具合 (0〜1)。dx・dy は押した所からの指の動き (下が正)、threshold は上の字になる下への距離
    public static func progress(dx: Double, dy: Double, threshold: Double) -> Double {
        guard dy > 0, threshold > 0, dx.magnitude <= dy * maxHorizontalRatio else {
            return 0
        }
        return Swift.min(dy / threshold, 1)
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
