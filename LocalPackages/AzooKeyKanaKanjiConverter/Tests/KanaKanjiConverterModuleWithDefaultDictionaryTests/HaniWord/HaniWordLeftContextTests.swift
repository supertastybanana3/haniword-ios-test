//
//  HaniWordLeftContextTests.swift
//
//  HaniWord (iPad): 辞書の変換の頭を左の語の品詞からつなぐ口 (KanaKanjiConverter.updateLeftContext)。
//  確定済みの英字の語のすぐ後ろに新しく打ったかなを、名詞・一般 (1285) の右からつないで変換する。左の品詞なし (nil) は今までどおり文の頭から。
//  例は自作の 3 型 (名詞の英単語＋は＋動詞・英単語＋する／した・英単語＋な＋名詞) のかなの部分
//

import Foundation
@testable import KanaKanjiConverterModuleWithDefaultDictionary
import XCTest

final class HaniWordLeftContextTests: XCTestCase {
    private func options(memory: URL) -> ConvertRequestOptions {
        ConvertRequestOptions(
            N_best: 10,
            requireJapanesePrediction: .autoMix,
            requireEnglishPrediction: .autoMix,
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

    private func roman(_ keys: String) -> ComposingText {
        var c = ComposingText()
        for key in keys {
            c.insertAtCursorPosition(String(key), inputStyle: .roman2kana)
        }
        return c
    }

    /// 読みがちょうど同じ最初の候補 (キーボードのライブ変換・1 番目と同じ選び方)
    private func firstExact(_ converter: KanaKanjiConverter, _ keys: String, left: Int?, memory: URL) -> (String, [String]) {
        converter.updateLeftContext(rcid: left)
        let input = self.roman(keys)
        let results = converter.requestCandidates(input, options: self.options(memory: memory)).mainResults
        converter.stopComposition()
        let target = String(String.UnicodeScalarView(input.convertTarget.unicodeScalars.map { scalar in
            (0x3041...0x3096).contains(scalar.value) ? Unicode.Scalar(scalar.value + 0x60) ?? scalar : scalar
        }))
        let first = results.first { $0.data.map(\.ruby).joined() == target }?.text ?? "-"
        return (first, results.prefix(5).map(\.text))
    }

    func testKanaAfterEnglishWordJoinsFromNoun() throws {
        let memory = FileManager.default.temporaryDirectory.appendingPathComponent("HaniWordLeftContext-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: memory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: memory) }
        let noun = CIDData.一般名詞.cid
        let converter = KanaKanjiConverter.withDefaultDictionary()
        // 名詞の英単語＋は＋動詞・英単語＋した・英単語＋な＋名詞 の、英字の語の後ろのかな。名詞から打ち始める形 (英字の語＋会議) も
        let cases: [(keys: String, expected: String)] = [
            ("hahiraku", "は開く"), ("hakesu", "は消す"), ("shita", "した"), ("suru", "する"), ("naheya", "な部屋"), ("nahito", "な人"), ("kaigi", "会議"),
        ]
        for (keys, expected) in cases {
            let (withLeft, topLeft) = self.firstExact(converter, keys, left: noun, memory: memory)
            let (atHead, topHead) = self.firstExact(converter, keys, left: nil, memory: memory)
            print("HANIWORD_LEFT_CONTEXT keys=\(keys) left=\(withLeft) head=\(atHead) top_left=\(topLeft) top_head=\(topHead)")
            XCTAssertEqual(withLeft, expected, "\(keys): 名詞の右からつないだ 1 番目")
        }
    }

    /// 左の品詞なし (nil) は、口を使ったことの無い変換器と同じ一覧 (今までどおり文の頭から)
    func testNoLeftContextKeepsSentenceHead() throws {
        let memory = FileManager.default.temporaryDirectory.appendingPathComponent("HaniWordLeftContext-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: memory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: memory) }
        let used = KanaKanjiConverter.withDefaultDictionary()
        let fresh = KanaKanjiConverter.withDefaultDictionary()
        for keys in ["hahiraku", "naheya", "shita", "kyouhaame"] {
            used.updateLeftContext(rcid: CIDData.一般名詞.cid)
            _ = used.requestCandidates(self.roman(keys), options: self.options(memory: memory))
            used.updateLeftContext(rcid: nil)
            let again = used.requestCandidates(self.roman(keys), options: self.options(memory: memory)).mainResults.map(\.text)
            used.stopComposition()
            let base = fresh.requestCandidates(self.roman(keys), options: self.options(memory: memory)).mainResults.map(\.text)
            fresh.stopComposition()
            XCTAssertEqual(again, base, "\(keys): 左の品詞を外したら今までどおり")
        }
    }
}
