//
//  HaniWordCaseAlternate.swift
//  HaniWord: 英字の語の大文字小文字のもう一方の形 (表記直しの表の形と打ったままの小文字の形の、一覧の頭でない方) を、
//  候補の一覧の 2 番目 (2 番目がほかの決まりで置いた候補なら 3 番目) に出す。Windows 版の composition.rs の
//  latin_word_at・case_alternate_for・place_case_alternate (c6dcf49) と同じ決まり。1 番目は替えない
//

public enum HaniWordCaseAlternate {
    /// 英字の語 word が、text の中で前後に英字の付かない 1 語として出る最初の位置 (字の位置)。前後の数字は語の外 (数字のすぐ後ろの語も探す)
    public static func latinWordAt(_ text: String, _ word: String) -> String.Index? {
        guard !word.isEmpty else {
            return nil
        }
        var searchStart = text.startIndex
        while let range = text.range(of: word, range: searchStart ..< text.endIndex) {
            let before = range.lowerBound > text.startIndex ? text[text.index(before: range.lowerBound)] : nil
            let after = range.upperBound < text.endIndex ? text[range.upperBound] : nil
            let letter: (Character?) -> Bool = { c in c.map { $0.isASCII && $0.isLetter } ?? false }
            if !letter(before) && !letter(after) {
                return range.lowerBound
            }
            searchStart = text.index(after: range.lowerBound)
        }
        return nil
    }

    /// 一覧の頭の候補 head の中の入れた英字の語 (alternates の前から) を、もう一方の形にした表記。
    /// 頭に入れた形が無い (英字の語を変換が替えた・文節が違う) なら nil。頭の中のいちばん前の 1 語だけ
    public static func alternateText(head: String, alternates: [HaniWordAutoEnglish.CaseAlternate]) -> (text: String, shown: String, other: String)? {
        for alternate in alternates {
            guard let at = Self.latinWordAt(head, alternate.shown) else {
                continue
            }
            let end = head.index(at, offsetBy: alternate.shown.count)
            let variant = String(head[..<at]) + alternate.other + String(head[end...])
            if variant != head {
                return (variant, alternate.shown, alternate.other)
            }
        }
        return nil
    }

    /// もう一方の形を一覧の 2 番目 (keepSecond なら 3 番目) に置く。もう 3 番以内にあれば動かさない。1 番目は替えない。
    /// sameText は候補の表記どうしが同じか (Candidate なら text)
    public static func placing<T>(_ candidates: [T], alternate: T, keepSecond: Bool, text: (T) -> String) -> [T] {
        let target = text(alternate)
        if let index = candidates.firstIndex(where: { text($0) == target }), index <= 2 {
            return candidates
        }
        var result = candidates.filter { text($0) != target }
        let at = keepSecond ? 2 : 1
        result.insert(alternate, at: min(at, result.count))
        return result
    }
}
