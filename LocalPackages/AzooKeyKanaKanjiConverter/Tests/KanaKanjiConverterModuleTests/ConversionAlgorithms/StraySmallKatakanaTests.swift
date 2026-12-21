//
//  StraySmallKatakanaTests.swift
//  KanaKanjiConverterModuleTests
//

@testable import KanaKanjiConverterModule
import XCTest

/// HaniWord: 小さいカタカナを語のあいだに挟むつながりを作らない決まり (Kana2Kanji.isStraySmallKatakana)。例は自作
final class StraySmallKatakanaTests: XCTestCase {
    private func word(_ word: String, _ ruby: String, _ cid: Int = 1285) -> DicdataElement {
        DicdataElement(word: word, ruby: ruby, lcid: cid, rcid: cid, mid: 501, value: -10)
    }

    func testSingleSmallKatakanaIsNotJoined() throws {
        let te = word("手", "テ")
        let ri = word("り", "リ", 546)
        let yo = word("ョ", "ョ")
        let tsu = word("ッ", "ッ")
        XCTAssertTrue(Kana2Kanji.isStraySmallKatakana(left: te, right: yo))
        XCTAssertTrue(Kana2Kanji.isStraySmallKatakana(left: yo, right: ri))
        XCTAssertTrue(Kana2Kanji.isStraySmallKatakana(left: te, right: tsu))
        XCTAssertTrue(Kana2Kanji.isStraySmallKatakana(left: tsu, right: te))
        // ひらがなの小さい字の語、ふつうの大きさのカタカナ 1 字の語は今までどおり
        XCTAssertFalse(Kana2Kanji.isStraySmallKatakana(left: te, right: word("ょ", "ョ")))
        XCTAssertFalse(Kana2Kanji.isStraySmallKatakana(left: te, right: word("ヨ", "ヨ")))
        XCTAssertFalse(Kana2Kanji.isStraySmallKatakana(left: word("っ", "ッ"), right: te))
        XCTAssertFalse(Kana2Kanji.isStraySmallKatakana(left: DicdataElement.BOSData, right: te))
    }

    /// 辞書に無い外来語 (ツォルン など) は カタカナ + 小さいカタカナ 1 字 + カタカナ のつなぎで作られる。カタカナどうしのあいだは外さない
    func testSingleSmallKatakanaBetweenKatakanaIsKept() throws {
        let tsu = word("ツ", "ツ")
        let o = word("ォ", "ォ")
        XCTAssertFalse(Kana2Kanji.isStraySmallKatakana(left: tsu, right: o))
        XCTAssertFalse(Kana2Kanji.isStraySmallKatakana(left: o, right: word("ルン", "ルン")))
        XCTAssertFalse(Kana2Kanji.isStraySmallKatakana(left: word("コラー", "コラー"), right: word("ィ", "ィ")))
        XCTAssertFalse(Kana2Kanji.isStraySmallKatakana(left: word("イ", "イ"), right: word("ッ", "ッ")))
        XCTAssertFalse(Kana2Kanji.isStraySmallKatakana(left: word("ッ", "ッ"), right: word("キョク", "キョク")))
        // 片側でも かな・漢字・英字 なら外す
        XCTAssertTrue(Kana2Kanji.isStraySmallKatakana(left: word("つ", "ツ"), right: o))
        XCTAssertTrue(Kana2Kanji.isStraySmallKatakana(left: word("津", "ツ"), right: o))
        XCTAssertTrue(Kana2Kanji.isStraySmallKatakana(left: o, right: word("の", "ノ", 150)))
        XCTAssertTrue(Kana2Kanji.isStraySmallKatakana(left: o, right: word("るん", "ルン")))
        XCTAssertTrue(Kana2Kanji.isStraySmallKatakana(left: word("ッ", "ッ"), right: word("局", "キョク")))
        XCTAssertTrue(Kana2Kanji.isStraySmallKatakana(left: word("ッ", "ッ"), right: word("k", "k", 1288)))
    }

    func testWordEndingInSmallTsuAfterKanaOrKanjiIsNotContinued() throws {
        let itsu = word("いッ", "イッ", 19)
        let kawaii = word("可愛いッ", "カワイイッ", 43)
        XCTAssertTrue(Kana2Kanji.isStraySmallKatakana(left: itsu, right: word("k", "k", 1288)))
        XCTAssertTrue(Kana2Kanji.isStraySmallKatakana(left: itsu, right: word("曲", "キョク")))
        XCTAssertTrue(Kana2Kanji.isStraySmallKatakana(left: kawaii, right: word("と", "ト", 150)))
        XCTAssertTrue(Kana2Kanji.isStraySmallKatakana(left: word("早々ッ", "ソウソウッ"), right: word("カメラ", "カメラ")))
        XCTAssertTrue(Kana2Kanji.isStraySmallKatakana(left: itsu, right: word("2本", "ニホン", 1288)))
        // 記号・句読点・長音が続くのは今までどおり
        XCTAssertFalse(Kana2Kanji.isStraySmallKatakana(left: kawaii, right: word("！", "！", 6)))
        XCTAssertFalse(Kana2Kanji.isStraySmallKatakana(left: kawaii, right: word("。", "。", 8)))
        XCTAssertFalse(Kana2Kanji.isStraySmallKatakana(left: kawaii, right: word("ー", "ー")))
        // カタカナの語の中・終わりの ッ、ひらがなの っ で終わる語は今までどおり
        XCTAssertFalse(Kana2Kanji.isStraySmallKatakana(left: word("ラッ", "ラッ"), right: word("シュ", "シュ")))
        XCTAssertFalse(Kana2Kanji.isStraySmallKatakana(left: word("キャット", "キャット"), right: word("を", "ヲ", 156)))
        XCTAssertFalse(Kana2Kanji.isStraySmallKatakana(left: word("いっ", "イッ", 19), right: word("曲", "キョク")))
        XCTAssertFalse(Kana2Kanji.isStraySmallKatakana(left: word("きっと", "キット", 1281), right: word("来る", "クル", 1315)))
    }

    func testSwitchTurnsTheRuleOff() throws {
        Kana2Kanji.blocksStraySmallKatakana = false
        defer { Kana2Kanji.blocksStraySmallKatakana = true }
        XCTAssertFalse(Kana2Kanji.isStraySmallKatakana(left: word("手", "テ"), right: word("ョ", "ョ")))
        XCTAssertFalse(Kana2Kanji.isStraySmallKatakana(left: word("いッ", "イッ", 19), right: word("曲", "キョク")))
    }
}
