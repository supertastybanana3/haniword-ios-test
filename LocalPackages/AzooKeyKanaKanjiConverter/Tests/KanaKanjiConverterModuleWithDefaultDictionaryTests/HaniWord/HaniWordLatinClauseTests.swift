//
//  HaniWordLatinClauseTests.swift
//
//  HaniWord (iPad): 日本語の入力で英字になった所 (変換器は 1 字ずつ固有名詞の語にする) は、続く英字を 1 つの文節にまとめる
//  (DicdataStore.continuesLatinRun)。前は 1 字ずつの文節になり、頭の文節の候補が英字 1 字だった。値と最良の道は替えない。
//  例は自作 (意味の無い英字の並び＋かな)
//

import Foundation
@testable import KanaKanjiConverterModuleWithDefaultDictionary
import XCTest

final class HaniWordLatinClauseTests: XCTestCase {
    private func options(memory: URL) -> ConvertRequestOptions {
        ConvertRequestOptions(
            N_best: 10,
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

    private func latin(_ letter: String) -> DicdataElement {
        DicdataElement(ruby: letter, cid: CIDData.固有名詞.cid, mid: MIDData.一般.mid, value: -14)
    }

    func testLatinLettersContinueOneClause() {
        XCTAssertTrue(DicdataStore.continuesLatinRun(self.latin("q"), self.latin("R")))
        XCTAssertTrue(DicdataStore.continuesLatinRun(self.latin("x"), self.latin("7")))
        // かな 1 字の固有名詞・記号・2 字の語は英字 1 字の語でない
        XCTAssertFalse(DicdataStore.continuesLatinRun(self.latin("q"), DicdataElement(word: "の", ruby: "ノ", cid: CIDData.固有名詞.cid, mid: MIDData.一般.mid, value: -13)))
        XCTAssertFalse(DicdataStore.continuesLatinRun(self.latin("q"), DicdataElement(word: "!", ruby: "!", cid: CIDData.記号.cid, mid: MIDData.一般.mid, value: -14)))
        XCTAssertFalse(DicdataStore.continuesLatinRun(self.latin("q"), DicdataElement(ruby: "QR", cid: CIDData.固有名詞.cid, mid: MIDData.一般.mid, value: -14)))
        // 頭の文節の候補を作る所も、英字が続く間は切らない
        let prefix = Candidate.makePrefixClauseCandidate(data: [self.latin("q"), self.latin("r"), self.latin("x")])
        XCTAssertEqual(prefix.text, "qrx")
    }

    func testHeadClauseIsTheWholeLatinRun() throws {
        let memory = FileManager.default.temporaryDirectory.appendingPathComponent("haniword_latin_clause_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: memory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: memory) }
        let converter = KanaKanjiConverter.withDefaultDictionary()
        var input = ComposingText()
        input.insertAtCursorPosition("qrx", inputStyle: .direct)
        for key in "nohonn" {
            input.insertAtCursorPosition(String(key), inputStyle: .roman2kana)
        }
        let result = converter.requestCandidates(input, options: self.options(memory: memory))
        let first = try XCTUnwrap(result.mainResults.first)
        XCTAssertTrue(first.text.hasPrefix("qrx"), first.text)
        // 頭の文節の候補は英字の並び全体から (1 字の q・qr にならない)
        XCTAssertFalse(result.firstClauseResults.contains { $0.text == "q" || $0.text == "qr" }, result.firstClauseResults.map(\.text).description)
        XCTAssertTrue(result.firstClauseResults.contains { $0.text.hasPrefix("qrx") }, result.firstClauseResults.map(\.text).description)
    }
}
