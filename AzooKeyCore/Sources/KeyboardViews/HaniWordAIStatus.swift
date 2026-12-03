//
//  HaniWordAIStatus.swift
//  HaniWord: AI の変換 (Zenzai の zenz の重み) を読めたか。読めたら候補欄のハニワの丸の右下に小さく「AI」を出す。
//  読み込みの成否と所要時間・使えるメモリの残りは os.Logger (subsystem haniword、category zenz、メッセージの頭 HANIWORD_ZENZ) に出す。
//  拡張の NSLog は実機の syslog で中身が伏せられるので、公開 (privacy: .public) で出す。打った字や文書の中身は出さない
//

import Foundation
import os
import SwiftUI

@MainActor public final class HaniWordAIStatus: ObservableObject {
    public static let shared = HaniWordAIStatus()

    nonisolated private static let logger = Logger(subsystem: "haniword", category: "zenz")

    /// HANIWORD_ZENZ の 1 行を出す (中身は公開。重みのパス・理由・時間・メモリの数だけを渡すこと)
    nonisolated public static func log(_ message: String) {
        self.logger.notice("HANIWORD_ZENZ \(message, privacy: .public)")
    }

    /// この拡張がまだ使えるメモリ (MB。jetsam の上限までの残り。測れなければ -1)
    nonisolated public static func availableMemoryMB() -> Int {
        #if os(iOS)
        return Int(os_proc_available_memory() / 1_048_576)
        #else
        return -1
        #endif
    }

    /// zenz の重みを読めたか
    @Published public private(set) var loaded = false
    /// 最後に見た変換器の zenzStatus (同じなら知らせない)
    private var lastStatus = ""
    private var loggedDisabled = false
    /// 先読みを始めた・読めた重み (同じ重みを何度も読みに行かない)
    private var preloadStarted: Set<URL> = []
    private var preloadedWeight: URL?
    /// 先読みで読めなかった重み (以後その重みでは AI を使わない。Windows 版と同じく、変換のたびに主のスレッドで読み直さない)
    private var preloadFailed: Set<URL> = []

    /// 読み込みの前に知らせた重みの URL (1 つにつき 1 度だけログに出す)
    private var notedWeights: Set<URL> = []

    private init() {}

    /// この重みで AI の変換を今使ってよいか。裏で読んでいる間は使わない (主のスレッドが読み終わりを待って止まらないよう、辞書だけで返す。Windows 版と同じ)。
    /// 読めなかった重みも使わない
    public func aiUsable(weight: URL) -> Bool {
        !self.preloadStarted.contains(weight) && !self.preloadFailed.contains(weight)
    }

    /// AI の変換を使う変換の前に呼ぶ。重みのファイルがあるか・大きさを、URL ごとに 1 度だけログに出す (読み込みで落ちたときの手がかり)
    public func noteWeight(_ url: URL) {
        guard !self.notedWeights.contains(url) else {
            return
        }
        self.notedWeights.insert(url)
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? -1
        Self.log("weight \(url.lastPathComponentWithParent) exists=\(FileManager.default.fileExists(atPath: url.path) ? 1 : 0) size=\(size)")
    }

    /// キーボードを出したときに呼ぶ。AI の変換がオンなら、zenz の重みを裏のスレッドで読み始める (読めたら「AI」の印)。
    /// load は重みを読む関数 (変換器の preloadZenz。読めれば nil、読めなければ理由)。どのスレッドから呼ばれてもよいもの
    public func preload(zenzaiEnabled: Bool, weight: URL, load: @escaping @Sendable (URL) -> String?) {
        guard zenzaiEnabled else {
            self.observe(zenzaiEnabled: false, status: "", elapsed: 0)
            return
        }
        self.loggedDisabled = false
        if self.preloadedWeight == weight {
            // 前に読めた (共有の置き場に残っている見込み。消されていても最初の AI の変換で読み直す)
            if !self.loaded {
                self.loaded = true
            }
            return
        }
        guard !self.preloadStarted.contains(weight), !self.preloadFailed.contains(weight) else {
            return
        }
        self.preloadStarted.insert(weight)
        self.noteWeight(weight)
        let before = Self.availableMemoryMB()
        Self.log("preload start \(weight.lastPathComponentWithParent) available=\(before)MB")
        Task.detached(priority: .utility) {
            let started = Date()
            let error = load(weight)
            let milliseconds = Int(Date().timeIntervalSince(started) * 1000)
            let after = Self.availableMemoryMB()
            await MainActor.run {
                self.preloadStarted.remove(weight)
                if let error {
                    Self.log("preload failed \(weight.lastPathComponentWithParent) reason=\(error) (\(milliseconds) ms) available=\(after)MB")
                    self.preloadFailed.insert(weight)
                    self.loaded = false
                } else {
                    Self.log("preload loaded \(weight.lastPathComponentWithParent) (\(milliseconds) ms) available=\(before)MB->\(after)MB")
                    self.preloadedWeight = weight
                    self.loaded = true
                }
            }
        }
    }

    /// 変換のたびに呼ぶ。status は変換器の zenzStatus ("load <重みの URL>"、読めなければ後ろに理由)、elapsed はその変換にかかった秒。
    /// 初めて読めた変換の時間は、重みの読み込み (先読みが済んでいなければ) と最初の推論を合わせたもの
    public func observe(zenzaiEnabled: Bool, status: String, elapsed: TimeInterval) {
        guard zenzaiEnabled else {
            if self.loaded {
                self.loaded = false
            }
            if !self.loggedDisabled {
                Self.log("disabled (AI の変換は設定でオフ)")
                self.loggedDisabled = true
            }
            self.lastStatus = ""
            self.preloadedWeight = nil
            // 設定でオフにしたら、読めなかった重みも次にオンにしたとき読み直す
            self.preloadFailed.removeAll()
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
            self.preloadedWeight = nil
            Self.log("failed \(Self.shortStatus(String(status[..<range.lowerBound]))) reason=\(status[range.upperBound...]) (\(milliseconds) ms) available=\(Self.availableMemoryMB())MB")
        } else {
            self.loaded = true
            Self.log("loaded \(Self.shortStatus(status)) (first AI conversion \(milliseconds) ms) available=\(Self.availableMemoryMB())MB")
        }
    }

    /// "load file:///…/zenz-v3.2-small-gguf/ggml-model-Q5_K_M.gguf" → "load zenz-v3.2-small-gguf/ggml-model-Q5_K_M.gguf" (容れ物のパスは出さない)
    private static func shortStatus(_ status: String) -> String {
        guard let space = status.firstIndex(of: " "), let url = URL(string: String(status[status.index(after: space)...])) else {
            return status
        }
        return String(status[..<space]) + " " + url.lastPathComponentWithParent
    }
}

private extension URL {
    /// 親のフォルダ名/ファイル名 (容れ物のパスは出さない)
    var lastPathComponentWithParent: String {
        self.deletingLastPathComponent().lastPathComponent + "/" + self.lastPathComponent
    }
}
