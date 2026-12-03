//
//  HaniWordPasteSuggestion.swift
//  HaniWord: 何も打っていないとき、クリップボードに文字があれば候補欄の空いた所に「貼り付け」を出す (純正の「〜からペースト」に当たる。文字だけ)。
//  出すかどうかは UIPasteboard の hasStrings と changeCount だけで決める (中身は読まない。読むと iPadOS が「貼り付けました」の知らせを出すことがあるため)。
//  中身は押したときにだけ読む。同じ changeCount の物を 1 度貼ったら、次に変わるまで出さない。フルアクセスが無いときは出さない
//

import Foundation
import UIKit

@MainActor public enum HaniWordPasteSuggestion {
    /// 候補に中身の頭を見せるか (既定は見せない。実機で知らせが出ないと分かったら true に)
    public static var showsPreview = false
    /// 中身の頭として見せる字数
    static let previewLength = 12
    /// 1 度貼った (または出すのをやめた) ときの changeCount
    private static var usedChangeCount: Int?

    /// 今「貼り付け」を出してよいか
    public static func isAvailable(hasFullAccess: Bool) -> Bool {
        guard hasFullAccess else {
            return false
        }
        let pasteboard = UIPasteboard.general
        return pasteboard.hasStrings && pasteboard.changeCount != self.usedChangeCount
    }

    /// 候補の字 (既定は「貼り付け」。showsPreview なら中身の頭も)
    public static func label() -> String {
        guard self.showsPreview, let text = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return "貼り付け"
        }
        let head = text.count > self.previewLength ? String(text.prefix(self.previewLength)) + "…" : text
        return "「\(head)」を貼り付け"
    }

    /// 貼ったので、次に変わるまで出さない
    public static func markUsed() {
        self.usedChangeCount = UIPasteboard.general.changeCount
    }
}
