//
//  HaniWordKanaLatinTests.swift
//  HaniWord: かなで打った所を英字に書き替えた候補を 1 番目にしない決まり (HaniWordKanaLatin。設定がオフのとき)。
//  自作の型: 英字に決まった語＋かな の続きで、かなの所を英字にした候補 (英字の語＋いん → 英字の語＋in) と、英字に決まった所の英字の候補。
//  iPad のシミュレーターと Linux の両方で流す
//

import Foundation
@testable import HaniWordEnglish
import KanaKanjiConverterModuleWithDefaultDictionary
import XCTest

final class HaniWordKanaLatinTests: XCTestCase {
    private func candidate(_ words: [(String, String)]) -> Candidate {
        let data = words.map { DicdataElement(word: $0.0, ruby: $0.1, cid: CIDData.一般名詞.cid, mid: MIDData.一般.mid, value: -10) }
        return Candidate(text: words.map(\.0).joined(), value: -10, composingCount: .surfaceCount(data.map(\.ruby).joined().count), lastMid: MIDData.一般.mid, data: data)
    }

    /// 英字に決まった所 (tank) ＋ ローマ字かなで読んだ所 (いんは)
    private func composing() -> ComposingText {
        var c = ComposingText()
        c.insertAtCursorPosition("tank", inputStyle: .direct)
        for key in "inha" {
            c.insertAtCursorPosition(String(key), inputStyle: .roman2kana)
        }
        return c
    }

    func testRewriteIsNotFirst() {
        let composing = self.composing()
        // AI が いん を in と書いた候補は 1 番目にせず、書き替えていない候補 (読みがちょうど同じ) を上げる。書き替えた候補は後ろに残す
        let list = [self.candidate([("tankin", "tankイン"), ("は", "ハ")]), self.candidate([("tank", "tank"), ("員", "イン"), ("は", "ハ")]),
                    self.candidate([("tank", "tank"), ("院", "イン"), ("は", "ハ")])]
        let arranged = HaniWordKanaLatin.keepingRewritesOutOfFirst(list, composing: composing)
        XCTAssertEqual(arranged.map(\.text), ["tank員は", "tankinは", "tank院は"])
    }

