//
//  KanaNumeralAfterPrefixTests.swift
//  KanaKanjiConverterModuleTests
//

@testable import KanaKanjiConverterModule
import XCTest

/// HaniWord: 接頭詞 (お・ご) のすぐ後ろに、かなで打った数字の語をつながない決まり (Kana2Kanji.isKanaNumeralAfterPrefix)
final class KanaNumeralAfterPrefixTests: XCTestCase {
    private func word(_ word: String, _ ruby: String, _ lcid: Int, _ rcid: Int) -> DicdataElement {
        DicdataElement(word: word, ruby: ruby, lcid: lcid, rcid: rcid, mid: 501, value: -10)
    }

    func testKanaNumeralIsNotPlacedAfterPrefix() throws {
        let o = word("お", "オ", 560, 560)
        let go = word("ご", "ゴ", 560, 560)
        let phraseEndingInPrefix = word("のお", "ノオ", 368, 560)
        let three = word("3個", "サンコ", 1288, 1288)
        let two = word("2枚", "ニマイ", 1285, 1285)
        XCTAssertTrue(Kana2Kanji.isKanaNumeralAfterPrefix(left: o, right: three))
        XCTAssertTrue(Kana2Kanji.isKanaNumeralAfterPrefix(left: go, right: two))
        XCTAssertTrue(Kana2Kanji.isKanaNumeralAfterPrefix(left: phraseEndingInPrefix, right: three))
    }

    func testOtherConnectionsAreKept() throws {
        let o = word("お", "オ", 560, 560)
        let three = word("3個", "サンコ", 1288, 1288)
        // 数に付く接頭詞 (第・約)、助詞、名詞のあとは今までどおり
        XCTAssertFalse(Kana2Kanji.isKanaNumeralAfterPrefix(left: word("第", "ダイ", 558, 558), right: three))
        XCTAssertFalse(Kana2Kanji.isKanaNumeralAfterPrefix(left: word("を", "ヲ", 156, 156), right: three))
        XCTAssertFalse(Kana2Kanji.isKanaNumeralAfterPrefix(left: word("箱", "ハコ", 1285, 1285), right: three))
        XCTAssertFalse(Kana2Kanji.isKanaNumeralAfterPrefix(left: DicdataElement.BOSData, right: three))
        // 読みが オ・ゴ でない名詞接続の接頭詞 (全・各) と、それで終わる句の語のあとは今までどおり
        XCTAssertFalse(Kana2Kanji.isKanaNumeralAfterPrefix(left: word("全", "ゼン", 560, 560), right: three))
        XCTAssertFalse(Kana2Kanji.isKanaNumeralAfterPrefix(left: word("に各", "ニカク", 151, 560), right: three))
        // 漢数字の語・数でない語・数字を打った読みは今までどおり
        XCTAssertFalse(Kana2Kanji.isKanaNumeralAfterPrefix(left: o, right: word("三個", "サンコ", 1295, 1300)))
        XCTAssertFalse(Kana2Kanji.isKanaNumeralAfterPrefix(left: o, right: word("散歩", "サンポ", 1283, 1283)))
        XCTAssertFalse(Kana2Kanji.isKanaNumeralAfterPrefix(left: o, right: word("3個", "3コ", 1288, 1288)))
        XCTAssertFalse(Kana2Kanji.isKanaNumeralAfterPrefix(left: o, right: word("3個", "３コ", 1288, 1288)))
    }
}
