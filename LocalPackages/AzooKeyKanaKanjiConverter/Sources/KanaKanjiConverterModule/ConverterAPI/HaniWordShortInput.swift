//
//  HaniWordShortInput.swift
//  HaniWord (2026-12-06。headRelax は 2026-12-07 から既定で入、ほかは試しで既定は切): 短い入力で、単漢字・送り仮名のない形・語幹・カタカナの 1 字が、ふつうの表記より上に出る型の直しのつまみ。
//  - headRelax: 短い入力 (読み headMaxLength 字まで) で、読みの全体が「動詞・形容詞 (自立) の基本形 1 語 (＋終助詞 2 つまで)」と読めるとき、
//    その語の並びを本体の辞書から直に引いて作り、文頭 → 頭の語 のつながりの値に下限を付けた道の値が 1 番目の候補の道の値を越えれば 1 番目に置く。
//    格子の値は替えない。比べる相手の 1 番目の候補のほかは、読みと辞書だけで決まる (一覧にどの候補が残っているかに左右されない:
//    一度に打った形と打ち足した形では一覧の中身が違うことがあり、一覧から候補を拾う形では 2 つの形の 1 番目の食い違いが増えた)。
//    比べる相手は、打った読みとちょうど同じ読みの候補のうちいちばん前のもの (予測の候補が前にあっても、その後ろの読みどおりの候補と比べ、その位置に置く)。
//    いちばん値の高い並びの頭がかなだけの語のときは、漢字を含む頭の並びが kanaHeadMargin 以内にあればそちらを取り、無ければ何もしない
//    (かなで書く動詞を漢字に替えない・かなの動詞の項目で漢字の動詞を押しのけない)。
//    AI を使わない変換だけ。命令形・未然形・連用形で始まる並びは作らない
//    作る並びは本体の辞書の語だけ (値の上書きは辞書を引く所で当たる)。変換に出さない語と読みの組を含む並びは作らず、
//    読みどおりの候補が学習・利用者の辞書・読み間違いの本来の形の語を含むときは何もしない
//  - okuriRule: 同じ読みに、漢字だけの字 W と W＋送り仮名 の両方があるとき、W＋送り仮名 の品詞と値で W を下げる (表を持たない)
//      1. W＋送り仮名 が動詞・形容詞の基本形: W を「W＋送り仮名 の値 − okuriVerbGap」まで (W が固有名詞なら − okuriProperGap まで)
//      2. W＋送り仮名 が名詞: W のほうがはっきり高く (okuriKeepMargin 以上)、よく使う語 (okuriKeepValue 以上) なら触らない。ほかは W を okuriNounDrop 下げる
//      3. W＋送り仮名 が動詞の連用形だけで、W (名詞) のほうが値が低い: W を okuriRenyoDrop 下げ、W＋送り仮名 の名詞の形を「連用形の値 − okuriRenyoNounGap」で足す
//  - stemTail: 語幹の形 (形容詞のガル接続・動詞の体言接続特殊) → 文末・終助詞 のつながりの値を stemTailDrop 下げる
//  - singleKatakana: 読みから作る 1 字のカタカナの値を singleKatakanaValue に下げる
//

import Foundation
import SwiftUtils

public enum HaniWordShortInput {
    nonisolated(unsafe) public static var headRelax = true
    nonisolated(unsafe) public static var headFloor: PValue = -3.5
    /// いちばん値の高い並びの頭がかなだけの語のとき、漢字を含む頭の並びを取る値の差の上限
    nonisolated(unsafe) public static var kanaHeadMargin: PValue = 1.0
    /// headRelax をかける入力の読みの字数の上限
    nonisolated(unsafe) public static var headMaxLength = 6
    nonisolated(unsafe) public static var okuriRule = false
    /// okuriRule の 3 つの場合のうち使うもの (1・2・3)
    nonisolated(unsafe) public static var okuriCases: Set<Int> = [1, 2, 3]
    nonisolated(unsafe) public static var okuriVerbGap: PValue = 4.5
    nonisolated(unsafe) public static var okuriProperGap: PValue = 2.5
    nonisolated(unsafe) public static var okuriKeepMargin: PValue = 2.0
    nonisolated(unsafe) public static var okuriKeepValue: PValue = -8.5
    nonisolated(unsafe) public static var okuriNounDrop: PValue = 3.0
    nonisolated(unsafe) public static var okuriRenyoDrop: PValue = 3.5
    nonisolated(unsafe) public static var okuriRenyoNounGap: PValue = 1.5
    nonisolated(unsafe) public static var stemTail = false
    nonisolated(unsafe) public static var stemTailDrop: PValue = 5.0
    nonisolated(unsafe) public static var singleKatakana = false
    nonisolated(unsafe) public static var singleKatakanaValue: PValue = -20

