//
//  HaniWordRechoice.swift
//  HaniWord: 選び直しの見分け。確定した字 (T1) を消して同じ読みを打ち直し、別の候補 (T2) を選んだら、T2 を少し強く覚え、
//  T1 を前の確定で覚えていればその覚えを消す (学習の効きすぎの直しの「利用者が選び直したら学習を弱めるか消す」)。
//  見分け: 読みが同じ・前の確定から 60 秒以内・左の文脈の終わりに T1 が残っていない・T2 が T1 と違う
//  (打ち直したあと前と同じ字をもう一度選んだときは T1 と T2 が同じなので、選び直しに数えない)。
//  T1 を確定したときの左の文脈が分かれば、今の左の文脈がそれと同じとき (T1 を消して同じ所に打ち直した) だけにする
//  (科学、化学 のように、T1 を残したまま同じ読みを続けて別の字にしたのを選び直しにしない)
//

import Foundation

public enum HaniWordRechoice {
    /// 前の確定から、選び直しと見る時間
    public static let window: TimeInterval = 60

    /// - previousLeft: T1 を確定したときの左の文脈 (分からなければ nil)
    public static func isRechoice(previousReading: String, previousText: String, previousAt: Date, previousLeft: String? = nil,
                                  reading: String, text: String, now: Date, leftText: String) -> Bool {
        let elapsed = now.timeIntervalSince(previousAt)
        return !reading.isEmpty && reading == previousReading && !previousText.isEmpty && text != previousText
            && elapsed >= 0 && elapsed <= window
            && !leftText.hasSuffix(previousText)
            && (previousLeft.map { $0 == leftText } ?? true)
    }
}
