//
//  HaniWordShortInput.swift
//  HaniWord (2026-12-06、試し。どれも既定は切ったまま): 短い入力で、単漢字・送り仮名のない形・語幹・カタカナの 1 字が、ふつうの表記より上に出る型の直しのつまみ。
//  - headRelax: 文頭 → 動詞・形容詞 (自立) の基本形 のつながりの値に下限を付ける。入力が短いときだけ (読み 5 字まで全部、9 字で 0)。
//    命令形・未然形・連用形・付属語には触らない (文頭に立ちにくい形を下げる文法の値はそのまま)
//  - okuriRule: 同じ読みに、漢字だけの字 W と W＋送り仮名 の両方があるとき、W＋送り仮名 の品詞と値で W を下げる (表を持たない)
//      1. W＋送り仮名 が動詞・形容詞の基本形: W を「W＋送り仮名 の値 − okuriVerbGap」まで (W が固有名詞なら − okuriProperGap まで)
//      2. W＋送り仮名 が名詞: W のほうがはっきり高く (okuriKeepMargin 以上)、よく使う語 (okuriKeepValue 以上) なら触らない。ほかは W を okuriNounDrop 下げる
//      3. W＋送り仮名 が動詞の連用形だけで、W (名詞) のほうが値が低い: W を okuriRenyoDrop 下げ、W＋送り仮名 の名詞の形を「連用形の値 − okuriRenyoNounGap」で足す
//  - stemTail: 語幹の形 (形容詞のガル接続・動詞の体言接続特殊) → 文末・終助詞 のつながりの値を stemTailDrop 下げる
//  - singleKatakana: 読みから作る 1 字のカタカナの値を singleKatakanaValue に下げる
//

import Foundation

public enum HaniWordShortInput {
    nonisolated(unsafe) public static var headRelax = false
    nonisolated(unsafe) public static var headFloor: PValue = -3.0
    nonisolated(unsafe) public static var headFullLength = 5
    nonisolated(unsafe) public static var headZeroLength = 9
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

    /// いま変換している入力の読みの字数 (requestCandidates の頭で置く)
    nonisolated(unsafe) static var inputLength = 0

    // 品詞の番号 (IPADIC の left-id の並び)
    static let verbBasic: Set<Int> = [563, 573, 583, 592, 599, 612, 619, 628, 637, 639, 645, 651, 657, 663, 669, 679, 680, 695, 696, 711, 712, 723, 731, 738, 746, 754, 762, 772, 773, 792, 802, 803, 817, 818, 819, 836, 841, 846, 851, 856, 857, 863]
    static let adjectiveBasic: Set<Int> = [19, 20, 37, 43, 52]
    static let verbContinuative: Set<Int> = [570, 580, 610, 616, 625, 635, 643, 649, 655, 661, 667, 674, 689, 690, 705, 706, 719, 720, 728, 735, 743, 751, 759, 767, 788, 789, 799, 812, 813, 832, 833, 834, 839, 844, 849, 854, 861, 867]
    static let stems: Set<Int> = [11, 12, 39, 564, 565, 574, 575, 600, 601, 620, 774, 775, 776, 777]
    static let finalParticles: ClosedRange<Int> = 264 ... 295
    static let nouns: Set<Int> = [1283, 1285]
    static let properNouns: ClosedRange<Int> = 1288 ... 1294

    @inline(__always) static var adjustsConnection: Bool {
        headRelax || stemTail
    }

    /// つながりの値の直し (headRelax・stemTail)
    static func connectionValue(_ former: Int, _ latter: Int, _ value: PValue) -> PValue {
        var value = value
        if headRelax, former == CIDData.BOS.cid, value < headFloor, verbBasic.contains(latter) || adjectiveBasic.contains(latter) {
            let weight: PValue
            if inputLength <= headFullLength {
                weight = 1
            } else if inputLength >= headZeroLength {
                weight = 0
            } else {
                weight = PValue(headZeroLength - inputLength) / PValue(headZeroLength - headFullLength)
            }
            value += weight * (headFloor - value)
        }
        if stemTail, stems.contains(former), latter == CIDData.EOS.cid || finalParticles.contains(latter) {
            value -= stemTailDrop
        }
        return value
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