    // 品詞の番号 (IPADIC の left-id の並び)
    static let verbBasic: Set<Int> = [563, 573, 583, 592, 599, 612, 619, 628, 637, 639, 645, 651, 657, 663, 669, 679, 680, 695, 696, 711, 712, 723, 731, 738, 746, 754, 762, 772, 773, 792, 802, 803, 817, 818, 819, 836, 841, 846, 851, 856, 857, 863]
    static let adjectiveBasic: Set<Int> = [19, 20, 37, 43, 52]
    static let verbContinuative: Set<Int> = [570, 580, 610, 616, 625, 635, 643, 649, 655, 661, 667, 674, 689, 690, 705, 706, 719, 720, 728, 735, 743, 751, 759, 767, 788, 789, 799, 812, 813, 832, 833, 834, 839, 844, 849, 854, 861, 867]
    static let stems: Set<Int> = [11, 12, 39, 564, 565, 574, 575, 600, 601, 620, 774, 775, 776, 777]
    static let finalParticles: ClosedRange<Int> = 264 ... 295
    /// 文の終わりに付く助詞か: 終助詞と、か (副助詞／並立助詞／終助詞。かな の品詞もこれ)
    static func isSentenceFinalParticle(_ cid: Int) -> Bool {
        finalParticles.contains(cid) || cid == 359
    }
    static let nouns: Set<Int> = [1283, 1285]
    static let properNouns: ClosedRange<Int> = 1288 ... 1294

    @inline(__always) static var adjustsConnection: Bool {
        stemTail
    }

    /// つながりの値の直し (stemTail)
    static func connectionValue(_ former: Int, _ latter: Int, _ value: PValue) -> PValue {
        var value = value
        if stemTail, stems.contains(former), latter == CIDData.EOS.cid || finalParticles.contains(latter) {
            value -= stemTailDrop
        }
        return value
    }

    /// 動詞・形容詞 (自立) の基本形の品詞か
    static func isBasicPredicate(_ cid: Int) -> Bool {
        verbBasic.contains(cid) || adjectiveBasic.contains(cid)
    }

    private static func isKanjiOnly(_ word: String) -> Bool {
        !word.isEmpty && word.unicodeScalars.allSatisfy { (0x4E00 ... 0x9FFF).contains($0.value) || $0.value == 0x3005 }
    }

