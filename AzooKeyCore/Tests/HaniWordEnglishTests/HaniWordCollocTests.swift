//
//  HaniWordCollocTests.swift
//  HaniWord: 前後の語との組み合わせの回数で同音の字を選び直す (HaniWordColloc)。表は試験の中で作る小さな作り物
//

import Foundation
@testable import HaniWordEnglish
import KanaKanjiConverterModuleWithDefaultDictionary
import XCTest

final class HaniWordCollocTests: XCTestCase {
    private func element(_ word: String, _ ruby: String, _ lcid: Int) -> DicdataElement {
        DicdataElement(word: word, ruby: ruby, lcid: lcid, rcid: lcid, mid: 0, value: -10)
    }

    private let table = HaniWordColloc.parseTable("""
    # 見出し
    アツイ\tR1\tお茶\t熱い\t120\t暑い:15
    アツイ\tR1\t紅茶\t熱い\t90\t
    トル\tL2\t写真|を\t撮る\t300\t
    トル\tR1\t時間\t取る\t80\t
    イシ\tR2\tを|固める\t意志\t90\t
    形の合わない行
    """)

    private func lookup(_ ruby: String, _ word: String) -> DicdataElement? {
        [("アツイ", "熱い"), ("アツイ", "厚い"), ("トル", "撮る"), ("トル", "取る"), ("イシ", "意志"), ("イシ", "意思")].contains { $0 == (ruby, word) } ? self.element(word, ruby, 640) : nil
    }

    func testTable() {
        XCTAssertEqual(self.table.choice("アツイ\tR1\tお茶"), HaniWordCollocChoice(word: "熱い", count: 120, close: ["暑い"]))
        XCTAssertEqual(self.table.choice("トル\tL2\t写真|を")?.word, "撮る")
        XCTAssertNil(self.table.choice("トル\tR1\tお茶"))
        XCTAssertNil(self.table.choice("ト\tR1\t時間"))
        // 字のまま持った表 (頭の # の行あり・鍵の順に並んだもの) も同じに引ける。読みが前の読みの頭 (トル と トルコ) でも
        let raw = "# 見出し\nトル\tR1\t時間\t取る\t80\t撮る:9\nトルコ\tR1\t石\t土耳古\t12\t\nトルコ\tR2\tを|旅する\t土耳古\t20\t\n"
        let sorted = HaniWordCollocTable(bytes: Array(raw.utf8))
        XCTAssertEqual(sorted.choice("トル\tR1\t時間")?.close, ["撮る"])
        XCTAssertEqual(sorted.choice("トルコ\tR1\t石")?.word, "土耳古")
        XCTAssertEqual(sorted.choice("トルコ\tR2\tを|旅する")?.count, 20)
        XCTAssertNil(sorted.choice("トル\tR2\tを|旅する"))
        // 中身を取ってこなかった Git LFS の指し示しは空の表
        XCTAssertTrue(HaniWordCollocTable(bytes: Array("version https://git-lfs.github.com/spec/v1\noid sha256:00\nsize 1\n".utf8)).isEmpty)
    }

