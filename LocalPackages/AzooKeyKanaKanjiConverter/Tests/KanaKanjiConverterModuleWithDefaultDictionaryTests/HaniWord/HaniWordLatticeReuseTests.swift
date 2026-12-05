//
//  HaniWordLatticeReuseTests.swift
//
//  HaniWord (iPad): 前の格子を使い回すとき、前の変換の N_best が今より大きいと遷移先の prevs が N_best より多いまま残り、
//  updateNextNodes の insert が範囲の外で落ちた (組の表で語を N_best 50 で引いたあと、今の入力を N_best 10 で引き直したとき)。
//  N_best 本までに詰めてから入れる。読み全体を 1 語で覆う辞書の候補を引く口 (dictionaryWordCandidates) は今の入力の格子を替えない。例は自作
//

import Foundation
@testable import KanaKanjiConverterModule
@testable import KanaKanjiConverterModuleWithDefaultDictionary
import XCTest

final class HaniWordLatticeReuseTests: XCTestCase {
    private func options(memory: URL, nBest: Int) -> ConvertRequestOptions {
        ConvertRequestOptions(
            N_best: nBest,
            requireJapanesePrediction: .disabled,
            requireEnglishPrediction: .disabled,
            keyboardLanguage: .ja_JP,
            englishCandidateInRoman2KanaInput: true,
            fullWidthRomanCandidate: true,
            halfWidthKanaCandidate: true,
            learningType: .nothing,
            maxMemoryCount: 0,
            memoryDirectoryURL: memory,
            sharedContainerURL: memory,
            textReplacer: .empty,
            specialCandidateProviders: [],
            metadata: nil
        )
    }

    private func element(_ word: String, _ ruby: String) -> DicdataElement {
        DicdataElement(word: word, ruby: ruby, cid: CIDData.一般名詞.cid, mid: MIDData.一般.mid, value: -5)
    }

    func testNextNodesStayWithinNBestWhenReusedNodesHaveMore() {
        let kanaKanji = Kana2Kanji(dicdataStore: DicdataStore.withDefaultDictionary(preloadDictionary: false))
        let node = LatticeNode(data: self.element("川", "カワ"), range: .input(from: 0, to: 2))
        node.prevs = [RegisteredNode.BOSNode()]
        // 前の変換 (N_best 12) で 12 本の前の道を持つ遷移先
        let next = LatticeNode(data: self.element("原", "ハラ"), range: .input(from: 2, to: 4))
        next.prevs = (0 ..< 12).map { i in
            RegisteredNode(data: self.element("川", "カワ"), registered: RegisteredNode.BOSNode(), totalValue: PValue(-10 - i), range: .input(from: 0, to: 2))
        }
        // どれより悪い道: 前は 12 本のまま最後を 1 つ消して 12 番目に入れ、範囲の外で落ちた。今は入れずに 10 本まで
        node.values = [-1000]
        kanaKanji.updateNextNodes(with: node, nextNodes: [next], nBest: 10)
        XCTAssertLessThanOrEqual(next.prevs.count, 12)
        // どれより良い道: 先頭に入り、10 本に詰まる。並びは値の高い順のまま
        node.values = [100]
        kanaKanji.updateNextNodes(with: node, nextNodes: [next], nBest: 10)
        XCTAssertEqual(next.prevs.count, 10)
        XCTAssertEqual(next.prevs.map(\.totalValue), next.prevs.map(\.totalValue).sorted(by: >))
        XCTAssertGreaterThan(next.prevs[0].totalValue, -10)
    }

    func testLookupWithLargerNBestThenSmallerDoesNotBreak() throws {
        let memory = FileManager.default.temporaryDirectory.appendingPathComponent("haniword_lattice_reuse_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: memory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: memory) }
        let converter = KanaKanjiConverter.withDefaultDictionary()
        var input = ComposingText()
        for key in "kawaranoisi" {
            input.insertAtCursorPosition(String(key), inputStyle: .roman2kana)
        }
        let before = converter.requestCandidates(input, options: self.options(memory: memory, nBest: 10)).mainResults.prefix(5).map(\.text)
        // 読みの頭が同じ語を N_best 50 で引いてから、今の入力を N_best 10 で引き直しても落ちない
        for reading in ["かわら", "かわらの", "かわ"] {
            var lookup = ComposingText()
            lookup.insertAtCursorPosition(reading, inputStyle: .direct)
            _ = converter.requestCandidates(lookup, options: self.options(memory: memory, nBest: 50))
            _ = converter.requestCandidates(input, options: self.options(memory: memory, nBest: 10))
        }
        // 格子を替えない口で引いても、今の入力の一覧は替わらない
        var word = ComposingText()
        word.insertAtCursorPosition("かわら", inputStyle: .direct)
        _ = converter.requestCandidates(input, options: self.options(memory: memory, nBest: 10))
        let words = converter.dictionaryWordCandidates(word, options: self.options(memory: memory, nBest: 50))
        XCTAssertFalse(words.isEmpty)
        XCTAssertTrue(words.allSatisfy { $0.ruby == "カワラ" })
        let after = converter.requestCandidates(input, options: self.options(memory: memory, nBest: 10)).mainResults.prefix(5).map(\.text)
        XCTAssertEqual(after, before)
    }
}
