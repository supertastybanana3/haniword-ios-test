//
//  HaniWordOkuriganaTests.swift
//  HaniWord: 送り仮名の本則の形を許容の形より前に出す決まり (独り立ちの語だけ、辞書の同じ読み・同じ品詞の語があるときだけ)
//

import Foundation
@testable import HaniWordEnglish
import KanaKanjiConverterModuleWithDefaultDictionary
import XCTest

final class HaniWordOkuriganaTests: XCTestCase {
    private let pairs = HaniWordOkurigana.parse("# 試験\nまつり\t祭\t祭り\nあて\t宛\t宛て\nかわ\t川\t川\n")

    private func element(_ word: String, _ ruby: String, _ cid: Int, learned: Bool = false) -> DicdataElement {
        DicdataElement(word: word, ruby: ruby, cid: cid, mid: 0, value: -10, metadata: learned ? .isLearned : .empty)
    }

    private func lookup(_ ruby: String, _ word: String, _ lcid: Int, _ rcid: Int) -> DicdataElement? {
        word == "祭り" || word == "宛て" ? DicdataElement(word: word, ruby: ruby, lcid: lcid, rcid: rcid, mid: 5, value: -8) : nil
    }

    func testParse() {
        XCTAssertEqual(self.pairs, ["マツリ\t祭": "祭り", "アテ\t宛": "宛て"])
        // 入っている表
        XCTAssertEqual(HaniWordOkurigana.pairs["マツリ\t祭"], "祭り")
        XCTAssertEqual(HaniWordOkurigana.pairs["オワリ\t終"], "終わり")
        XCTAssertGreaterThanOrEqual(HaniWordOkurigana.pairs.count, 150)
    }

    func testStandaloneOnly() {
        let noun = 1285
        let particle = 150
        // 入力全体がその語
        XCTAssertEqual(HaniWordOkurigana.preferring([self.element("祭", "マツリ", noun)], pairs: self.pairs, lookup: self.lookup)?.map(\.word), ["祭り"])
        // あとが助詞
        XCTAssertEqual(HaniWordOkurigana.preferring([self.element("祭", "マツリ", noun), self.element("が", "ガ", particle)], pairs: self.pairs, lookup: self.lookup)?.map(\.word), ["祭り", "が"])
        // 前が名詞 (接尾の使い方: 〜宛) は替えない
        XCTAssertNil(HaniWordOkurigana.preferring([self.element("寺", "テラ", noun), self.element("宛", "アテ", noun)], pairs: self.pairs, lookup: self.lookup))
        // あとが助詞でない (数字・記号) は替えない
        XCTAssertNil(HaniWordOkurigana.preferring([self.element("祭", "マツリ", noun), self.element("1", "1", 1295)], pairs: self.pairs, lookup: self.lookup))
        XCTAssertNil(HaniWordOkurigana.preferring([self.element("「", "「", 5), self.element("祭", "マツリ", noun), self.element("」", "」", 5)], pairs: self.pairs, lookup: self.lookup))
        // 学習した語・辞書に本則の形が無いときは替えない
        XCTAssertNil(HaniWordOkurigana.preferring([self.element("祭", "マツリ", noun, learned: true)], pairs: self.pairs, lookup: self.lookup))
        XCTAssertNil(HaniWordOkurigana.preferring([self.element("祭", "マツリ", noun)], pairs: self.pairs) { _, _, _, _ in nil })
    }

    func testReordering() {
        func candidate(_ word: String) -> Candidate {
            Candidate(text: word, value: -10, composingCount: .inputCount(3), lastMid: 0, data: [DicdataElement(word: word, ruby: "マツリ", cid: 1285, mid: 0, value: -10)])
        }
        let list = [candidate("祭"), candidate("まつり"), candidate("マツリ")]
        let out = HaniWordOkurigana.reordering(list, reading: "マツリ", pairs: self.pairs, lookup: self.lookup)
        XCTAssertEqual(out.map(\.text), ["祭り", "祭", "まつり", "マツリ"])
        // すでに本則の形がある・読みが入力全体でないときは替えない
        XCTAssertEqual(HaniWordOkurigana.reordering([candidate("祭り"), candidate("祭")], reading: "マツリ", pairs: self.pairs, lookup: self.lookup).map(\.text), ["祭り", "祭"])
        XCTAssertEqual(HaniWordOkurigana.reordering(list, reading: "マツリガ", pairs: self.pairs, lookup: self.lookup).map(\.text), ["祭", "まつり", "マツリ"])
    }

    /// 本物の辞書で: まつり・おわり を辞書だけで変換した 1 番と、並べ直したあとの 1 番を記録する
    func testWithDefaultDictionary() {
        let converter = KanaKanjiConverter.withDefaultDictionary()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("haniword_okurigana_tests", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let options = ConvertRequestOptions(
            N_best: 10, requireJapanesePrediction: .disabled, requireEnglishPrediction: .disabled, keyboardLanguage: .ja_JP,
            learningType: .nothing, memoryDirectoryURL: directory, sharedContainerURL: directory, textReplacer: .empty,
            specialCandidateProviders: [], typoCorrectionMode: .disabled, metadata: nil
        )
        for reading in ["まつり", "おわり", "かわ"] {
            var composing = ComposingText()
            composing.insertAtCursorPosition(reading, inputStyle: .direct)
            let results = converter.requestCandidates(composing, options: options).mainResults
            let katakana = HaniWordCandidates.katakana(reading)
            let reordered = HaniWordOkurigana.reordering(results, reading: katakana) { ruby, word, lcid, rcid in
                var c = ComposingText()
                c.insertAtCursorPosition(reading, inputStyle: .direct)
                return converter.requestCandidates(c, options: options).mainResults
                    .first { $0.data.count == 1 && $0.data[0].ruby == ruby && $0.data[0].word == word && $0.data[0].lcid == lcid && $0.data[0].rcid == rcid }?.data.first
            }
            print("HANIWORD_OKURI \(reading) before=\(results.prefix(5).map(\.text)) after=\(reordered.prefix(5).map(\.text))")
            if reading == "まつり" {
                let top = reordered.prefix(5).map(\.text)
                XCTAssertTrue(top.contains("祭り"), "\(top)")
                if let standard = top.firstIndex(of: "祭り"), let allowed = top.firstIndex(of: "祭") {
                    XCTAssertLessThan(standard, allowed)
                }
            }
        }
    }
}
