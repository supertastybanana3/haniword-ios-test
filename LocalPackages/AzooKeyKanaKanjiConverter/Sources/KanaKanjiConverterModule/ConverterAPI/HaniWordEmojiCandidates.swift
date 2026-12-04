//
//  HaniWordEmojiCandidates.swift
//  HaniWord (iPad 版だけの足し): 打った読みにちょうど合う絵文字 (本体アプリが書き出す絵文字の辞書の語) を、候補の一覧の上のほうに出す。
//  iPad の純正のキーボードは、変換の候補の 2〜3 番目に絵文字を混ぜる。辞書の値のままだと絵文字は一覧の後ろにあり、畳んだ候補欄に出ない
//

import SwiftUtils

public enum HaniWordEmojiCandidates {
    /// 絵文字だけでできた字か (数字・#・* のように絵文字にもなる ASCII は除く)
    public static func isEmoji(_ text: String) -> Bool {
        guard !text.isEmpty else {
            return false
        }
        return text.allSatisfy { character in
            let scalars = character.unicodeScalars
            guard let first = scalars.first, !first.isASCII else {
                return false
            }
            return first.properties.isEmojiPresentation
                || scalars.contains { $0.value == 0xFE0F }
                || (first.properties.isEmoji && scalars.count > 1)
        }
    }

    /// 読み (ひらがな) にちょうど合う 1 語の絵文字の候補のうち、いちばん前のものを position 番目 (0 始まり) へ移す。
    /// すでに position より前にあれば動かさない。読みが合う絵文字が無ければ何もしない
    public static func promote(_ candidates: inout [Candidate], reading: String, position: Int = 2) {
        guard !reading.isEmpty else {
            return
        }
        let katakana = reading.toKatakana()
        guard let index = candidates.firstIndex(where: { candidate in
            candidate.data.count == 1 && candidate.data[0].ruby == katakana && isEmoji(candidate.text)
        }), index > position else {
            return
        }
        let candidate = candidates.remove(at: index)
        candidates.insert(candidate, at: min(position, candidates.count))
    }
}