    /// okuriRule: 同じ探しで引いた要素 (学習でない語) のうち、同じ読みの W と W＋送り仮名 の組で W を下げる。3. の名詞の形は足して返す
    static func applyOkuriRule(_ elements: inout [(element: DicdataElement, endIndex: Lattice.LatticeIndex)]) {
        guard okuriRule, elements.count > 1 else {
            return
        }
        var byRuby: [String: [Int]] = [:]
        for (i, item) in elements.enumerated() where !item.element.metadata.contains(.isLearned) {
            byRuby[item.element.ruby, default: []].append(i)
        }
        var added: [(element: DicdataElement, endIndex: Lattice.LatticeIndex)] = []
        for (ruby, indices) in byRuby where indices.count > 1 && ruby.count >= 2 {
            let bare = indices.filter { isKanjiOnly(elements[$0].element.word) }
            guard !bare.isEmpty else {
                continue
            }
            for w in bare {
                let element = elements[w].element
                let word = element.word
                var verbBest: PValue? = nil
                var nounBest: PValue? = nil
                var renyoBest: (value: PValue, index: Int)? = nil
                for j in indices where j != w {
                    let other = elements[j].element
                    guard other.word.count > word.count, other.word.hasPrefix(word) else {
                        continue
                    }
                    let tail = other.word.dropFirst(word.count)
                    guard tail.unicodeScalars.allSatisfy({ (0x3041 ... 0x3096).contains($0.value) }) else {
                        continue
                    }
                    let tailKatakana = String(String.UnicodeScalarView(tail.unicodeScalars.map { Unicode.Scalar($0.value + 0x60) ?? $0 }))
                    guard ruby.count > tailKatakana.count, ruby.hasSuffix(tailKatakana) else {
                        continue
                    }
                    let value = other.value()
                    if verbBasic.contains(other.lcid) || adjectiveBasic.contains(other.lcid) {
                        verbBest = max(verbBest ?? value, value)
                    } else if nouns.contains(other.lcid) {
                        nounBest = max(nounBest ?? value, value)
                    } else if verbContinuative.contains(other.lcid) {
                        if renyoBest == nil || value > renyoBest!.value {
                            renyoBest = (value, j)
                        }
                    }
                }
                let value = element.value()
                if okuriCases.contains(1), let verbBest {
                    let gap = properNouns.contains(element.lcid) ? okuriProperGap : okuriVerbGap
                    if value > verbBest - gap {
                        elements[w].element = element.adjustedData(verbBest - gap - value)
                    }
                } else if okuriCases.contains(2), verbBest == nil, let nounBest {
                    if nouns.contains(element.lcid), !(value > nounBest + okuriKeepMargin && value >= okuriKeepValue) {
                        elements[w].element = element.adjustedData(-okuriNounDrop)
                    }
                } else if okuriCases.contains(3), verbBest == nil, nounBest == nil, let renyoBest, element.lcid == 1285, value < renyoBest.value {
                    elements[w].element = element.adjustedData(-okuriRenyoDrop)
                    let source = elements[renyoBest.index]
                    let noun = DicdataElement(word: source.element.word, ruby: ruby, cid: 1285, mid: source.element.mid, value: renyoBest.value - okuriRenyoNounGap)
                    if !added.contains(where: { $0.element.word == noun.word && $0.element.ruby == ruby }) {
                        added.append((noun, source.endIndex))
                    }
                }
            }
        }
        elements.append(contentsOf: added)
    }
}

extension KanaKanjiConverter {
    /// 語の並びの道の値 (文頭 → 頭の語・となりどうし・最後の語 → 文末 のつながりの値と語の値の和)。relaxHead が真なら文頭のつながりに下限
    func haniwordPathValue(_ data: [DicdataElement], relaxHead: Bool) -> PValue {
        guard let first = data.first else {
            return -.infinity
        }
        var value = self.haniwordConnectionValue(CIDData.BOS.cid, first.lcid)
        if relaxHead {
            value = max(value, HaniWordShortInput.headFloor)
        }
        var previous = first.rcid
        value += first.value()
        for element in data.dropFirst() {
            value += self.haniwordConnectionValue(previous, element.lcid) + element.value()
            previous = element.rcid
        }
        return value + self.haniwordConnectionValue(previous, CIDData.EOS.cid)
    }

    /// 読み (カタカナ) とかな (ひらがな) がちょうど合う、本体の辞書の終助詞のうち値のいちばん高いもの
    private func haniwordFinalParticle(ruby: Substring, kana: Substring) -> DicdataElement? {
        self.haniwordMainDictionaryElements(ruby: String(ruby))
            .filter { HaniWordShortInput.isSentenceFinalParticle($0.lcid) && $0.word == kana }
            .max { $0.value() < $1.value() }
    }

