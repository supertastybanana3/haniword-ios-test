//
//  all.swift
//  Keyboard
//
//  Created by ensan on 2020/09/14.
//  Copyright © 2020 ensan. All rights reserved.
//

import Algorithms
import Foundation
import SwiftUtils

extension Kana2Kanji {
    /// カナを漢字に変換する関数, 前提はなくかな列が与えられた場合。
    /// - Parameters:
    ///   - inputData: 入力データ。
    ///   - N_best: N_best。
    /// - Returns:
    ///   変換候補。
    /// ### 実装状況
    /// (0)多用する変数の宣言。
    ///
    /// (1)まず、追加された一文字に繋がるノードを列挙する。
    ///
    /// (2)次に、計算済みノードから、(1)で求めたノードにつながるようにregisterして、N_bestを求めていく。
    ///
    /// (3)(1)のregisterされた結果をresultノードに追加していく。この際EOSとの連接計算を行っておく。
    ///
    /// (4)ノードをアップデートした上で返却する。
    func kana2lattice_all(
        _ inputData: ComposingText,
        N_best: Int,
        needTypoCorrection: Bool,
        preprocessedLattice: Lattice? = nil,
        dicdataStoreState: DicdataStoreState
    ) -> (result: LatticeNode, lattice: Lattice) {
        debug("新規に計算を行います。inputされた文字列は\(inputData.input.count)文字分の\(inputData.convertTarget)")
        let result: LatticeNode = LatticeNode.EOSNode
        let inputCount: Int = inputData.input.count
        let surfaceCount = inputData.convertTarget.count
        let indexMap = LatticeDualIndexMap(inputData)
        let latticeIndices = indexMap.indices(inputCount: inputCount, surfaceCount: surfaceCount)
        let lattice: Lattice
        if let preprocessedLattice {
            lattice = preprocessedLattice
        } else {
            let rawNodes = latticeIndices.map { index in
                let inputRange: (startIndex: Int, endIndexRange: Range<Int>?)? = if let iIndex = index.inputIndex {
                    (iIndex, nil)
                } else {
                    nil
                }
                let surfaceRange: (startIndex: Int, endIndexRange: Range<Int>?)? = if let sIndex = index.surfaceIndex {
                    (sIndex, nil)
                } else {
                    nil
                }
                return dicdataStore.lookupDicdata(
                    composingText: inputData,
                    inputRange: inputRange,
                    surfaceRange: surfaceRange,
                    needTypoCorrection: needTypoCorrection,
                    state: dicdataStoreState
                )
            }
            lattice = Lattice(
                inputCount: inputCount,
                surfaceCount: surfaceCount,
                rawNodes: rawNodes
            )
        }
        // 「i文字目から始まるnodes」に対して
        for (isHead, nodeArray) in lattice.indexedNodes(indices: latticeIndices) {
            // それぞれのnodeに対して
            for node in nodeArray {
                if node.prevs.isEmpty {
                    continue
                }
                if self.dicdataStore.shouldBeRemoved(data: node.data) {
                    continue
                }
                // 生起確率を取得する。
                let wValue: PValue = node.data.value()
                if isHead {
                    // valuesを更新する
                    node.values = node.prevs.map {$0.totalValue + wValue + self.dicdataStore.getCCValue($0.data.rcid, node.data.lcid)}
                } else {
                    // valuesを更新する
                    node.values = node.prevs.map {$0.totalValue + wValue}
                }
                // 後続ノードのindex（正規化する）
                let nextIndex = indexMap.dualIndex(for: node.range.endIndex)
                // 文字数がcountと等しい場合登録する
                if nextIndex.surfaceIndex == surfaceCount {
                    self.updateResultNode(with: node, resultNode: result)
                } else {
                    self.updateNextNodes(with: node, nextNodes: lattice[index: nextIndex], nBest: N_best)
                }
            }
        }
        return (result: result, lattice: lattice)
    }

