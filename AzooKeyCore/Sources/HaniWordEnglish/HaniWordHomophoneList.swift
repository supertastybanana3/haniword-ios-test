//
//  HaniWordHomophoneList.swift
//  HaniWord: 全文の候補に、1 番の全文のうち同音語の取り合いがいちばん僅差の所 1 か所を、その所の同音語に替えた全文を 2 つまで足す
//  (Windows 版の homophone_list.swift と同じ決まり)。AI ありの一覧は全文が AI の 1 つだけになり、別の同音語の全文が一覧に出なかった。
//  同音語は辞書だけで引き、AI はもう 1 回回さない。1 番は替えない
//

import Foundation
import KanaKanjiConverterModule

public enum HaniWordHomophoneList {
    /// 足す線 (1 番の並びと替えた並びの、辞書の道の点の差がこれより大きい所には足さない)
    /// 2026-12-06 の数え (決まり 30・33、AI ありの一覧): 線 5 で off より ops395 良 5・悪 0、short300 良 4・悪 0
    public static let defaultMargin: Float = 5.0
    /// 辞書だけの一覧 (打つあいだ・AI を使わない設定) にもかけるか。辞書だけの一覧は格子の全文の候補が並ぶので、今は AI ありの一覧だけ
    public static let appliesToDictionaryOnly = false
    /// 替える所を「自立語＋すぐ後ろの付属語 (自立語でない語・かなだけの語) 2 つまで」のまとまりにし、その読みを 3 語までで覆う並びから同音語を取るか (案 Z)。
    /// AI が 自立語＋付属語 を辞書の道と違う切り方にしたとき (名詞＋動詞の接尾 して)、語だけを替えると連接が悪く線を越えた。
    /// true にすると語だけの形を使わず、いつもまとまりの形。既定は切り、fallsBackToSpans で 語だけの形のあとに まとまりの形 (数えた形 xzk5)
    public static let replacesSpans = false
    /// 語だけを替える形で同音語の全文が 1 つも出なかったときだけ、まとまりで替える形 (案 Z) を試すか (replacesSpans が切れているとき)。
    /// 語だけの形とまとまりの形は拾う文が違う (語だけの形は 自習の時間 の型、まとまりの形は 名詞＋動詞の接尾 の切り方の型)
    public static let fallsBackToSpans = true

    /// 同音語を探す自立語か (品詞は IPADIC の left-id.def の並び): 形容詞・自立 (11…52)・動詞・自立 (561…867)・副詞 (1281・1282)・
    /// 名詞のサ変接続・ナイ形容詞語幹・一般・形容動詞語幹・副詞可能 (1283・1284・1285・1287・1314)。固有名詞・数・接尾・代名詞・非自立・助詞・助動詞・記号は見ない
    public static func isContentWord(_ element: DicdataElement) -> Bool {
        let c = element.lcid
        return (11...52).contains(c) || (561...867).contains(c) || c == 1281 || c == 1282 || [1283, 1284, 1285, 1287, 1314].contains(c)
    }

    /// 替えの頭の語の読みが、元の自立語の読みとほぼ同じ所を覆うか (どちらかがもう一方の頭で、長さの差は 1 字まで)。
    /// 読みのごく一部しか覆わない替え (イ と イドウ の型) は数えない (まとまりの形で 1 字の語＋かな の全文が入った。Windows 版の homophoneListHeadCovers と同じ決まり)
    public static func headCovers(_ head: String, _ original: String) -> Bool {
        (original.hasPrefix(head) || head.hasPrefix(original)) && abs(head.count - original.count) <= 1
    }

    /// 漢字 (々 を含む) で始まるか
    public static func startsWithKanji(_ word: String) -> Bool {
        word.unicodeScalars.first.map { Self.hasKanji(String($0)) } ?? false
    }

