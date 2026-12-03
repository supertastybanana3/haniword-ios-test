//
//  HaniWordAIStatus.swift
//  HaniWord: AI の変換 (Zenzai の zenz の重み) を読めたか。読めたら候補欄のハニワの丸の右下に小さく「AI」を出す。
//  読み込みの成否と所要時間は NSLog (HANIWORD_ZENZ) にも出す (Console で見られる)
//

import Foundation
import SwiftUI

@MainActor public final class HaniWordAIStatus: ObservableObject {
    public static let shared = HaniWordAIStatus()

    /// zenz の重みを読めたか
    @Published public private(set) var loaded = false
    /// 最後に見た変換器の zenzStatus (同じなら知らせない)
    private var lastStatus = ""
    private var loggedDisabled = false

    /// 読み込みの前に知らせた重みの URL (1 つにつき 1 度だけログに出す)
    private var notedWeights: Set<URL> = []

    private init() {}

    /// AI の変換を使う変換の前に呼ぶ。重みのファイルがあるか・大きさを、URL ごとに 1 度だけログに出す (読み込みで落ちたときの手がかり)
    public func noteWeight(_ url: URL) {
        guard !self.notedWeights.contains(url) else {
            return
        }
        self.notedWeights.insert(url)
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? -1
        NSLog("HANIWORD_ZENZ weight %@ exists=%d size=%lld", url.path, FileManager.default.fileExists(atPath: url.path) ? 1 : 0, size)
    }

    /// 変換のたびに呼ぶ。status は変換器の zenzStatus ("load <重みの URL>"、読めなければ後ろに理由)、elapsed はその変換にかかった秒。
    /// 初めて読めた変換の時間は、重みの読み込みと最初の推論を合わせたもの
    public func observe(zenzaiEnabled: Bool, status: String, elapsed: TimeInterval) {
        guard zenzaiEnabled else {
            if self.loaded {
                self.loaded = false
            }
            if !self.loggedDisabled {
                NSLog("HANIWORD_ZENZ disabled (AI の変換は設定でオフ)")
                self.loggedDisabled = true
            }
            self.lastStatus = ""
            return
        }
        self.loggedDisabled = false
        guard !status.isEmpty, status != self.lastStatus else {
            return
        }
        self.lastStatus = status
        let milliseconds = Int(elapsed * 1000)
        // 変換器は、読めなかったとき "load <URL>" の後ろに空白 4 つと理由を付ける (URL には空白が入らない)
        if let range = status.range(of: "    ") {
            self.loaded = false
            NSLog("HANIWORD_ZENZ failed %@ reason=%@ (%d ms)", String(status[..<range.lowerBound]), String(status[range.upperBound...]), milliseconds)
        } else {
            self.loaded = true
            NSLog("HANIWORD_ZENZ loaded %@ (first conversion %d ms)", status, milliseconds)
        }
    }
}