    func updateResultNode(with node: LatticeNode, resultNode: LatticeNode) {
        // HaniWord: 後ろに た・ない・ば などが要る形の学習の語 (書い・書か) が入力の終わりに来たときは、学習の持ち上げを引く
        // (節の点は替えない。打ち足して た が続けば、持ち上げた点のままつながる)
        let danglingLift = HaniWordLearningLift.danglingLift(of: node.data)
        for index in node.prevs.indices {
            let newnode: RegisteredNode = node.getRegisteredNode(index, value: node.values[index] - danglingLift)
            resultNode.prevs.append(newnode)
        }
    }
    /// N-Best計算を高速に実行しつつ、遷移先ノードを更新する
    func updateNextNodes(with node: LatticeNode, nextNodes: some Sequence<LatticeNode>, nBest: Int) {
        let ccLatter = self.dicdataStore.getCCLatter(node.data.rcid)
        let latinRun = HaniWordLatinRun.Left(node.data)
        for nextnode in nextNodes {
            if self.dicdataStore.shouldBeRemoved(data: nextnode.data) {
                continue
            }
            // HaniWord: 接頭詞 (お・ご など) のすぐ後ろに、かなで打った数字の語 (サンコ → 3個) をつながない
            if Self.isKanaNumeralAfterPrefix(left: node.data, right: nextnode.data) {
                continue
            }
            // HaniWord: 小さいカタカナ (ッ・ョ など) を語のあいだに挟む継ぎはぎを作らない
            if Self.isStraySmallKatakana(left: node.data, right: nextnode.data) {
                continue
            }
            // HaniWord: 英字の続き (Kindle) の途中に、学習の語 (ｋ) を入れない
            if latinRun.isCut(before: nextnode.data) {
                continue
            }
            // クラスの連続確率を計算する。
            let ccValue: PValue = ccLatter.get(nextnode.data.lcid)
            // nodeの持っている全てのprevnodeに対して
            for (index, value) in node.values.enumerated() {
                let newValue: PValue = ccValue + value
                // 追加すべきindexを取得する
                let lastindex: Int = (nextnode.prevs.lastIndex(where: {$0.totalValue >= newValue}) ?? -1) + 1
                // HaniWord (iPad): 前の格子を使い回すとき、前の変換の N_best が今より大きいと prevs が nBest より多いことがある。
                // そのときも nBest 本までに詰めて範囲の中に入れる (前は == nBest だけを飛ばし、最後を 1 つ消してから insert して範囲の外で落ちた)
                if lastindex >= nBest {
                    continue
                }
                let newnode: RegisteredNode = node.getRegisteredNode(index, value: newValue)
                // カウントがオーバーしている場合は除去する
                if nextnode.prevs.count >= nBest {
                    nextnode.prevs.removeLast(nextnode.prevs.count - nBest + 1)
                }
                // removeしてからinsertした方が速い (insertはO(N)なので)
                nextnode.prevs.insert(newnode, at: lastindex)
            }
        }
    }

    /// HaniWord: かなで打った読みが、数字で始まる表記の語 (サンコ → 3個・ニマイ → 2枚) になるつながりのうち、数の言い方として成り立たないものか。
    /// 接頭詞の読みが オ・ゴ (お・ご・御) のときだけ当てる (全・各・毎 のような名詞接続の接頭詞のあとの 全5巻 は数の言い方として成り立つ)。
    /// 辞書の数字で始まる語は品詞が固有名詞で、接頭詞の お・ご のすぐ後ろにも安くつながるため、辞書に無い語の読み (お・ご で始まるカタカナ語など) が
    /// 「お + 3個」のような継ぎはぎになっていた。接頭詞 (形容詞接続 557・動詞接続 559・名詞接続 560) で終わる語のすぐ後ろには置かない。
    /// 数に付く接頭詞 (数接続 558: 第・約・計 など) の後ろ、数字を打った読み (3コ)、漢数字の語 (三個) は今までどおり。
    /// AI の答えで縛る格子 (FullInputProcessingWithPrefixConstraint) には入れない (答えの表記を作れなくしないため)
    /// HaniWord: 切るときは false (前後を比べる試験用)
    nonisolated(unsafe) static var blocksKanaNumeralAfterPrefix = true