    /// 漢字 (々 を含む) を 1 字以上含むか
    public static func hasKanji(_ word: String) -> Bool {
        word.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) || (0x3400...0x4DBF).contains($0.value) || $0.value == 0x3005 }
    }

    /// 替えた所 1 つの同音語の全文
    public struct Variant: Sendable {
        /// 替えた全文の語の並び
        public let data: [DicdataElement]
        /// 1 番の語の並びで替えた語 (まとまりで替えたときは、まとまりを 1 つにした語)
        public let replaced: DicdataElement
        /// 替えた語の代わりに入れた語の並び (1 語、または 語幹＋かなだけの語 の 2 語)
        public let replacement: [DicdataElement]
        /// 辞書の道の点の差 (元 − 替えた形)
        public let gap: Float
    }

    /// best (1 番の語の並び) の、漢字を含む自立語 (読み 2 字以上) ごとに、alternatives (その語の読みを 2 語までで覆う辞書の並び) から、
    /// 頭の語が漢字を含み、2 語なら 2 語目がかなだけの語 (語幹＋し・する) で、表記が元の語と違う物を取り、その語だけ替えた並びと元の並びの pathValue の差
    /// (元 − 替えた形) を出す。替えた全文が excluded (数えない全文) にあるものは数えない。差の最小がいちばん小さい所 (同じなら後ろの所) を選び、
    /// そこを差の小さい順に limit 個まで替えた並び。選んだ所の最小の差が margin より大きければ空。
    /// iPad の辞書には し まで含んだ 1 語 (語幹＋し の読みの 1 語) があり、1 語で覆う同音語が無いので 2 語の形も数える。漢字 2 つの分け方は意味の無い全文が増えるので数えない。
    /// かなだけの元の語は替えない (AI が かなの並びを名詞 1 語にしたとき、漢字の同音語に替えた全文が前に入る害があった。Windows 版と同じ決まり)
    /// spans (案 Z) なら、替える所を 自立語＋すぐ後ろの付属語 2 つまで のまとまりにし、alternatives にはまとまりを 1 つにした語 (表記・読みをつないだ物) を渡す。
    /// 同音語は 3 語まで (頭の語が漢字を含み、残りがかなだけ)
    public static func spotVariants(_ best: [DicdataElement], alternatives: (DicdataElement) -> [[DicdataElement]],
                                    pathValue: ([DicdataElement]) -> PValue, margin: Float, limit: Int = 2,
                                    excluded: Set<String> = [], spans: Bool = false) -> [Variant] {
        let base = Float(pathValue(best))
        var chosen: [Variant]?
        for (i, word0) in best.enumerated() where Self.isContentWord(word0) && word0.ruby.count >= 2 && Self.hasKanji(word0.word) {
            var end = i + 1
            if spans {
                while end < best.count, end - i <= 2, Self.isAttached(best[end]) {
                    end += 1
                }
            }
            var element = word0
            if end - i > 1 {
                element = DicdataElement(word: best[i ..< end].map(\.word).joined(), ruby: best[i ..< end].map(\.ruby).joined(),
                                         lcid: word0.lcid, rcid: best[end - 1].rcid, mid: word0.mid, value: word0.value())
            }
            var seen: Set<String> = [element.word]
            var scored: [Variant] = []
            for sequence in alternatives(element) {
                // 頭の語は漢字で始まり、元の自立語と表記が違い、品詞の大きな分け (名詞・動詞・形容詞・副詞など) が同じ。残りはかなだけ
                // (品詞をそろえないと、名詞を同じ読みの動詞に替えた全文 (家 → 言え の型) が入った。かなで始まる頭の語 (い＋漢字 の型) も入った。Windows 版と同じ決まり)
                guard let head = sequence.first, sequence.count <= (spans ? 3 : 2), sequence.map(\.ruby).joined() == element.ruby, Self.startsWithKanji(head.word),
                      head.word != word0.word, Self.majorPOS(head.lcid) == Self.majorPOS(word0.lcid), Self.headCovers(head.ruby, word0.ruby),
                      sequence.dropFirst().allSatisfy({ !Self.hasKanji($0.word) }) else {
                    continue
                }
                let word = sequence.map(\.word).joined()
                guard !seen.contains(word) else {
                    continue
                }
                seen.insert(word)
                var data = best
                data.replaceSubrange(i ..< end, with: sequence)
                if excluded.contains(data.map(\.word).joined()) {
                    continue
                }
                scored.append(Variant(data: data, replaced: element, replacement: sequence, gap: base - Float(pathValue(data))))
            }
            scored.sort { $0.gap < $1.gap }
            guard let first = scored.first, first.gap <= margin else {
                continue
            }
            if let current = chosen, first.gap > current[0].gap {
                continue
            }
            chosen = scored
        }
        guard let chosen else {
            return []
        }
        return Array(chosen.filter { $0.gap <= margin }.prefix(limit))
    }

    /// まとまりの後ろに付ける語か (自立語でない語、またはかなだけの語。Windows 版と同じ決まり)
    static func isAttached(_ element: DicdataElement) -> Bool {
        !Self.isContentWord(element) || !Self.hasKanji(element.word)
    }

    /// 品詞の大きな分け (IPADIC の left-id.def の並び。記号・形容詞・助詞・助動詞・接続詞・接頭詞・動詞・副詞・名詞。ほかは品詞の番号そのもの。Windows 版の majorPOS と同じ)
    static func majorPOS(_ cid: Int) -> Int {
        for (k, range) in [4...10, 11...146, 147...368, 369...554, 555...556, 557...560, 561...1280, 1281...1282, 1283...1314].enumerated() where range.contains(cid) {
            return -1 - k
        }
        return cid
    }

    /// 1 語の同音語だけで替える形 (Windows 版の homophoneListVariants と同じ)
    public static func variants(_ best: [DicdataElement], alternatives: (DicdataElement) -> [DicdataElement],
                                pathValue: ([DicdataElement]) -> PValue, margin: Float, limit: Int = 2,
                                present: Set<String> = []) -> [[DicdataElement]] {
        Self.spotVariants(best, alternatives: { alternatives($0).map { [$0] } }, pathValue: pathValue, margin: margin, limit: limit, excluded: present).map(\.data)
    }

    /// 一覧の 1 番 (打った読み全体の候補で、表記が語の並びのとおりのとき) に spotVariants をかけ、替えた全文を 1 番のすぐ後ろ (2・3 番) に入れる。1 番は替えない。
    /// Windows 版は同音語の段が AI の 1 番のすぐ後ろ (ほかの段より前) にあるので、数えない全文は 1 番だけで、あとの段の同じ全文は前に入った方が残る。
    /// iPad 版の一覧は先に全部並ぶので、同じ形にするため、数えない全文は 1 番だけにし、替えた全文が一覧のもっと後ろにあれば、その候補を 2・3 番へ移す。
    /// 足した・移した候補の表記と印も返す (印: hm、2 語以上で覆った形は y、自立語＋付属語のまとまりを替えた形は z、一覧の後ろから移した形は p を足す)
    public static func inserting(_ candidates: [Candidate], reading: String, margin: Float, spans: Bool = false,
                                 alternatives: (DicdataElement) -> [[DicdataElement]],
                                 pathValue: ([DicdataElement]) -> PValue) -> (candidates: [Candidate], added: [String: String]) {
        guard let first = candidates.first, !first.data.isEmpty, first.data.map(\.word).joined() == first.text,
              HaniWordCandidates.reading(of: first) == HaniWordCandidates.katakana(reading) else {
            return (candidates, [:])
        }
        let found = Self.spotVariants(first.data, alternatives: alternatives, pathValue: pathValue, margin: margin, excluded: [first.text], spans: spans)
        guard !found.isEmpty else {
            return (candidates, [:])
        }
        var out = candidates
        var made: [Candidate] = []
        var tags: [String: String] = [:]
        for variant in found {
            let text = variant.data.map(\.word).joined()
            var tag = "hm"
            if variant.replacement.count > 1 {
                tag += "y"
            }
            // まとまり (自立語＋付属語) を替えた形
            if first.data.count - (variant.data.count - variant.replacement.count) > 1 {
                tag += "z"
            }
            if let index = out.firstIndex(where: { $0.text == text }) {
                made.append(out.remove(at: index))
                tag += "p"
            } else {
                made.append(Candidate(text: text, value: first.value, composingCount: first.composingCount,
                                      lastMid: variant.data.last?.mid ?? first.lastMid, data: variant.data))
            }
            tags[text] = tag
        }
        out.insert(contentsOf: made, at: 1)
        return (out, tags)
    }

    /// 語だけを替える形 (spans なし) を先にかけ、同音語の全文が 1 つも出なかったときだけ、まとまりで替える形をかける。
    /// alternatives には語 (まとまりなら 1 つにした語) と、まとまりの形か (覆う並びは 3 語まで) を渡す。usedSpans はまとまりの形で足したか
    public static func insertingWithFallback(_ candidates: [Candidate], reading: String, margin: Float,
                                             alternatives: (DicdataElement, Bool) -> [[DicdataElement]],
                                             pathValue: ([DicdataElement]) -> PValue) -> (candidates: [Candidate], added: [String: String], usedSpans: Bool) {
        let words = Self.inserting(candidates, reading: reading, margin: margin, spans: false, alternatives: { alternatives($0, false) }, pathValue: pathValue)
        guard words.added.isEmpty else {
            return (words.candidates, words.added, false)
        }
        let spans = Self.inserting(candidates, reading: reading, margin: margin, spans: true, alternatives: { alternatives($0, true) }, pathValue: pathValue)
        return (spans.candidates, spans.added, !spans.added.isEmpty)
    }
}
