//
//  HaniWordZenzPreload.swift
//  HaniWord (iPad 版だけの足し): zenz の重みを、最初の AI の変換より前に裏のスレッドで読み込む (Windows 版の zenz_preload と同じ考え)。
//  読んだ重みはモデル単位の共有の置き場 (SharedZenzCache) に残り、最初の AI の変換の getModel はそれを使う
//

public import Foundation

extension KanaKanjiConverter {
    /// zenz の重みを読み込む。どのスレッドから呼んでもよい (共有の置き場が鍵で守っている)。読めれば nil、読めなければ理由
    public nonisolated static func preloadZenz(modelURL: URL) -> String? {
        do {
            _ = try Zenz.shared(resourceURL: modelURL)
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}
