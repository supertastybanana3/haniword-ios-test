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

    /// 1 番目がかなで打った所を英字に書き替えた候補なら、書き替えていない候補を 1 番目に上げる。上げる候補は、読みが打った読みとちょうど同じ
    /// (終わりの打ちかけの n は ン と同じとみる。けいさn の 計算) で
    /// 読みのかなのままでない物 (アイフォンを買った)、読みがちょうど同じ物 (ゲーム)、書き替えていない最初の物、の順に探す。
    /// 書き替えた候補は一覧の後ろに残す。書き替えていない候補が無ければそのまま
    public static func keepingRewritesOutOfFirst(_ candidates: [Candidate], composing: ComposingText) -> [Candidate] {
        let reading = composing.convertTarget
        guard let first = candidates.first, Self.rewritesKanaToLatin(first, reading: reading) else {
            return candidates
        }
        let target = HaniWordCandidates.katakana(reading)
        let targets: Set<String> = target.hasSuffix("n") ? [target, String(target.dropLast()) + "ン"] : [target]
        let kept = { (candidate: Candidate) in !Self.rewritesKanaToLatin(candidate, reading: reading) }
        let exact = { (candidate: Candidate) in kept(candidate) && targets.contains(HaniWordCandidates.reading(of: candidate)) }
        let converted = candidates.firstIndex { exact($0) && $0.text != target && $0.text != reading }
        guard let index = converted ?? candidates.firstIndex(where: exact) ?? candidates.firstIndex(where: kept) else {
            return candidates
        }
        var result = candidates
        let moved = result.remove(at: index)
        result.insert(moved, at: 0)
        return result
    }
}
