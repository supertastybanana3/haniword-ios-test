//
//  HaniWordEmojiSearchTests.swift
//
//  HaniWord (iPad): 絵文字の検索欄の検索 (TextReplacer.getHaniWordSearchResult)。打ちかけの語・ライブ変換の漢字・打ちかけのローマ字でも引けるか
//

@testable import KanaKanjiConverterModule
@testable import KanaKanjiConverterModuleWithDefaultDictionary
import XCTest

final class HaniWordEmojiSearchTests: XCTestCase {
    private let replacer = TextReplacer.withDefaultEmojiDictionary()

    private func texts(_ queries: [String]) -> [String] {
        replacer.getHaniWordSearchResult(queries: queries, target: [.emoji]).map(\.text)
    }

    /// 表によっては絵文字の後ろに異体字セレクタ (U+FE0F) が付くので、外して比べる
    private func plain(_ texts: [String]) -> [String] {
        texts.map { String($0.unicodeScalars.filter { $0.value != 0xFE0F }) }
    }

    func testNormalizedQuery() {
        XCTAssertEqual(TextReplacer.normalizedSearchQuery("ねk"), "ね")
        XCTAssertEqual(TextReplacer.normalizedSearchQuery("ネコ"), "ねこ")
        XCTAssertEqual(TextReplacer.normalizedSearchQuery(" ねこ "), "ねこ")
        XCTAssertEqual(TextReplacer.normalizedSearchQuery("Cat"), "cat")
        XCTAssertEqual(TextReplacer.normalizedSearchQuery("k"), "k")
    }

    /// ちょうど合う語の絵文字が先、前方一致があとで、同じ絵文字は 1 回だけ
    func testExactMatchesComeFirst() {
        XCTAssertFalse(replacer.isEmpty)
        let exact = replacer.getSearchResult(query: "ねこ", target: [.emoji]).map(\.text)
        let results = texts(["ねこ"])
        print("HANIWORD_EMOJI search ねこ exact=\(exact.count) all=\(results.count) head=\(results.prefix(12).joined())")
        XCTAssertFalse(exact.isEmpty)
        var unique: [String] = []
        for emoji in exact where !unique.contains(emoji) {
            unique.append(emoji)
        }
        XCTAssertEqual(Array(results.prefix(unique.count)), unique)
        XCTAssertEqual(results.count, Set(results).count, "同じ絵文字が 2 回出ている")
    }

    /// 打ちかけの語 (1 字目・末尾のローマ字) でも出る
    func testPrefixAndPendingRoman() {
        let one = texts(["ね"])
        print("HANIWORD_EMOJI search ね count=\(one.count) head=\(one.prefix(12).joined())")
        XCTAssertTrue(plain(one).contains("🐱"))
        XCTAssertEqual(texts(["ねk"]), one)
        XCTAssertTrue(plain(texts(["ねこ"])).contains("🐱"))
    }

    /// ライブ変換で検索欄が漢字になっていて引けなくても、入力中の読みで引ける
    func testReadingQueryRescuesConvertedText() {
        XCTAssertTrue(replacer.getSearchResult(query: "笑い", target: [.emoji]).isEmpty)
        let results = texts(["笑い", "わらい"])
        print("HANIWORD_EMOJI search 笑い+わらい count=\(results.count) head=\(results.prefix(12).joined())")
        XCTAssertFalse(results.isEmpty)
        XCTAssertTrue(texts(["", "  "]).isEmpty)
        XCTAssertTrue(replacer.getHaniWordSearchResult(queries: ["ねこ"], target: []).isEmpty)
    }
}