    func testChoosing() {
        let never: (DicdataElement) -> Bool = { _ in false }
        // 厚い|お茶 → 熱い お茶 (すぐ後ろの お茶)
        let a = [self.element("厚い", "アツイ", 640), self.element("お茶", "オチャ", 1285)]
        XCTAssertEqual(HaniWordColloc.choosing(a, table: self.table, lookup: self.lookup, keep: never)?.map(\.word), ["熱い", "お茶"])
        // 写真|を|取る → 撮る (前の 写真＋を)
        let b = [self.element("写真", "シャシン", 1285), self.element("を", "ヲ", 147), self.element("取る", "トル", 640)]
        XCTAssertEqual(HaniWordColloc.choosing(b, table: self.table, lookup: self.lookup, keep: never)?.map(\.word), ["写真", "を", "撮る"])
        // 前 (写真を → 撮る) と後ろ (時間 → 取る、今の語を支える) が食い違うので替えない
        let c = b + [self.element("時間", "ジカン", 1285)]
        XCTAssertNil(HaniWordColloc.choosing(c, table: self.table, lookup: self.lookup, keep: never))
        // すでに選ぶ表記・替えない語 (学習した語など)・辞書に無い表記・近い表記 は替えない
        XCTAssertNil(HaniWordColloc.choosing([self.element("熱い", "アツイ", 640), self.element("お茶", "オチャ", 1285)], table: self.table, lookup: self.lookup, keep: never))
        XCTAssertNil(HaniWordColloc.choosing(a, table: self.table, lookup: self.lookup, keep: { $0.word == "厚い" }))
        XCTAssertNil(HaniWordColloc.choosing(a, table: self.table, lookup: { _, _ in nil }, keep: never))
        XCTAssertNil(HaniWordColloc.choosing([self.element("暑い", "アツイ", 640), self.element("お茶", "オチャ", 1285)], table: self.table, lookup: self.lookup, keep: never))
        // 1 字の語は、切り替えで替えない形にできる。固有名詞の品詞の語は替えない
        let single = HaniWordColloc.parseTable("ハ\tR1\tブラシ\t歯\t50\t\n")
        let one = [self.element("葉", "ハ", 1285), self.element("ブラシ", "ブラシ", 1285)]
        let lookupOne: (String, String) -> DicdataElement? = { ruby, word in self.element(word, ruby, 1285) }
        XCTAssertEqual(HaniWordColloc.choosing(one, table: single, lookup: lookupOne, keep: never)?.map(\.word), ["歯", "ブラシ"])
        XCTAssertNil(HaniWordColloc.choosing(one, table: single, lookup: lookupOne, keep: never, singleCharacter: false))
        XCTAssertNil(HaniWordColloc.choosing([self.element("厚い", "アツイ", 1290), self.element("お茶", "オチャ", 1285)], table: self.table, lookup: self.lookup, keep: never))
        // 助詞と 1 語になった語は、分けて文脈と狙いの語を見る (思考|を凝らす → 趣向を凝らす)
        let shikou = HaniWordColloc.parseTable("シコウ\tR2\tを|凝らす\t趣向\t110\t\n")
        let lookupS: (String, String) -> DicdataElement? = { ruby, word in ruby == "シコウ" && word == "趣向" ? self.element("趣向", "シコウ", 1285) : nil }
        let s1 = [self.element("思考", "シコウ", 1285), DicdataElement(word: "を凝らす", ruby: "ヲコラス", lcid: 156, rcid: 817, mid: 0, value: -10)]
        XCTAssertEqual(HaniWordColloc.choosing(s1, table: shikou, lookup: lookupS, keep: never)?.map(\.word), ["趣向", "を凝らす"])
        XCTAssertEqual(HaniWordColloc.pieces(s1).map(\.element.word), ["思考", "を", "凝らす"])
        // 助詞・助動詞は文脈にしない
        XCTAssertEqual(HaniWordColloc.contexts([self.element("取る", "トル", 640), self.element("た", "タ", 400)], at: 0), [])
        // 数詞と接尾の語は、文脈の語にしない
        let numeral = HaniWordColloc.parseTable("ケン\tL1\t二\t県\t30\t\n")
        let lookupN: (String, String) -> DicdataElement? = { ruby, word in self.element(word, ruby, 1285) }
        XCTAssertNil(HaniWordColloc.choosing([self.element("二", "ニ", 1295), self.element("件", "ケン", 1300)], table: numeral, lookup: lookupN, keep: never))
    }

