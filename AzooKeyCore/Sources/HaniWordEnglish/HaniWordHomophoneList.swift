//
//  HaniWordHomophoneList.swift
//  HaniWord: 全文の候補に、1 番の全文のうち同音語の取り合いがいちばん僅差の所 1 か所を、その所の同音語に替えた全文を 2 つまで足す
//  (Windows 版の homophone_list.swift と同じ決まり)。AI ありの一覧は全文が AI の 1 つだけになり、別の同音語の全文が一覧に出なかった。
//  同音語は辞書だけで引き、AI はもう 1 回回さない。1 番は替えない
//

import Foundation
import KanaKanjiConverterModule

public enum HaniWordHomophoneList {
    /// 足す線 (1 番の並びと替えた並びの、辞書の道の点の差がこれより大きい所には足さない)
    public static let defaultMargin: Float = 3.0
    /// 辞書だけの一覧 (打つあいだ・AI を使わない設定) にもかけるか。辞書だけの一覧は格子の全文の候補が並ぶので、今は AI ありの一覧だけ
    public static let appliesToDictionaryOnly = false

    /// 同音語を探す自立語か (品詞は IPADIC の left-id.def の並び): 形容詞・自立 (11…52)・動詞・自立 (561…867)・副詞 (1281・1282)・
    /// 名詞のサ変接続・ナイ形容詞語幹・一般・形容動詞語幹・副詞可能 (1283・1284・1285・1287・1314)。固有名詞・数・接尾・代名詞・非自立・助詞・助動詞・記号は見ない
    public static func isContentWord(_ element: DicdataElement) -> Bool {
        let c = element.lcid
        return (11...52).contains(c) || (561...867).contains(c) || c == 1281 || c == 1282 || [1283, 1284, 1285, 1287, 1314].contains(c)
    }

    /// 漢字 (々 を含む) を 1 字以上含むか
    public static func hasKanji(_ word: String) -> Bool {
        word.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) || (0x3400...0x4DBF).contains($0.value) || $0.value == 0x3005 }
    }

    /// best (1 番の語の並び) の自立語 (読み 2 字以上) ごとに、alternatives (同じ読みの 1 語の候補) から表記の違う漢字を含む語を取り、その語だけ替えた並びと
    /// 元の並びの pathValue の差 (元 − 替えた形) を出す。替えた全文が present (もう一覧にある全文) にあるものは数えない。
    /// 差の最小がいちばん小さい所 (同じなら後ろの所) を選び、そこを差の小さい順に limit 個まで替えた並び。選んだ所の最小の差が margin より大きければ空
    public static func variants(_ best: [DicdataElement], alternatives: (DicdataElement) -> [DicdataElement],
                                pathValue: ([DicdataElement]) -> PValue, margin: Float, limit: Int = 2,
                                present: Set<String> = []) -> [[DicdataElement]] {
        let base = Float(pathValue(best))
        var chosen: (index: Int, scored: [(element: DicdataElement, gap: Float)])?
        for (i, element) in best.enumerated() where Self.isContentWord(element) && element.ruby.count >= 2 {
            var seen: Set<String> = [element.word]
            var scored: [(element: DicdataElement, gap: Float)] = []
            for alternative in alternatives(element) where alternative.ruby == element.ruby && !seen.contains(alternative.word) && Self.hasKanji(alternative.word) {
                seen.insert(alternative.word)
                var data = best
                data[i] = alternative
                if present.contains(data.map(\.word).joined()) {
                    continue
                }
                scored.append((alternative, base - Float(pathValue(data))))
            }
            scored.sort { $0.gap < $1.gap }
            guard let first = scored.first, first.gap <= margin else {
                continue
            }
            if let current = chosen, first.gap > current.scored[0].gap {
                continue
            }
            chosen = (i, scored)
        }
        guard let chosen else {
            return []
        }
        return chosen.scored.filter { $0.gap <= margin }.prefix(limit).map { alternative in
            var data = best
            data[chosen.index] = alternative.element
            return data
        }
    }

    /// 一覧の 1 番 (打った読み全体の候補で、表記が語の並びのとおりのとき) に variants をかけ、替えた全文を 1 番のすぐ後ろ (2・3 番) に入れる。
    /// 足した候補の表記も返す (書き出しの印)。1 番とほかの並びは替えない
    public static func inserting(_ candidates: [Candidate], reading: String, margin: Float,
                                 alternatives: (DicdataElement) -> [DicdataElement],
                                 pathValue: ([DicdataElement]) -> PValue) -> (candidates: [Candidate], added: [String]) {
        guard let first = candidates.first, !first.data.isEmpty, first.data.map(\.word).joined() == first.text,
              HaniWordCandidates.reading(of: first) == HaniWordCandidates.katakana(reading) else {
            return (candidates, [])
        }
        let present = Set(candidates.map(\.text))
        let found = Self.variants(first.data, alternatives: alternatives, pathValue: pathValue, margin: margin, present: present)
        guard !found.isEmpty else {
            return (candidates, [])
        }
        let made = found.map { data in
            Candidate(text: data.map(\.word).joined(), value: first.value, composingCount: first.composingCount,
                      lastMid: data.last?.mid ?? first.lastMid, data: data)
        }
        var out = candidates
        out.insert(contentsOf: made, at: 1)
        return (out, made.map(\.text))
    }
}
