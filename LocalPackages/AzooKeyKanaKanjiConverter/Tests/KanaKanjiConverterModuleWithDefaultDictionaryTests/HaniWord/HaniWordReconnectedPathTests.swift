//
//  HaniWordReconnectedPathTests.swift
//
//  HaniWord: AI の答えの一部を辞書の語に替えた道をつなぎ直したとき (Kana2Kanji.connecting)、途中の値が格子の道と同じになる。
//  違うと、つなぎ直した道から作る予測候補だけが高くなり、変換の 1 番を越える。例は自作
//

import Foundation
@testable import KanaKanjiConverterModule
@testable import KanaKanjiConverterModuleWithDefaultDictionary
import XCTest

final class HaniWordReconnectedPathTests: XCTestCase {
    func testReconnectedPathKeepsLatticeValues() throws {
        let kanaKanji = Kana2Kanji(dicdataStore: DicdataStore.withDefaultDictionary(preloadDictionary: false))
        var clauses = 0
        for reading in ["さいせんする", "にわのきをうえかえた", "こうえんするかいしゃ", "あめ"] {
            var input = ComposingText()
            input.insertAtCursorPosition(reading, inputStyle: .direct)
            let result = kanaKanji.kana2lattice_all(input, N_best: 2, needTypoCorrection: false, dicdataStoreState: kanaKanji.dicdataStore.prepareState()).result
            XCTAssertFalse(result.prevs.isEmpty)
            for original in result.prevs.prefix(20) {
                let path = Array(sequence(first: original, next: \.prev)).reversed() as [RegisteredNode]
                let (node, candidate) = kanaKanji.connecting(Array(path.dropFirst()), after: path[0])
                XCTAssertEqual(node.totalValue, original.totalValue, accuracy: 0.01, reading)
                let expected = original.getCandidateData(), actual = node.getCandidateData()
                XCTAssertEqual(candidate.text, expected.clauses.map(\.clause.text).joined())
                XCTAssertEqual(actual.clauses.count, expected.clauses.count)
                for (a, b) in zip(actual.clauses, expected.clauses) {
                    XCTAssertEqual(a.value, b.value, accuracy: 0.01, "\(reading) \(b.clause.text)")
                    clauses += 1
                }
            }
        }
        XCTAssertGreaterThan(clauses, 50)
    }
}
