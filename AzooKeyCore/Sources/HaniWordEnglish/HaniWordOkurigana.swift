//
//  HaniWordOkurigana.swift
//  HaniWord: 送り仮名の付け方 (内閣告示) の本則の形を、送り仮名を省いた許容の形より前に出す (祭 → 祭り・終 → 終わり など)。
//  辞書の語の単位で替える。表を正にし、同じ読み・同じ品詞の本則の形が辞書に無いとき (iPad の辞書は版が違う) も、許容の形の語の品詞・値・読みのまま
//  表記だけを本則の形にする。許容の形の語が独り立ちしている所だけ
//  (入力全体がその語、またはあとが助詞か入力の終わりで前が名詞でない。〜宛・問1・「取」 のような所は替えない)。
//  学習した語・登録した語は替えない。許容の形は候補の一覧のすぐ後ろに残す
//

import Foundation
import KanaKanjiConverterModule

public enum HaniWordOkurigana {
    /// "読み (カタカナ)\t許容の形" → 本則の形
    public static let pairs: [String: String] = {
        #if HANIWORD_TABLES_FROM_ENV
        let directory = ProcessInfo.processInfo.environment["HANIWORD_TABLES"].map { URL(fileURLWithPath: $0) }
        #else
        let directory = Bundle.module.url(forResource: "Tables", withExtension: nil)
        #endif
        guard let url = directory?.appendingPathComponent("okurigana_honsoku.tsv"), let text = try? String(contentsOf: url, encoding: .utf8) else {
            return [:]
        }
        return Self.parse(text)
    }()

    /// 表を読む。読みはひらがなかカタカナ。許容の形と本則の形が同じ行・本則の形が許容の形で始まらない行は捨てる
    public static func parse(_ text: String) -> [String: String] {
        var pairs: [String: String] = [:]
        for line in text.split(separator: "\n") where !line.hasPrefix("#") {
            let columns = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard columns.count == 3, !columns[0].isEmpty, !columns[1].isEmpty, columns[2] != columns[1], columns[2].hasPrefix(columns[1]) else {
                continue
            }
            pairs[HaniWordCandidates.katakana(columns[0]) + "\t" + columns[1]] = columns[2]
        }
        return pairs
    }

    /// 名詞の品詞 (IPADIC の left-id の 名詞 の並び)
    static func isNoun(_ cid: Int) -> Bool {
        (1283 ... 1314).contains(cid)
    }

    /// 助詞の品詞 (IPADIC の left-id の 助詞 の並び)
    static func isParticle(_ cid: Int) -> Bool {
        (147 ... 368).contains(cid)
    }

    /// 語の並びのうち、独り立ちの許容の形を本則の形に替えた並び (替える所が無ければ nil)。
    /// data は入力全体を覆う候補の語の並び。lookup は (読み, 本則の形, 左, 右) → 同じ読み・同じ品詞の辞書の語 (あれば意味の番号をそれに。無くても替える)
    public static func preferring(_ data: [DicdataElement], pairs: [String: String] = pairs,
                                  lookup: (_ ruby: String, _ word: String, _ lcid: Int, _ rcid: Int) -> DicdataElement?) -> [DicdataElement]? {
        var out = data
        var changed = false
        for i in data.indices {
            let e = data[i]
            guard let standard = pairs[e.ruby + "\t" + e.word],
                  !e.metadata.contains(.isLearned), !e.metadata.contains(.isUserRegistered) else {
                continue
            }
            // 独り立ち: あとが助詞か入力の終わり、かつ前が名詞でない (〜宛 のような接尾の使い方は替えない)
            let nextOK = i == data.count - 1 || Self.isParticle(data[i + 1].lcid)
            let previousOK = i == 0 || !Self.isNoun(data[i - 1].rcid)
            guard nextOK, previousOK else {
                continue
            }
            let found = lookup(e.ruby, standard, e.lcid, e.rcid).flatMap { $0.word == standard && $0.ruby == e.ruby && $0.lcid == e.lcid && $0.rcid == e.rcid ? $0 : nil }
            out[i] = DicdataElement(word: standard, ruby: e.ruby, lcid: e.lcid, rcid: e.rcid, mid: found?.mid ?? e.mid, value: e.value())
            changed = true
        }
        return changed ? out : nil
    }

    /// 候補の一覧の頭 limit 個のうち、読み reading (カタカナ) 全体を覆う候補を本則の形に替え、元の (許容の形の) 候補はすぐ後ろに残す
    public static func reordering(_ candidates: [Candidate], reading: String, limit: Int = 5, pairs: [String: String] = pairs,
                                  lookup: (_ ruby: String, _ word: String, _ lcid: Int, _ rcid: Int) -> DicdataElement?) -> [Candidate] {
        guard !pairs.isEmpty else {
            return candidates
        }
        var out: [Candidate] = []
        var seen = Set<String>()
        for (index, candidate) in candidates.enumerated() {
            if index < limit, HaniWordCandidates.reading(of: candidate) == reading,
               candidate.data.contains(where: { pairs[$0.ruby + "\t" + $0.word] != nil }),
               let data = Self.preferring(candidate.data, pairs: pairs, lookup: lookup) {
                let text = data.map(\.word).joined()
                if seen.insert(text).inserted {
                    var replaced = candidate
                    replaced.text = text
                    replaced.data = data
                    out.append(replaced)
                }
            }
            if seen.insert(candidate.text).inserted {
                out.append(candidate)
            }
        }
        return out
    }
}
