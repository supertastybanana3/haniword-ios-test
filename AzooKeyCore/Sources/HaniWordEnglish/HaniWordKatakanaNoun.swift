//
//  HaniWordKatakanaNoun.swift
//  HaniWord: AI の清書の一覧に、名詞の並びをまるごとカタカナの 1 語にした全文を 1 つ足す。
//  辞書に無いカタカナの名前 (生き物の和名など) は、1 番が漢字の継ぎはぎになり、一覧には途中までカタカナの全文しか無かった。
//  途中までカタカナの全文が一覧にあることを手がかりに、同じ名詞の並びの終わりまでカタカナにする。1 番は替えない
//

import Foundation
import KanaKanjiConverterModule

public enum HaniWordKatakanaNoun {
    /// 手がかりにするカタカナの長さ (読みの字数)。3 だと、ふつうの文 798 行のうち 7 行に余計な全文が入った (4 では 0 行。2026-12-30 の数え)
    public static let minimumCue = 4
    /// カタカナの 1 語にする読みの長さ
    public static let minimumLength = 5
    /// 入れる語の品詞 (名詞・一般)。選べば 1 語として覚える
    static let cid = 1285

    static func isKatakana(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.allSatisfy { (0x30A1...0x30FA).contains($0.value) || $0.value == 0x30FC }
    }

    /// 名詞の並びがそこで終わる語か (品詞は IPADIC の left-id.def の並び): 記号・助詞・助動詞
    static func endsNoun(_ element: DicdataElement) -> Bool {
        element.lcid < 11 || (147...554).contains(element.lcid)
    }

    /// 名詞か (接尾・数・非自立・固有名詞も)
    static func isNoun(_ element: DicdataElement) -> Bool {
        element.lcid >= 1283
    }

    /// 1 番の語の並び best の、読みの start 字目 (語の切れ目) から始まる名詞の並びを、カタカナの 1 語にした並び。
    /// 名詞の並びは、手がかりのカタカナが終わる cueEnd 字目を含む語か、その後ろに続く名詞の終わりまで。すぐ後ろが助詞・助動詞・記号か文の終わりのときだけ
    static func replacing(_ best: [DicdataElement], start: Int, cueEnd: Int) -> [DicdataElement]? {
        var position = 0
        var head: Int?
        var ruby = ""
        for (index, element) in best.enumerated() {
            if position == start {
                head = index
            }
            let end = position + element.ruby.count
            if let head {
                // 1 番がそこをもうカタカナか英字の語で書いていれば、辞書にある語なので触らない
                if position < cueEnd && (Self.isKatakana(element.word) || HaniWordDraftAlternatives.hasLatin(element.word)) {
                    return nil
                }
                if position >= cueEnd && !Self.isNoun(element) {
                    return nil
                }
                ruby += element.ruby
                let next = index + 1 < best.count ? best[index + 1] : nil
                if end >= cueEnd, Self.isNoun(element), next.map(Self.endsNoun) ?? true {
                    guard ruby.count >= Self.minimumLength, Self.isKatakana(ruby) else {
                        return nil
                    }
                    let replaced = best[head...index]
                    let word = DicdataElement(word: ruby, ruby: ruby, lcid: Self.cid, rcid: Self.cid, mid: element.mid, value: replaced.map { $0.value() }.reduce(0, +))
                    return Array(best[..<head]) + [word] + Array(best[(index + 1)...])
                }
            }
            position = end
        }
        return nil
    }

    /// candidates (AI の清書の一覧) の頭に並ぶ全文から手がかりを探し、その全文のすぐ前に足した一覧
    public static func inserting(_ candidates: [Candidate], reading: String) -> [Candidate] {
        let target = HaniWordCandidates.katakana(reading)
        guard let best = candidates.first, HaniWordDraftAlternatives.isWholeSentence(best, target: target) else {
            return candidates
        }
        for (index, candidate) in candidates.enumerated().dropFirst() {
            guard HaniWordDraftAlternatives.isWholeSentence(candidate, target: target) else {
                break
            }
            var position = 0
            var cueStart: Int?
            // 続いたカタカナの語を 1 つの手がかりにまとめる (終わりに番兵を 1 つ足す)
            for element in candidate.data.map({ Optional($0) }) + [nil] {
                if let element, Self.isKatakana(element.word) {
                    cueStart = cueStart ?? position
                } else if let start = cueStart {
                    cueStart = nil
                    if position - start >= Self.minimumCue, let data = Self.replacing(best.data, start: start, cueEnd: position) {
                        let text = data.map(\.word).joined()
                        guard !candidates.prefix(index + 1).contains(where: { $0.text == text }) else {
                            return candidates
                        }
                        let made = Candidate(text: text, value: candidate.value, composingCount: best.composingCount, lastMid: data.last?.mid ?? best.lastMid, data: data)
                        return Array(candidates[..<index]) + [made] + candidates[index...].filter { $0.text != text }
                    }
                }
                position += element?.ruby.count ?? 0
            }
        }
        return candidates
    }
}