    func testDirectLatinStaysFirst() {
        let composing = self.composing()
        // 英字に決まった所の英字 (大文字小文字だけ違う形も) は書き替えとみない
        for text in ["tank員は", "Tank員は", "TANK院は"] {
            let list = [self.candidate([(text, "tankインハ")]), self.candidate([("たんきんは", "タンキンハ")])]
            XCTAssertEqual(HaniWordKanaLatin.keepingRewritesOutOfFirst(list, composing: composing).first?.text, text)
        }
        // 英字の無い入力でも、かなを英字にした候補は 1 番目にしない
        var kana = ComposingText()
        for key in "inn" {
            kana.insertAtCursorPosition(String(key), inputStyle: .roman2kana)
        }
        let kanaList = [self.candidate([("in", "イン")]), self.candidate([("院", "イン")])]
        XCTAssertEqual(HaniWordKanaLatin.keepingRewritesOutOfFirst(kanaList, composing: kana).first?.text, "院")
        // 外来語をかなで打った所を英語のつづりにした候補 (げーむ → game) も 1 番目にしない
        var loan = ComposingText()
        for key in "ge-mu" {
            loan.insertAtCursorPosition(String(key), inputStyle: .roman2kana)
        }
        let loanList = [self.candidate([("game", "ゲーム")]), self.candidate([("ゲーム", "ゲーム")]), self.candidate([("げーむ", "ゲーム")])]
        XCTAssertEqual(HaniWordKanaLatin.keepingRewritesOutOfFirst(loanList, composing: loan).map(\.text), ["ゲーム", "game", "げーむ"])
        // 打ちかけのローマ字 (読みの終わりの n) は書き替えとみない (頭だけの候補を 1 番目に上げない)
        var pending = ComposingText()
        for key in "keisan" {
            pending.insertAtCursorPosition(String(key), inputStyle: .roman2kana)
        }
        let pendingList = [self.candidate([("系", "ケイ"), ("さn", "サn")]), self.candidate([("系", "ケイ")])]
        XCTAssertEqual(HaniWordKanaLatin.keepingRewritesOutOfFirst(pendingList, composing: pending).first?.text, "系さn")
        // 大文字の字の名前の略語・単位は書き替えとみない (今どおり 1 番目)。読みをローマ字にしただけの大文字は書き替え
        var shirt = ComposingText()
        for key in "tiisyatu" {
            shirt.insertAtCursorPosition(String(key), inputStyle: .roman2kana)
        }
        let shirtList = [self.candidate([("Tシャツ", "ティーシャツ")]), self.candidate([("ティーシャツ", "ティーシャツ")])]
        XCTAssertEqual(HaniWordKanaLatin.keepingRewritesOutOfFirst(shirtList, composing: shirt).first?.text, "Tシャツ")
        for (text, reading) in [("X線", "えっくすせん"), ("NHKで", "えぬえいちけーで"), ("OKです", "おーけーです"), ("DVDを", "でぃーぶいでぃーを"),
                                ("PCの", "ぴーしーの"), ("Uターン", "ゆーたーん"), ("5cm", "5せんち"), ("2kg", "2きろ")] {
            XCTAssertTrue(HaniWordKanaLatin.latinMatchesReading(text, reading: reading), text)
        }
        XCTAssertFalse(HaniWordKanaLatin.latinMatchesReading("TOMOEで", reading: "ともえで"))
        XCTAssertFalse(HaniWordKanaLatin.latinMatchesReading("goで", reading: "ごで"))
        // 書き替えた候補のあとは、読みのかなのままの候補より、変換した候補を先に上げる
        var bought = ComposingText()
        // 長音のキーはキーボードと同じく ー にして入れる
        for key in "geーmuwokatta" {
            bought.insertAtCursorPosition(String(key), inputStyle: .roman2kana)
        }
        let boughtList = [self.candidate([("gameを", "ゲームヲ"), ("買った", "カッタ")]), self.candidate([("ｹﾞｰﾑｦｶｯﾀ", "ゲームヲカッタ")]),
                          self.candidate([("ゲームヲカッタ", "ゲームヲカッタ")]), self.candidate([("ゲームを", "ゲームヲ"), ("買った", "カッタ")])]
        XCTAssertEqual(HaniWordKanaLatin.keepingRewritesOutOfFirst(boughtList, composing: bought).map(\.text),
                       ["ゲームを買った", "gameを買った", "ｹﾞｰﾑｦｶｯﾀ", "ゲームヲカッタ"])
        // AI の一覧に変換した全文が無ければ、辞書だけの変換の一覧の変換した全文を 1 番目に入れる (読みの違う物・書き替えた物は入れない)
        let aiList = [self.candidate([("gameを", "ゲームヲ"), ("買った", "カッタ")]), self.candidate([("ゲームヲカッタ", "ゲームヲカッタ")])]
        let dictionaryList = [self.candidate([("gameを", "ゲームヲ"), ("飼った", "カッタ")]), self.candidate([("ゲームを", "ゲームヲ"), ("買った", "カッタ")])]
        XCTAssertEqual(HaniWordKanaLatin.keepingRewritesOutOfFirst(aiList, composing: bought, fallback: dictionaryList).map(\.text),
                       ["ゲームを買った", "gameを買った", "ゲームヲカッタ"])
        XCTAssertEqual(HaniWordKanaLatin.keepingRewritesOutOfFirst(aiList, composing: bought, fallback: [self.candidate([("ゲーム", "ゲーム")])]).first?.text, "ゲームヲカッタ")
        // 変換した候補が無ければ、半角カナより読みのかなのまま (全角) を上げる
        XCTAssertEqual(HaniWordKanaLatin.keepingRewritesOutOfFirst(Array(boughtList.prefix(3)), composing: bought).first?.text, "ゲームヲカッタ")
        // 打ちかけの n で終わる読みでは、n を ン と読んだ変換の候補 (計算) を、読みのかなのままの候補より先に上げる
        var pendingN = ComposingText()
        for key in "indekeisan" {
            pendingN.insertAtCursorPosition(String(key), inputStyle: .roman2kana)
        }
        let pendingNList = [self.candidate([("inで", "インデ"), ("計算", "ケイサン")]), self.candidate([("インデケイサＮ", "インデケイサn")]),
                            self.candidate([("院で", "インデ"), ("計算", "ケイサン")])]
        XCTAssertEqual(HaniWordKanaLatin.keepingRewritesOutOfFirst(pendingNList, composing: pendingN).first?.text, "院で計算")
        // ローマ字として読んでもかなにならない 2 字までの英字 (el) は、Windows 版と同じく書き替えとみない
        XCTAssertTrue(HaniWordKanaLatin.latinMatchesReading("elで", reading: "えるで"))
        // 書き替えていない候補が無ければそのまま
        XCTAssertEqual(HaniWordKanaLatin.keepingRewritesOutOfFirst([self.candidate([("in", "イン")])], composing: kana).first?.text, "in")
    }
}