    /// HaniWord: 小さいカタカナを語のあいだに挟むつながりか。辞書には、強めの言い方の「いッ」「可愛いッ」のように ひらがな・漢字のすぐ後ろが ッ で終わる語と、
    /// 小さいカタカナ 1 字だけの語 (ョ・ッ など) がある。どちらも文や句の終わりで使う形だが、ほかの語と安くつながるため、
    /// 促音・拗音を含む読みの途中 (いっ + k、て + ょ + り) で「いッk」「てョり」のような継ぎはぎが一覧の上に出ていた。
    /// 1. 小さいカタカナ 1 字だけの語は、カタカナで終わる語とカタカナで始まる語のあいだにだけつなぐ (その 1 字だけを打ったときの候補は今までどおり)。
    ///    辞書に無い外来語の ツ + ォ + ルン は作れて、かな・漢字のすぐ後ろ (手 + ョ) と、かな・漢字のすぐ前 (ョ + 里) は作らない
    /// 2. ひらがな・漢字のすぐ後ろが ッ で終わる語の後ろには、字 (かな・漢字・英数字) で始まる語を続けない (記号・句読点・長音が続くのは今までどおり)
    /// カタカナの語の中の小さい字 (キャット・ラッシュ) と、ひらがなの小さい字 (いっ・きっと) には当てない。
    /// AI の答えで縛る格子 (FullInputProcessingWithPrefixConstraint) には入れない (答えの表記を作れなくしないため)
    /// HaniWord: 切るときは false (前後を比べる試験用)
    nonisolated(unsafe) static var blocksStraySmallKatakana = true

    static let smallKatakana: Set<Character> = ["ァ", "ィ", "ゥ", "ェ", "ォ", "ッ", "ャ", "ュ", "ョ", "ヮ"]

    /// カタカナ (ァ〜ヺ) か長音
    private static func isKatakana(_ scalar: Unicode.Scalar?) -> Bool {
        guard let v = scalar?.value else {
            return false
        }
        return (0x30A1 ... 0x30FA).contains(v) || v == 0x30FC
    }

    static func isStraySmallKatakana(left: DicdataElement, right: DicdataElement) -> Bool {
        guard Self.blocksStraySmallKatakana else {
            return false
        }
        if right.word.count == 1, let c = right.word.first, Self.smallKatakana.contains(c) {
            return !Self.isKatakana(left.word.unicodeScalars.last)
        }
        if left.word.count == 1, let c = left.word.first, Self.smallKatakana.contains(c) {
            return !Self.isKatakana(right.word.unicodeScalars.first)
        }
        guard left.word.count >= 2, left.word.last == "ッ" else {
            return false
        }
        let before = left.word[left.word.index(left.word.endIndex, offsetBy: -2)]
        guard let b = before.unicodeScalars.first?.value,
              (0x3041 ... 0x3096).contains(b) || (0x4E00 ... 0x9FFF).contains(b) || before == "々" else {
            return false
        }
        guard let h = right.word.unicodeScalars.first?.value, h != 0x30FB, h != 0x30FC else {
            return false
        }
        // 後ろが字 (かな・漢字・英数字) のときだけ
        return (0x3041 ... 0x30FF).contains(h) || (0x4E00 ... 0x9FFF).contains(h) || (0x30 ... 0x39).contains(h) || (0x41 ... 0x5A).contains(h) || (0x61 ... 0x7A).contains(h)
    }

    static func isKanaNumeralAfterPrefix(left: DicdataElement, right: DicdataElement) -> Bool {
        guard Self.blocksKanaNumeralAfterPrefix, left.rcid == 557 || left.rcid == 559 || left.rcid == 560 else {
            return false
        }
        // 接頭詞の読みが オ・ゴ (お・ご・御) のときだけ。全・各・毎 のように数の前に普通に来る名詞接続の接頭詞のあと (全5巻) は今までどおり
        guard left.ruby.hasSuffix("オ") || left.ruby.hasSuffix("ゴ") else {
            return false
        }
        guard let head = right.word.unicodeScalars.first, head.value >= 0x30 && head.value <= 0x39 else {
            return false
        }
        // 読みに数字 (半角・全角) があれば、数字を打った所なので当てない
        return !right.ruby.unicodeScalars.contains(where: { ($0.value >= 0x30 && $0.value <= 0x39) || ($0.value >= 0xFF10 && $0.value <= 0xFF19) })
    }
}
