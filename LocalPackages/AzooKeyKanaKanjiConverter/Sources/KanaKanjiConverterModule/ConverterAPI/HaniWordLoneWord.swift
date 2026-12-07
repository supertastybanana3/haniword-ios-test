//
//  HaniWordLoneWord.swift
//  HaniWord (2026-12-06、試し): 1 語だけ (と、その後ろの助詞・助動詞だけ) の入力の候補の比べ直し。
//  変換の値は 文頭 → 頭の語 のつながりの値を含む。この値は「文が名詞で始まりやすい」という文の統計で、名詞 (一般) は −1 前後、
//  動詞・形容詞の言い切りの形は −5〜−7 になる。1 語だけの入力は文ではないので、語の値が 3〜5 高い動詞 (書く・減る・曇り) が、
//  同じ読みの名詞の項目 (各・ヘル・曇) に負けていた (単漢字・送り仮名のない形・カタカナの切れ端が 1 番目に出る)。
//  入力の全体を覆う「1 語 (＋助詞・助動詞)」の候補どうしは、文頭のつながりの値を引いて比べ、いちばん高いものを 1 番目に置く。
//  2 語以上の内容語の並び (文) が 1 番目のときは何もしない。文末のつながりの値は引かない (連用形・語幹のように言い切れない形を下げる文法の値なので)
//

import Foundation
import SwiftUtils

public enum HaniWordLoneWord {
    /// 比べ直すか (試験で前後を比べるため)
    nonisolated(unsafe) public static var enabled = false
    /// 1 番目を替えるのに要る値の差
    nonisolated(unsafe) public static var margin: PValue = 0.5
    /// 助詞・助動詞の品詞の番号 (azooKey の penaltyRatio と同じ範囲)
    static func isFunction(_ cid: Int) -> Bool {
        147 ... 554 ~= cid
    }
}

extension KanaKanjiConverter {
    /// 候補が、入力の全体 (ruby、カタカナ) を覆う「1 語 (＋助詞・助動詞だけ)」か
    private func haniwordIsLoneWord(_ candidate: Candidate, ruby: String) -> Bool {
        guard let first = candidate.data.first, !first.ruby.isEmpty, !HaniWordLoneWord.isFunction(first.lcid),
              candidate.data.map(\.ruby).joined() == ruby else {
            return false
        }
        return candidate.data.dropFirst().allSatisfy { HaniWordLoneWord.isFunction($0.lcid) }
    }

    /// 文頭 → 頭の語 のつながりの値
    public func haniwordHeadConnection(_ candidate: Candidate) -> PValue {
        guard let first = candidate.data.first else {
            return 0
        }
        return self.haniwordConnectionValue(CIDData.BOS.cid, first.lcid)
    }

    /// 文頭のつながりを入れない道の値: 語の値と、となりどうし・文末とのつながりの値の和。
    /// 候補の value は作られ方で文頭・文末のつながりを含むものと含まないものがあるので、語の並びから数え直す
    public func haniwordHeadlessValue(_ candidate: Candidate) -> PValue {
        var value: PValue = 0
        var previous: Int? = nil
        for element in candidate.data {
            if let previous {
                value += self.haniwordConnectionValue(previous, element.lcid)
            }
            value += element.value()
            previous = element.rcid
        }
        if let previous {
            value += self.haniwordConnectionValue(previous, CIDData.EOS.cid)
        }
        return value
    }

    /// 1 番目の候補が「1 語 (＋助詞・助動詞)」のとき、同じ切れ目 (語ごとの読みが同じ) で後ろの語も同じ候補どうし = 頭の語だけが違う同音語を、
    /// 文頭のつながりを入れない値で比べ、1 番目より margin 以上高いものがあれば、いちばん高いものを 1 番目に置く (ほかの順は変えない)。
    /// 読みから作った形 (カタカナ・半角カタカナの丸ごと) や切れ目の違う候補とは比べない (値の付け方が違うので)
    public func haniwordRerankingLoneWord(_ candidates: [Candidate], reading: String) -> [Candidate] {
        guard HaniWordLoneWord.enabled, candidates.count > 1 else {
            return candidates
        }
        let ruby = reading.toKatakana()
        let top = candidates[0]
        guard self.haniwordIsLoneWord(top, ruby: ruby) else {
            return candidates
        }
        let topRubies = top.data.map(\.ruby)
        let topTail = top.data.dropFirst().map(\.word)
        var bestIndex = 0
        var bestValue = self.haniwordHeadlessValue(top) + HaniWordLoneWord.margin
        for (index, candidate) in candidates.enumerated().dropFirst()
        where candidate.data.map(\.ruby) == topRubies && candidate.data.dropFirst().map(\.word) == topTail && !HaniWordLoneWord.isFunction(candidate.data[0].lcid) {
            let value = self.haniwordHeadlessValue(candidate)
            if value > bestValue {
                bestValue = value
                bestIndex = index
            }
        }
        guard bestIndex != 0 else {
            return candidates
        }
        var result = candidates
        let moved = result.remove(at: bestIndex)
        result.insert(moved, at: 0)
        return result
    }
}
