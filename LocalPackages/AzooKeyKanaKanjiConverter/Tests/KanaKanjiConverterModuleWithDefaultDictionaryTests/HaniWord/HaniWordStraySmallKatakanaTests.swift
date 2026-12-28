//
//  HaniWordStraySmallKatakanaTests.swift
//
//  HaniWord (iPad): 本体の辞書には、強めの言い方の いッ・可愛いッ のように ひらがな・漢字のすぐ後ろが ッ で終わる語と、小さいカタカナ 1 字だけの語 (ョ・ッ) がある。
//  これがほかの語とつながって、促音・拗音を含む読みの途中で いッk・手ョり のような継ぎはぎが一覧の上に出ていた。
//  つながりを作らない決まり (Kana2Kanji.isStraySmallKatakana) を、本体の辞書を通して確かめる。例は自作の短い読み
//

import Foundation
@testable import KanaKanjiConverterModule
@testable import KanaKanjiConverterModuleWithDefaultDictionary
import XCTest

final class HaniWordStraySmallKatakanaTests: XCTestCase {
    private func options(memory: URL) -> ConvertRequestOptions {
        ConvertRequestOptions(
            N_best: 10,
            requireJapanesePrediction: .disabled,
            requireEnglishPrediction: .disabled,
            keyboardLanguage: .ja_JP,
            englishCandidateInRoman2KanaInput: true,
            fullWidthRomanCandidate: false,
            halfWidthKanaCandidate: false,
            learningType: .nothing,
            maxMemoryCount: 0,
            shouldResetMemory: false,
            memoryDirectoryURL: memory,
            sharedContainerURL: memory,
            textReplacer: .empty,
            specialCandidateProviders: [],
            typoCorrectionMode: .disabled,
            metadata: nil
        )
    }

    private func candidates(_ roman: String, memory: URL, inputStyle: InputStyle = .roman2kana) -> [Candidate] {
        let converter = KanaKanjiConverter.withDefaultDictionary()
        var composing = ComposingText()
        composing.insertAtCursorPosition(roman, inputStyle: inputStyle)
        return converter.requestCandidates(composing, options: self.options(memory: memory)).mainResults
    }

    /// 候補の語の並びに、決まりが外すつながりが残っているか
    private func hasStrayJoin(_ candidate: Candidate) -> Bool {
        zip(candidate.data, candidate.data.dropFirst()).contains { Kana2Kanji.isStraySmallKatakana(left: $0, right: $1) }
    }

    private func temporaryMemory() throws -> URL {
        let memory = FileManager.default.temporaryDirectory.appendingPathComponent("haniword_small_katakana_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: memory, withIntermediateDirectories: true)
        return memory
    }

    func testSmallKatakanaIsNotSplicedBetweenWords() throws {
        let memory = try self.temporaryMemory()
        defer { try? FileManager.default.removeItem(at: memory) }
        // 促音の途中 (いっ + 子音)・拗音にならない小さい字 (て + ょ + り)・促音を含むふつうの文
        for roman in ["ikk", "ikkyoku", "texyori", "ippukusuru", "zasshiwoyomu", "kittokuru", "ikkainomi"] {
            let results = self.candidates(roman, memory: memory)
            XCTAssertFalse(results.isEmpty, roman)
            let stray = results.filter(self.hasStrayJoin).map(\.text)
            print("HANIWORD_SMALL_KATAKANA \(roman) head=\(results.prefix(5).map(\.text)) stray=\(stray)")
            XCTAssertEqual(stray, [], roman)
        }
        XCTAssertFalse(self.candidates("ikk", memory: memory).contains { $0.text == "いッk" })
        // 読み全体をカタカナにした 1 語 (テョリ) は残ってよい。ョ 1 字の語を挟んだ形が無いこと
        XCTAssertFalse(self.candidates("texyori", memory: memory).contains { $0.data.count > 1 && $0.data.contains { $0.word == "ョ" } })
        // ひらがなの小さい字の形は残る
        XCTAssertTrue(self.candidates("ikk", memory: memory).contains { $0.text == "いっk" })
        XCTAssertTrue(self.candidates("texyori", memory: memory).contains { $0.text == "てょり" })
    }

    func testOrdinaryCandidatesAreKept() throws {
        let memory = try self.temporaryMemory()
        defer { try? FileManager.default.removeItem(at: memory) }
        // 小さい字 1 字だけを打ったとき、文の終わりの強めの言い方、促音を含むふつうの語は今までどおり
        XCTAssertTrue(self.candidates("xyo", memory: memory).contains { $0.text == "ョ" })
        XCTAssertTrue(self.candidates("xtu", memory: memory).contains { $0.text == "ッ" })
        XCTAssertTrue(self.candidates("kawaiixtu", memory: memory).contains { $0.text == "可愛いッ" })
        XCTAssertTrue(self.candidates("kittokuru", memory: memory).contains { $0.text == "きっと来る" })
        XCTAssertEqual(self.candidates("ikkainomi", memory: memory).first?.text, "1回のみ")
    }

    /// 辞書に無い外来語 (自作の ツォルン) は カタカナ + ォ + カタカナ のつなぎで作れる。かな・漢字と ォ の継ぎはぎは出ない
    func testUnknownLoanwordWithSmallKatakanaIsStillBuilt() throws {
        let memory = try self.temporaryMemory()
        defer { try? FileManager.default.removeItem(at: memory) }
        for kana in ["つぉるんのほだい", "このほだいのしょうめいでは、つぉるんのほだいをもちいる"] {
            let results = self.candidates(kana, memory: memory, inputStyle: .direct)
            print("HANIWORD_SMALL_KATAKANA \(kana) head=\(results.prefix(5).map(\.text))")
            XCTAssertTrue(results.contains { $0.text.contains("ツォルンの補題") }, kana)
            XCTAssertFalse(results.contains { $0.text.contains("つォ") || $0.text.contains("津ォ") || $0.text.contains("ォる") }, kana)
            XCTAssertEqual(results.filter(self.hasStrayJoin).map(\.text), [], kana)
        }
    }

    /// 決まりを切ると継ぎはぎが出る (上の試験が、本体の辞書の語を通っていることの確かめ)
    func testSpliceAppearsWhenTheRuleIsOff() throws {
        let memory = try self.temporaryMemory()
        defer { try? FileManager.default.removeItem(at: memory) }
        Kana2Kanji.blocksStraySmallKatakana = false
        defer { Kana2Kanji.blocksStraySmallKatakana = true }
        XCTAssertTrue(self.candidates("ikk", memory: memory).contains { $0.text == "いッk" })
        XCTAssertTrue(self.candidates("texyori", memory: memory).contains { $0.data.count > 1 && $0.data.contains { $0.word == "ョ" } })
    }
}
