//
//  HaniWordKanaLatin.swift
//  HaniWord: かなで打った所 (英字の打ち分けがローマ字かなとして読んだ所) を、AI の清書や変換が英字に書き替えた候補を 1 番目にしない
//  (設定「かなで打った所を英字にする」がオフのとき。既定オフ)。書き替えた候補は一覧の後ろに残す。
//  書き替えの見分けは Windows 版の変換サーバーの latinMatchesReading と同じ決まり:
//  (a) 小文字を含む 3 字以上の英字 (game・push・iPhone) で、読みの中の英字 (打った英字・打ちかけのローマ字) に無い物
//  (b) 小文字を含む 2 字までの英字で、ローマ字として読むと読みの中のかなになる物 (in・on・go)
//  (c) 3 字以上の英字で、ローマ字として読むと読みの中のかなになる物 (読みをローマ字にしただけの大文字。TSUBAKI)。
//  大文字の字の名前の略語 (T・X・NHK・OK・DVD・PC) と単位 (cm・kg) は書き替えとみない (Tシャツ・X線・5cm は今どおり)
//

import KanaKanjiConverterModule

public enum HaniWordKanaLatin {
    /// 半角の英字の続き
    static func latinRuns(_ text: String) -> [String] {
        var runs: [String] = []
        var current = ""
        for c in text {
            if c.isASCII && c.isLetter {
                current.append(c)
            } else if !current.isEmpty {
                runs.append(current)
                current = ""
            }
        }
        if !current.isEmpty {
            runs.append(current)
        }
        return runs
    }

    /// 英字の続き run をローマ字かなとして読んだ かな
    private static func romajiKana(_ run: String) -> String {
        var romaji = ComposingText()
        romaji.insertAtCursorPosition(run.lowercased(), inputStyle: .roman2kana)
        return romaji.convertTarget
    }

    /// 候補の表記 text の英字が、読み reading (入力中の字。かなと、打った英字・打ちかけのローマ字) から来た物か
    /// (Windows 版の変換サーバーの latinMatchesReading と同じ決まり)。false なら、かなで打った所を英字に書き替えた候補
    public static func latinMatchesReading(_ text: String, reading: String) -> Bool {
        let runs = Self.latinRuns(text)
        guard !runs.isEmpty else {
            return true
        }
        let typed = Set(Self.latinRuns(reading).map { $0.lowercased() })
        let hiragana = { (kana: String) in kana.unicodeScalars.allSatisfy { (0x3041 ... 0x309F).contains($0.value) } }
        // (a) 小文字を含む 3 字以上の英字で、読みの中の英字に無い物
        for run in runs where run.count >= 3 && run.contains(where: \.isLowercase) && !typed.contains(run.lowercased()) {
            return false
        }
        // (b) 小文字を含む 2 字までの英字で、ローマ字として読むと読みの中のかなになる物 (いん → in・おん → on・ご → go)
        for run in runs where run.count <= 2 && run.contains(where: \.isLowercase) && !typed.contains(run.lowercased()) {
            var kana = Self.romajiKana(run)
            if kana.hasSuffix("n") {
                kana = String(kana.dropLast()) + "ん"
            }
            if !kana.isEmpty && hiragana(kana) && reading.contains(kana) {
                return false
            }
        }
        // (c) 3 字以上の英字で、ローマ字として読むと読みの中のかなになる物 (つばき → TSUBAKI)。略語 (NHK・DVD) は残る
        for run in runs where run.count >= 3 && !typed.contains(run.lowercased()) {
            let kana = Self.romajiKana(run)
            if kana.unicodeScalars.allSatisfy({ (0x3041 ... 0x309F).contains($0.value) || $0.value == 0x30FC }) && reading.contains(kana) {
                return false
            }
        }
        return true
    }

    /// かなで打った所を英字に書き替えた候補か (reading は入力中の字)
    public static func rewritesKanaToLatin(_ candidate: Candidate, reading: String) -> Bool {
        !Self.latinMatchesReading(candidate.text, reading: reading)
    }

    /// 半角カナを含むか
    static func hasHalfwidthKana(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0xFF61 ... 0xFF9F).contains($0.value) }
    }

    /// 全角の英字を半角に、英字を小文字にした物 (読みのかなのままの候補の見分け用)
    static func folded(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.map { scalar in
            (0xFF21 ... 0xFF3A).contains(scalar.value) || (0xFF41 ... 0xFF5A).contains(scalar.value) ? Unicode.Scalar(scalar.value - 0xFEE0) ?? scalar : scalar
        })).lowercased()
    }

    /// 1 番目がかなで打った所を英字に書き替えた候補なら、書き替えていない候補を 1 番目に上げる。上げる候補は次の順に探す (同じ順なら一覧の前の物):
    /// 読みが打った読みとちょうど同じ (終わりの打ちかけの n は ン と同じとみる。けいさn の 計算) で、読みのかなのまま (ひらがな・カタカナ・半角カナ。
    /// 英字の大文字小文字と全角半角は見ない) でない物 (アイフォンを買った)、読みがちょうど同じで半角カナでない物 (ゲーム)、半角カナでない物、残り。
    /// 書き替えた候補は一覧の後ろに残す。書き替えていない候補が無ければそのまま。
    /// 一覧に 1 つ目の順の候補 (変換した全文) が無ければ、fallback (AI の清書のときは辞書だけの変換の一覧) の 1 つ目の順の候補を 1 番目に入れる
    /// (AI の一覧は全文が少なく、読みのかなのままの全文 (アイフォンヲカッタ) を 1 番目にしないため)
    public static func keepingRewritesOutOfFirst(_ candidates: [Candidate], composing: ComposingText, fallback: [Candidate] = []) -> [Candidate] {
        let reading = composing.convertTarget
        guard let first = candidates.first, Self.rewritesKanaToLatin(first, reading: reading) else {
            return candidates
        }
        let target = HaniWordCandidates.katakana(reading)
        let targets: Set<String> = target.hasSuffix("n") ? [target, String(target.dropLast()) + "ン"] : [target]
        let literals: Set<String> = [Self.folded(target), Self.folded(reading)]
        let rank = { (candidate: Candidate) -> Int? in
            guard !Self.rewritesKanaToLatin(candidate, reading: reading) else {
                return nil
            }
            let halfwidth = Self.hasHalfwidthKana(candidate.text)
            let exact = targets.contains(HaniWordCandidates.reading(of: candidate))
            if exact && !halfwidth && !literals.contains(Self.folded(candidate.text)) {
                return 0
            }
            if exact && !halfwidth {
                return 1
            }
            return halfwidth ? 3 : 2
        }
        let ranked = candidates.indices.compactMap { index in rank(candidates[index]).map { (index: index, rank: $0) } }
        let best = ranked.min(by: { ($0.rank, $0.index) < ($1.rank, $1.index) })
        if best?.rank != 0, let converted = fallback.first(where: { rank($0) == 0 }) {
            var result = candidates.filter { $0.text != converted.text }
            result.insert(converted, at: 0)
            return result
        }
        guard let best else {
            return candidates
        }
        var result = candidates
        let moved = result.remove(at: best.index)
        result.insert(moved, at: 0)
        return result
    }
}
