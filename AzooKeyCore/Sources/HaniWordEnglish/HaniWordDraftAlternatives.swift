//
//  HaniWordDraftAlternatives.swift
//  HaniWord: AI の清書の一覧に、辞書だけの変換の一覧にあった全文 (語の区切りや字の書き方が違う形) を 2 つまで足す。
//  AI ありの一覧は、AI の 1 番と頭が同じ候補だけに絞られるので、辞書だけの一覧では 2・3 番目に見えていた全文が、清書のあと選べなくなっていた。
//  1 番と、AI の一覧にある全文の順は替えない。足す所は、一覧の頭に並ぶ全文のすぐ後ろ (頭の文節の候補より前)
//

import Foundation
import KanaKanjiConverterModule

public enum HaniWordDraftAlternatives {
    /// 足す数。2026-12-30 の数え (AI の 1 番が外れた文で、正解の全文が 5 番目までに入る数): 調整用 78 文 19 → 25、確かめ用 80 文 16 → 29、
    /// 自作の話し言葉 44 文 13 → 29。3 つにしても 1〜2 文しか増えず、頭の文節の候補がもう 1 つ下がる
    public static let defaultLimit = 2
    /// 足す線 (1 番との、辞書の道の点の差がこれより大きい全文は足さない。辞書だけの一覧の 1 番だけは、打っている間に見えていた形なので線を見ない)
    public static let defaultMargin: Float = 2.0

    /// 読み全体を語で覆う全文か。漢字の無い 1 語の候補 (読みをそのまま かな・カタカナ・半角カナ・英字にした物) と顔文字は数えない
    static func isWholeSentence(_ candidate: Candidate, target: String) -> Bool {
        guard HaniWordCandidates.reading(of: candidate) == target, !HaniWordKaomoji.containsKaomoji(candidate) else {
            return false
        }
        return candidate.data.count > 1 || HaniWordHomophoneList.hasKanji(candidate.text)
    }

    /// 英字 (半角・全角) を含むか
    static func hasLatin(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x41...0x5A).contains($0.value) || (0x61...0x7A).contains($0.value) || (0xFF21...0xFF3A).contains($0.value) || (0xFF41...0xFF5A).contains($0.value) }
    }

    /// refined (AI の清書の一覧) に、draft (同じ読みの、辞書だけの変換の一覧) の全文を足した一覧。1 番が全文でなければ (予測・頭の文節だけ) 何もしない。
    /// 1 番に無い英字を含む全文は足さない (かなで打った所を英字にする候補を前に出さない決まり)
    public static func inserting(_ refined: [Candidate], draft: [Candidate], reading: String, limit: Int = defaultLimit, margin: Float = defaultMargin,
                                 pathValue: ([DicdataElement]) -> PValue) -> [Candidate] {
        let target = HaniWordCandidates.katakana(reading)
        guard limit > 0, let best = refined.first, best.data.count > 0, Self.isWholeSentence(best, target: target) else {
            return refined
        }
        let front = refined.prefix { Self.isWholeSentence($0, target: target) }.count
        var seen = Set(refined.prefix(front).map(\.text))
        let bestValue = Float(pathValue(best.data))
        let bestHasLatin = Self.hasLatin(best.text)
        var added: [Candidate] = []
        for (index, candidate) in draft.lazy.filter({ Self.isWholeSentence($0, target: target) }).enumerated() {
            guard added.count < limit else {
                break
            }
            guard !seen.contains(candidate.text), bestHasLatin || !Self.hasLatin(candidate.text),
                  index == 0 || bestValue - Float(pathValue(candidate.data)) <= margin else {
                continue
            }
            seen.insert(candidate.text)
            added.append(candidate)
        }
        guard !added.isEmpty else {
            return refined
        }
        // 足した全文が AI の一覧の後ろの方にもあれば、そちらを除く (前へ上げた形)
        let addedTexts = Set(added.map(\.text))
        return Array(refined.prefix(front)) + added + refined.dropFirst(front).filter { !addedTexts.contains($0.text) }
    }
}