    /// 読みの後ろの部分を終助詞 1 つか 2 つで覆う並び (空なら、空の並び 1 つ)
    private func haniwordFinalParticleSequences(ruby: Substring, kana: Substring) -> [[DicdataElement]] {
        guard !ruby.isEmpty else {
            return [[]]
        }
        var result: [[DicdataElement]] = []
        if let whole = self.haniwordFinalParticle(ruby: ruby, kana: kana) {
            result.append([whole])
        }
        if ruby.count >= 2 {
            for k in 1 ..< ruby.count {
                if let a = self.haniwordFinalParticle(ruby: ruby.prefix(k), kana: kana.prefix(k)),
                   let b = self.haniwordFinalParticle(ruby: ruby.dropFirst(k), kana: kana.dropFirst(k)) {
                    result.append([a, b])
                }
            }
        }
        return result
    }

    /// headRelax: 上の説明のとおり。読みどおりの候補のいちばん前がすでにその字のときは何もしない
    func haniwordRelaxingShortHead(_ candidates: [Candidate], reading: String) -> [Candidate] {
        guard HaniWordShortInput.headRelax, !candidates.isEmpty else {
            return candidates
        }
        let kana = reading.toHiragana()
        let ruby = reading.toKatakana()
        guard ruby.count >= 2, ruby.count <= HaniWordShortInput.headMaxLength, kana.count == ruby.count,
              let topIndex = candidates.firstIndex(where: { $0.data.map(\.ruby).joined() == ruby }) else {
            return candidates
        }
        let top = candidates[topIndex]
        // 読みどおりの候補が、学習・利用者の辞書・単語登録・読み間違いの本来の形の語を含むときは、本体の辞書から作った並びで押しのけない
        let keptMarks: DicdataElementMetadata = [.isLearned, .isFromUserDictionary, .isUserRegistered, .isReadingCorrection]
        guard !top.data.contains(where: { !$0.metadata.isDisjoint(with: keptMarks) }) else {
            return candidates
        }
        func hasKanji(_ word: String) -> Bool {
            word.unicodeScalars.contains { (0x4E00 ... 0x9FFF).contains($0.value) || $0.value == 0x3005 }
        }
        var best: (data: [DicdataElement], value: PValue)? = nil
        var bestKanji: (data: [DicdataElement], value: PValue)? = nil
        for tailCount in 0 ... min(3, ruby.count - 2) {
            let heads = self.haniwordMainDictionaryElements(ruby: String(ruby.dropLast(tailCount))).filter { HaniWordShortInput.isBasicPredicate($0.lcid) }
            guard !heads.isEmpty else {
                continue
            }
            for tail in self.haniwordFinalParticleSequences(ruby: ruby.suffix(tailCount), kana: kana.suffix(tailCount)) {
                for head in heads {
                    let data = [head] + tail
                    // 格子の道と同じく、変換に出さない語と読みの組 (読み違いの項目) を含む並びは作らない
                    guard !self.haniwordHasSuppressedReading(data) else {
                        continue
                    }
                    let value = self.haniwordPathValue(data, relaxHead: true)
                    if best == nil || value > best!.value {
                        best = (data, value)
                    }
                    if hasKanji(head.word), bestKanji == nil || value > bestKanji!.value {
                        bestKanji = (data, value)
                    }
                }
            }
        }
        guard var chosen = best else {
            return candidates
        }
        if !hasKanji(chosen.data[0].word) {
            guard let bestKanji, bestKanji.value >= chosen.value - HaniWordShortInput.kanaHeadMargin else {
                return candidates
            }
            chosen = bestKanji
        }
        guard chosen.value > self.haniwordPathValue(top.data, relaxHead: false) else {
            return candidates
        }
        let text = chosen.data.map(\.word).joined()
        guard text != top.text else {
            return candidates
        }
        var result = candidates
        let promoted: Candidate
        if let index = result.firstIndex(where: { $0.text == text }) {
            guard index > topIndex else {
                return candidates
            }
            promoted = result.remove(at: index)
        } else {
            promoted = Candidate(text: text, value: chosen.value, composingCount: top.composingCount, lastMid: chosen.data.last?.mid ?? top.lastMid, data: chosen.data)
        }
        result.insert(promoted, at: topIndex)
        return result
    }
}
