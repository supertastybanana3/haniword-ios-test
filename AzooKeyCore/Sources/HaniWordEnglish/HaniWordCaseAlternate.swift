//
//  HaniWordCaseAlternate.swift
//  HaniWord: 英字の語の大文字小文字のもう一方の形 (表記直しの表の形と打ったままの小文字の形の、一覧の頭でない方) を、
//  語だけの候補 (語が入力の頭なら語だけ、途中なら頭から語まで。語より前は 1 番の表記) にして、同音語の全文のすぐ後ろに出す
//  (同音語の全文が無ければ 2 番目)。全文の形のもう一方は出さない (大文字小文字の両方の全文が混ざって日本語の候補を選びにくくなるため)。
//  1 番目は替えない
//

import KanaKanjiConverterModule

public enum HaniWordCaseAlternate {
    /// 1 番の語の並び data の頭から、入れた英字の語 (alternates の前から。続いた要素の表記をつなぐとちょうどその語になり、前後に英字の付かない所。
    /// 変換器は英字を 1 字ずつの要素にする) までを、その語をもう一方の形にして並べた物 (語だけの候補の元。語が入力の頭なら語だけ)。
    /// 数字のすぐ後ろの語は、数字を除いた語でも探す。1 番の表記が語の並びのとおりでない・入れた形の語が無いなら nil
    public static func wordOnly(data: [DicdataElement], text: String, alternates: [HaniWordAutoEnglish.CaseAlternate]) -> [DicdataElement]? {
        let words = data.map(\.word)
        let joined = Array(words.joined())
        guard String(joined) == text else {
            return nil
        }
        let letter = { (index: Int) in joined.indices.contains(index) && joined[index].isASCII && joined[index].isLetter }
        for alternate in alternates {
            let digits = alternate.shown.prefix { $0.isASCII && $0.isNumber }.count
            let forms = [(alternate.shown, alternate.other), (String(alternate.shown.dropFirst(digits)), String(alternate.other.dropFirst(digits)))]
            for (shown, other) in forms where !shown.isEmpty && shown != other && shown.count == other.count {
                var start = 0
                for first in words.indices {
                    defer { start += words[first].count }
                    guard !letter(start - 1) else {
                        continue
                    }
                    var covered = ""
                    for last in first ..< words.count {
                        covered += words[last]
                        guard covered.count < shown.count else {
                            if covered == shown && !letter(start + shown.count) {
                                var prefix = Array(data[...last])
                                var offset = 0
                                for index in first ... last {
                                    let count = words[index].count
                                    prefix[index].word = String(Array(other)[offset ..< offset + count])
                                    offset += count
                                }
                                return prefix
                            }
                            break
                        }
                    }
                }
            }
        }
        return nil
    }

    /// 語だけの候補を置く所: 1 番の後ろの同音語の全文 (表記が homophones にある物。前から 6 つまでを見る) のうち最後の物のすぐ後ろ。
    /// 無ければ 2 番目。keepSecond (2 番目にほかの決まりで AI の変換・「直」を置いた) なら 3 番目より前にしない
    public static func slot<T>(_ candidates: [T], homophones: Set<String>, keepSecond: Bool, text: (T) -> String) -> Int {
        var at = 1
        for (index, candidate) in candidates.prefix(6).enumerated() where index > 0 && homophones.contains(text(candidate)) {
            at = index + 1
        }
        return keepSecond ? max(at, 2) : at
    }

    /// もう一方の形 (語だけの候補) を slot の所に置く。もうそこより前にあれば動かさない。1 番目は替えない
    public static func placing<T>(_ candidates: [T], alternate: T, homophones: Set<String>, keepSecond: Bool, text: (T) -> String) -> [T] {
        let target = text(alternate)
        let at = Self.slot(candidates, homophones: homophones, keepSecond: keepSecond, text: text)
        if let index = candidates.firstIndex(where: { text($0) == target }), index <= at {
            return candidates
        }
        var result = candidates.filter { text($0) != target }
        result.insert(alternate, at: min(at, result.count))
        return result
    }
}
