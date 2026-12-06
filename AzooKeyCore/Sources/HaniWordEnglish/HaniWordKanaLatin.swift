//
//  HaniWordKanaLatin.swift
//  HaniWord: かなで打った所 (英字の打ち分けがローマ字かなとして読んだ所) を、AI の清書や変換が英字に書き替えた候補を 1 番目にしない
//  (設定「かなで打った所を英字に変えた候補を自動で選ぶ」がオフのとき。既定オフ)。書き替えた候補は一覧の後ろに残す。
//  英字の打ち分けで英字に決まった所 (表の英単語・打った英字。入力中の字の そのまま入れた 英字) と大文字小文字だけ違う英字は書き替えとみない
//

import KanaKanjiConverterModule

public enum HaniWordKanaLatin {
    /// 入力中の字のうち、そのまま入れた英字 (英字の打ち分けで英字に決まった所) を小文字で並べた物
    public static func directLatin(_ composing: ComposingText) -> String {
        String(composing.input.compactMap { element -> Character? in
            guard element.inputStyle == .direct, case let .character(c) = element.piece, c.isASCII, c.isLetter else {
                return nil
            }
            return Character(c.lowercased())
        })
    }

    /// 候補の英字が、英字に決まった所の英字と違うか (かなで打った所を英字に書き替えた候補か)
    public static func rewritesKanaToLatin(_ candidate: Candidate, directLatin: String) -> Bool {
        String(candidate.text.filter { $0.isASCII && $0.isLetter }).lowercased() != directLatin
    }

    /// 1 番目がかなで打った所を英字に書き替えた候補なら、書き替えていない最初の候補 (読みが打った読みとちょうど同じ物を先に探す) を 1 番目に上げる。
    /// 書き替えていない候補が無ければそのまま
    public static func keepingRewritesOutOfFirst(_ candidates: [Candidate], composing: ComposingText) -> [Candidate] {
        let direct = Self.directLatin(composing)
        guard let first = candidates.first, Self.rewritesKanaToLatin(first, directLatin: direct) else {
            return candidates
        }
        let target = HaniWordCandidates.katakana(composing.convertTarget)
        let exact = candidates.firstIndex { !Self.rewritesKanaToLatin($0, directLatin: direct) && HaniWordCandidates.reading(of: $0) == target }
        guard let index = exact ?? candidates.firstIndex(where: { !Self.rewritesKanaToLatin($0, directLatin: direct) }) else {
            return candidates
        }
        var result = candidates
        let moved = result.remove(at: index)
        result.insert(moved, at: 0)
        return result
    }
}
