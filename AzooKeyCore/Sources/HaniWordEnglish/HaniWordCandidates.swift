//
//  HaniWordCandidates.swift
//  HaniWord: 候補の並べ方。打った読みとちょうど同じ読みの候補を 1 番目に (変換器の 1 番目が、AI の誤り直しや予測で読みの違う候補のとき)。
//  純正の iPad も、打ちかけの子音が無いときの 1 番目は「打った読み全体」の変換 (probe/ipad/report_1203.md の観察)
//

import Foundation
import KanaKanjiConverterModule

public enum HaniWordCandidates {
    /// 読みの形 (ひらがなをカタカナに。候補の読み (ruby) と比べる)
    public static func katakana(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.map { scalar in
            (0x3041...0x3096).contains(scalar.value) ? Unicode.Scalar(scalar.value + 0x60) ?? scalar : scalar
        }))
    }

    /// 候補の読み (カタカナ)
    public static func reading(of candidate: Candidate) -> String {
        candidate.data.map(\.ruby).joined()
    }

    /// 英字の語のすぐ後ろから打ち始めた かな (英字の語を確定してから かな を新しく打つ形) を、文頭からでなく 名詞・一般 (1285) の右からつなぐ。
    /// 1285 は、Windows 版が英字とかなを 1 つの読みで変換するとき英字 1 字ずつに当てる品詞と同じ。
    /// 左の字 (確定済みの字) の最後が半角の英字 (A–Z・a–z) のときだけ。全角の英字・空白・改行・数字・かな・漢字・記号の後ろと文の頭は nil (今までどおり文頭から)
    public static func leftContextRcid(leftText: String) -> Int? {
        guard let last = leftText.last, last.isASCII, last.isLetter else {
            return nil
        }
        return CIDData.一般名詞.cid
    }

    /// 打った読み (reading) とちょうど同じ読みの最初の候補 (顔文字を交ぜた候補は飛ばす。ライブ変換・AI の変換の 1 つ目・仮表示に出さない)
    public static func firstExactReading(_ candidates: [Candidate], reading: String) -> Candidate? {
        let target = Self.katakana(reading)
        return candidates.first { Self.reading(of: $0) == target && !HaniWordKaomoji.containsKaomoji($0) }
    }

    /// 予測 (読みが打った読みより長く、打った読みで始まる候補。読みの続きを補う候補) を、頭の文節の別の候補 (読みが打った読みの頭の一部の候補) の
    /// heads 個目のすぐ後ろへ回す。頭の候補が heads 個無ければ最後の頭の候補の後ろ、1 つも無ければ一覧の終わり。1 番目は動かさず、ほかの並びはそのまま
    /// (全文の候補・頭の候補の順は替わらず、前へ詰まるだけ)。2026-12-06 の数え (書き出しの並べ直し、決まり 23 の Q1): 1 番を外した文の操作の平均が
    /// iPad 横で 2.39 → 2.24 (辞書だけ)・2.63 → 2.47 (AI あり)、1 回で済む文は減らない
    public static func placingPredictionsAfterHeads(_ candidates: [Candidate], reading: String, heads: Int = 3) -> [Candidate] {
        guard candidates.count > 2 else {
            return candidates
        }
        let target = Self.katakana(reading)
        guard !target.isEmpty else {
            return candidates
        }
        let first = candidates[0]
        var predictions: [Candidate] = []
        var others: [Candidate] = []
        for candidate in candidates.dropFirst() {
            let ruby = Self.reading(of: candidate)
            if ruby.count > target.count && ruby.hasPrefix(target) {
                predictions.append(candidate)
            } else {
                others.append(candidate)
            }
        }
        guard !predictions.isEmpty else {
            return candidates
        }
        let headPositions = others.indices.filter { index in
            let ruby = Self.reading(of: others[index])
            return !ruby.isEmpty && ruby.count < target.count && target.hasPrefix(ruby)
        }
        let cut = headPositions.count >= heads ? headPositions[heads - 1] + 1 : (headPositions.last.map { $0 + 1 } ?? others.count)
        return [first] + Array(others[..<cut]) + predictions + Array(others[cut...])
    }

    /// 半角カナの全文 (読みが打った読み全体に合い、表記に半角カナ ｦ〜ﾟ を含む候補) を、順を保って一覧の一番後ろへ (顔文字より後ろ)。
    /// 1 番目は動かさない。全角カタカナ・ひらがなの全文の場所は替えない (2026-12-06 の決め: 半角カナは一番後ろでいい)
    public static func movingHalfwidthKanaToEnd(_ candidates: [Candidate], reading: String) -> [Candidate] {
        guard candidates.count > 2 else {
            return candidates
        }
        let target = Self.katakana(reading)
        let isHalfwidthFull: (Candidate) -> Bool = { candidate in
            Self.reading(of: candidate) == target && candidate.text.unicodeScalars.contains { (0xFF66 ... 0xFF9F).contains($0.value) }
        }
        let rest = candidates.dropFirst()
        let halfwidth = rest.filter(isHalfwidthFull)
        guard !halfwidth.isEmpty else {
            return candidates
        }
        return [candidates[0]] + rest.filter { !isHalfwidthFull($0) } + halfwidth
    }

    /// 1 番目の候補の読みが打った読みと違えば (誤り直し・予測)、読みがちょうど同じ最初の候補を 1 番目に上げる。
    /// 上げた候補の前にあったものは 1 つずつ後ろへ (誤り直しの候補も 2 番目以降に残る)
    public static func preferExactReading(_ candidates: inout [Candidate], reading: String) {
        guard let first = candidates.first else {
            return
        }
        let target = Self.katakana(reading)
        guard Self.reading(of: first) != target,
              let index = candidates.firstIndex(where: { Self.reading(of: $0) == target && !HaniWordKaomoji.containsKaomoji($0) }) else {
            return
        }
        let exact = candidates.remove(at: index)
        candidates.insert(exact, at: 0)
    }

    /// 1 番の候補が、キーボードで打って出せる記号 (symbols の字) だけの表記か、頭の語がそうである全文で、同じ読み全体の語の候補 (文字・数字を含み、
    /// 頭の語が記号でない全文) が一覧にあれば、その語の候補より前にある記号の候補を、頭の文節の候補の後ろへ下げる
    /// (頭の候補が 3 つ以上なら 3 つ目の後ろ、少なければ最後の頭の候補の後ろ、無ければ一覧の終わり。予測と同じ所)。
    /// 語の候補が無い読み (記号しか無い読み) と、打って出せない記号 (× ○ など) は替えない
    public static func demotingTypableSymbols(_ candidates: [Candidate], reading: String, symbols: Set<Character>, heads: Int = 3) -> [Candidate] {
        let isSymbolText = { (text: String) in !text.isEmpty && text.allSatisfy { symbols.contains($0) } }
        let symbolHeaded = { (candidate: Candidate) in
            isSymbolText(candidate.text) || (candidate.data.count > 1 && candidate.data.first.map { isSymbolText($0.word) } == true)
        }
        guard let first = candidates.first, symbolHeaded(first) else {
            return candidates
        }
        let target = Self.katakana(reading)
        guard let wordIndex = candidates.firstIndex(where: { candidate in
            Self.reading(of: candidate) == target && !symbolHeaded(candidate) && candidate.text.contains { $0.isLetter || $0.isNumber }
        }) else {
            return candidates
        }
        var moving: [Candidate] = []
        var rest: [Candidate] = []
        for (index, candidate) in candidates.enumerated() {
            if index < wordIndex && symbolHeaded(candidate) {
                moving.append(candidate)
            } else {
                rest.append(candidate)
            }
        }
        let headIndices = rest.indices.filter { index in
            let ruby = Self.reading(of: rest[index])
            return !ruby.isEmpty && ruby.count < target.count && target.hasPrefix(ruby)
        }
        let insertAt = headIndices.count >= heads ? headIndices[heads - 1] + 1 : (headIndices.last.map { $0 + 1 } ?? rest.count)
        rest.insert(contentsOf: moving, at: insertAt)
        return rest
    }
}