    func testOuterWords() {
        XCTAssertEqual(HaniWordColloc.leadingWords("走ると"), ["走ると", "走る", "走"])
        XCTAssertEqual(HaniWordColloc.leadingWords("鍋を"), ["鍋を", "鍋"])
        XCTAssertEqual(HaniWordColloc.leadingWords("カスタネットが"), ["カスタネット"])
        XCTAssertEqual(HaniWordColloc.leadingWords("される"), [])
        XCTAssertEqual(HaniWordColloc.leadingWords("五つ"), [])
        XCTAssertEqual(HaniWordColloc.trailingWords("とても速い"), ["速い"])
        XCTAssertEqual(HaniWordColloc.trailingWords("横浜市"), ["横浜市"])
        XCTAssertEqual(HaniWordColloc.trailingWords("落としてしまった"), [])
        XCTAssertEqual(HaniWordColloc.trailingWords("は、"), [])
        let o = HaniWordColloc.outerContexts(left: "古い写真を", right: "を固める", useLeft: true, useRight: true)
        XCTAssertEqual(o.left, ["L2\t写真|を"])
        XCTAssertEqual(o.right, ["R2\tを|固める", "R2\tを|固め", "R2\tを|固"])
        XCTAssertEqual(o.rightWords, [])
        XCTAssertTrue(HaniWordColloc.outerContexts(left: "古い写真を", right: "紅茶を", useLeft: false, useRight: false).isEmpty)
    }

    func testChoosingWithOuter() {
        let never: (DicdataElement) -> Bool = { _ in false }
        // 右の字だけで: 厚い|(右: 紅茶を) → 熱い
        let r = HaniWordColloc.outerContexts(left: "", right: "紅茶を", useLeft: true, useRight: true)
        XCTAssertEqual(HaniWordColloc.choosing([self.element("厚い", "アツイ", 640)], table: self.table, lookup: self.lookup, keep: never, outer: r)?.map(\.word), ["熱い"])
        XCTAssertNil(HaniWordColloc.choosing([self.element("厚い", "アツイ", 640)], table: self.table, lookup: self.lookup, keep: never))
        // 左の文脈の終わりの 語|格助詞: (左: 古い写真を)|取る → 撮る
        let l = HaniWordColloc.outerContexts(left: "古い写真を", right: "", useLeft: true, useRight: true)
        XCTAssertEqual(HaniWordColloc.choosing([self.element("取る", "トル", 640)], table: self.table, lookup: self.lookup, keep: never, outer: l)?.map(\.word), ["撮る"])
        // 候補の最後が格助詞: 意思|を|(右: 固める) → 意志を
        let k = HaniWordColloc.outerContexts(left: "", right: "固める", useLeft: true, useRight: true)
        let ishi = [self.element("意思", "イシ", 1285), self.element("を", "ヲ", 147)]
        XCTAssertEqual(HaniWordColloc.choosing(ishi, table: self.table, lookup: self.lookup, keep: never, outer: k)?.map(\.word), ["意志", "を"])
        // 左右の文脈が食い違えば替えない
        let mixed = HaniWordColloc.parseTable("アツイ\tL1\t速い\t熱い\t40\t\nアツイ\tR1\t紅茶\t暑い\t90\t\n")
        let m = HaniWordColloc.outerContexts(left: "とても速い", right: "紅茶を", useLeft: true, useRight: true)
        XCTAssertNil(HaniWordColloc.choosing([self.element("厚い", "アツイ", 640)], table: mixed, lookup: self.lookup, keep: never, outer: m))
    }

    func testChosenCandidateUsesOuterOnlyWhenDictionaryOnly() {
        let data = [self.element("厚い", "アツイ", 640)]
        let candidate = Candidate(text: "厚い", value: -10, composingCount: .inputCount(3), lastMid: 0, data: data)
        let r = HaniWordColloc.outerContexts(left: "", right: "紅茶を", useLeft: true, useRight: true)
        XCTAssertEqual(HaniWordColloc.chosen(candidate, table: self.table, dictionaryOnly: true, outer: r, lookup: self.lookup)?.text, "熱い")
        XCTAssertNil(HaniWordColloc.chosen(candidate, table: self.table, dictionaryOnly: false, outer: r, lookup: self.lookup))
        XCTAssertNil(HaniWordColloc.chosen(candidate, table: HaniWordCollocTable(), dictionaryOnly: true, outer: r, lookup: self.lookup))
    }
}
