//
//  HaniWordKanaLatin.swift
//  HaniWord: かなで打った所 (英字の打ち分けがローマ字かなとして読んだ所) を、AI の清書や変換が英字に書き替えた候補を 1 番目にしない
//  (設定「かなで打った所を英字に変えた候補を自動で選ぶ」がオフのとき。既定オフ)。書き替えた候補は一覧の後ろに残す。
//  書き替えの見分けは候補の表記と読み: 表記の英字 (大文字小文字は見ない) が読みの中の英字と違えば書き替え。
//  英字の打ち分けで英字に決まった所 (表の英単語・打った英字) と打ちかけのローマ字 (けいさn の n) は読みの中でも英字なので、書き替えとみない
//

import KanaKanjiConverterModule

public enum HaniWordKanaLatin {
    /// 半角の英字だけを小文字で並べた物
    static func latinLetters(_ text: String) -> String {
        String(text.filter { $0.isASCII && $0.isLetter }).lowercased()
    }

    /// 候補の表記に英字があり、それが読みの中の英字 (英字に決まった所・打ちかけのローマ字) と違うか (かなで打った所を英字に書き替えた候補か)
    public static func rewritesKanaToLatin(_ candidate: Candidate) -> Bool {
        let letters = Self.latinLetters(candidate.text)
        return !letters.isEmpty && letters != Self.latinLetters(HaniWordCandidates.reading(of: candidate))
    }

    /// 1 番目がかなで打った所を英字に書き替えた候補なら、書き替えていない最初の候補 (読みが打った読みとちょうど同じ物を先に探す) を 1 番目に上げる。
    /// 書き替えていない候補が無ければそのまま
    public static func keepingRewritesOutOfFirst(_ candidates: [Candidate], composing: ComposingText) -> [Candidate] {
        guard let first = candidates.first, Self.rewritesKanaToLatin(first) else {
            return candidates
        }
        let target = HaniWordCandidates.katakana(composing.convertTarget)
        let exact = candidates.firstIndex { !Self.rewritesKanaToLatin($0) && HaniWordCandidates.reading(of: $0) == target }
        guard let index = exact ?? candidates.firstIndex(where: { !Self.rewritesKanaToLatin($0) }) else {
            return candidates
        }
        var result = candidates
        let moved = result.remove(at: index)
        result.insert(moved, at: 0)
        return result
    }
}
