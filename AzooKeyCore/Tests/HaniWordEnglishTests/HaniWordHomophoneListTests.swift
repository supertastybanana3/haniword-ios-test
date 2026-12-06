//
//  HaniWordHomophoneListTests.swift
//  HaniWord: 1 番の全文のうち、同音語に替えたときの辞書の道の点の差がいちばん小さい所 1 か所を、差の小さい順に 2 つまで替えた全文を 2・3 番に足す
//  (HaniWordHomophoneList。Windows 版の HomophoneListTests と同じ形の試験を、自作の語の並びで)
//

import Foundation
@testable import HaniWordEnglish
import KanaKanjiConverterModuleWithDefaultDictionary
import XCTest

final class HaniWordHomophoneListTests: XCTestCase {
    private func e(_ word: String, _ ruby: String, _ lcid: Int, value: Float) -> DicdataElement {
        DicdataElement(word: word, ruby: ruby, lcid: lcid, rcid: lcid, mid: MIDData.一般.mid, value: PValue(value))
    }

    /// 道の点は語の値の和 (連接は 0 とみる)
    private static func sum(_ data: [DicdataElement]) -> PValue {
        PValue(data.reduce(Float(0)) { $0 + Float($1.value()) })
    }

    private func texts(_ found: [[DicdataElement]]) -> [String] {
        found.map { $0.map(\.word).joined() }
    }

    func testPicksTheClosestWordAndAddsUpToTwo() {
        // 自作の語の並び: 本|を|返す。同音語の差は 帰す 0.5・還す 1.0・孵す 4.0、本 の同音語 (仮の語) は 2.0
        let best = [e("本", "ホン", 1285, value: -6), e("を", "ヲ", 300, value: -1), e("返す", "カエス", 600, value: -9)]
        let table: [String: [DicdataElement]] = [
            "カエス": [e("返す", "カエス", 600, value: -9), e("帰す", "カエス", 600, value: -9.5), e("還す", "カエス", 600, value: -10),
                     e("孵す", "カエス", 600, value: -13)],
            "ホン": [e("本", "ホン", 1285, value: -6), e("翻", "ホン", 1285, value: -8)],
            "ヲ": [e("尾", "ヲ", 1285, value: -1.2)],
        ]
        let variants = { (margin: Float) in
            self.texts(HaniWordHomophoneList.variants(best, alternatives: { table[$0.ruby] ?? [] }, pathValue: Self.sum, margin: margin))
        }
        XCTAssertEqual(variants(3.0), ["本を帰す", "本を還す"])
        // 線より遠い同音語は足さない。いちばん僅差でも線を越えれば何も足さない
        XCTAssertEqual(variants(0.7), ["本を帰す"])
        XCTAssertEqual(variants(0.3), [])
        // 助詞 (を) は同音語を探さない (尾 は差 0.2 でも選ばれない)
        XCTAssertFalse(variants(3.0).contains("本尾返す"))
    }

    func testTieGoesToTheLaterWordAndNonContentWordsAreSkipped() {
        // 差が同じなら後ろの所 (文の終わりの述語)。非自立の名詞 (1310) は見ない
        let best = [e("本", "ホン", 1285, value: -6), e("を", "ヲ", 300, value: -1), e("返す", "カエス", 600, value: -9),
                    e("こと", "コト", 1310, value: -3)]
        let table: [String: [DicdataElement]] = [
            "カエス": [e("帰す", "カエス", 600, value: -9.5)],
            "ホン": [e("翻", "ホン", 1285, value: -6.5)],
            "コト": [e("事", "コト", 1310, value: -3)],
        ]
        let found = HaniWordHomophoneList.variants(best, alternatives: { table[$0.ruby] ?? [] }, pathValue: Self.sum, margin: 3.0)
        XCTAssertEqual(self.texts(found), ["本を帰すこと"])
        // 1 番 (元の並び) そのものは返さない
        XCTAssertFalse(found.contains { $0.map(\.word) == best.map(\.word) })
    }

    func testSkipsKanaOnlyWordsAndSentencesAlreadyListed() {
        // かなだけの語 (かえす) は替えない。もう一覧にある全文を除いて、近い順に 2 つ
        let best = [e("本", "ホン", 1285, value: -6), e("を", "ヲ", 300, value: -1), e("返す", "カエス", 600, value: -9)]
        let table: [String: [DicdataElement]] = [
            "カエス": [e("かえす", "カエス", 600, value: -9.1), e("帰す", "カエス", 600, value: -9.2), e("還す", "カエス", 600, value: -9.3),
                     e("孵す", "カエス", 600, value: -9.6)],
        ]
        let variants = { (present: Set<String>) in
            self.texts(HaniWordHomophoneList.variants(best, alternatives: { table[$0.ruby] ?? [] }, pathValue: Self.sum, margin: 3.0, present: present))
        }
        XCTAssertEqual(variants([]), ["本を帰す", "本を還す"])
        XCTAssertEqual(variants(["本を帰す", "本を還す"]), ["本を孵す"])
        XCTAssertTrue(HaniWordHomophoneList.hasKanji("還す") && HaniWordHomophoneList.hasKanji("時々") && !HaniWordHomophoneList.hasKanji("かえす"))
    }

    func testContentWordClasses() {
        XCTAssertTrue(HaniWordHomophoneList.isContentWord(e("返す", "カエス", 600, value: 0)))
        XCTAssertTrue(HaniWordHomophoneList.isContentWord(e("熱い", "アツイ", 20, value: 0)))
        XCTAssertTrue(HaniWordHomophoneList.isContentWord(e("本", "ホン", 1285, value: 0)))
        XCTAssertFalse(HaniWordHomophoneList.isContentWord(e("を", "ヲ", 300, value: 0)))
        XCTAssertFalse(HaniWordHomophoneList.isContentWord(e("こと", "コト", 1310, value: 0)))
        XCTAssertFalse(HaniWordHomophoneList.isContentWord(e("田中", "タナカ", 1290, value: 0)))
        XCTAssertFalse(HaniWordHomophoneList.isContentWord(e("三", "サン", 1295, value: 0)))
    }

    func testInsertsRightAfterTheFirstOnly() {
        // 一覧の 1 番 (読み全体) にかけ、替えた全文を 2・3 番に。1 番とほかの並びは替えない
        let data = [e("本", "ホン", 1285, value: -6), e("を", "ヲ", 300, value: -1), e("返す", "カエス", 600, value: -9)]
        let first = Candidate(text: "本を返す", value: -16, composingCount: .inputCount(10), lastMid: MIDData.一般.mid, data: data)
        let kana = Candidate(text: "ほんをかえす", value: -14.5, composingCount: .inputCount(10), lastMid: MIDData.一般.mid,
                             data: [DicdataElement(word: "ほんをかえす", ruby: "ホンヲカエス", cid: CIDData.固有名詞.cid, mid: MIDData.一般.mid, value: -14.5)])
        let head = Candidate(text: "本", value: -6, composingCount: .inputCount(3), lastMid: MIDData.一般.mid, data: [data[0]])
        let table: [String: [DicdataElement]] = [
            "カエス": [e("帰す", "カエス", 600, value: -9.5), e("還す", "カエス", 600, value: -10)],
        ]
        let result = HaniWordHomophoneList.inserting([first, kana, head], reading: "ほんをかえす", margin: 3.0,
                                                     alternatives: { (table[$0.ruby] ?? []).map { [$0] } }, pathValue: Self.sum)
        XCTAssertEqual(result.candidates.map(\.text), ["本を返す", "本を帰す", "本を還す", "ほんをかえす", "本"])
        XCTAssertEqual(result.added, ["本を帰す": "hm", "本を還す": "hm"])
        // 足した候補は 1 番と同じ打った長さ・語の並びは替えた形
        XCTAssertEqual(result.candidates[1].data.map(\.word), ["本", "を", "帰す"])
        // 1 番が読み全体でないとき (頭の文節・予測が 1 番) は何もしない
        let notFull = HaniWordHomophoneList.inserting([head, first], reading: "ほんをかえす", margin: 3.0, alternatives: { (table[$0.ruby] ?? []).map { [$0] } }, pathValue: Self.sum)
        XCTAssertEqual(notFull.candidates.map(\.text), ["本", "本を返す"])
        XCTAssertTrue(notFull.added.isEmpty)
    }

    func testPullsUpAListedVariant() {
        // 数えない全文は 1 番だけ。替えた全文が一覧のもっと後ろにあれば、その候補を 2 番へ移す (Windows 版の、同音語の段が AI の 1 番のすぐ後ろにある順と同じ並び)
        let data = [e("本", "ホン", 1285, value: -6), e("を", "ヲ", 300, value: -1), e("返す", "カエス", 600, value: -9)]
        let candidate = { (text: String, ruby: String) in
            Candidate(text: text, value: -20, composingCount: .inputCount(10), lastMid: MIDData.一般.mid,
                      data: [DicdataElement(word: text, ruby: ruby, cid: CIDData.固有名詞.cid, mid: MIDData.一般.mid, value: -20)])
        }
        let first = Candidate(text: "本を返す", value: -16, composingCount: .inputCount(10), lastMid: MIDData.一般.mid, data: data)
        let listed = Candidate(text: "本を帰す", value: -17, composingCount: .inputCount(10), lastMid: MIDData.一般.mid,
                               data: [data[0], data[1], e("帰す", "カエス", 600, value: -9.5)])
        let list = [first, candidate("ほんをかえす", "ホンヲカエス"), candidate("ホンヲカエス", "ホンヲカエス"), candidate("本", "ホン"), listed]
        let table: [String: [DicdataElement]] = ["カエス": [e("帰す", "カエス", 600, value: -9.5)]]
        let alternatives = { (element: DicdataElement) in (table[element.ruby] ?? []).map { [$0] } }
        let pulled = HaniWordHomophoneList.inserting(list, reading: "ほんをかえす", margin: 3.0, alternatives: alternatives, pathValue: Self.sum)
        XCTAssertEqual(pulled.candidates.map(\.text), ["本を返す", "本を帰す", "ほんをかえす", "ホンヲカエス", "本"])
        XCTAssertEqual(pulled.added, ["本を帰す": "hmp"])
        // 同じ全文は 1 つだけ (後ろの方を移す)
        XCTAssertEqual(pulled.candidates.filter { $0.text == "本を帰す" }.count, 1)
    }

    func testTwoWordCoversAndKanaOnlyOriginals() {
        // 元の語が 語幹＋し の 1 語 (読み カンシンシ) でも、2 語 (語幹＋かなだけの語) で覆う同音語に替える。
        // 漢字 2 つの分け方・かなだけの元の語 (名詞とされた した) は替えない (自作の語の並び)
        let best = [e("感心し", "カンシンシ", 1283, value: -10), e("た", "タ", 435, value: -1)]
        let covers: [String: [[DicdataElement]]] = [
            "カンシンシ": [[e("感心", "カンシン", 1283, value: -8), e("し", "シ", 610, value: -2)],
                         [e("関心", "カンシン", 1283, value: -8.5), e("し", "シ", 610, value: -2)],
                         [e("寒", "カン", 1285, value: -8), e("心し", "シンシ", 1285, value: -2)]],
        ]
        let found = HaniWordHomophoneList.spotVariants(best, alternatives: { covers[$0.ruby] ?? [] }, pathValue: Self.sum, margin: 3.0)
        XCTAssertEqual(found.map { $0.data.map(\.word).joined() }, ["関心した"])
        XCTAssertEqual(found.first?.replacement.count, 2)
        let first = Candidate(text: "感心した", value: -11, composingCount: .inputCount(8), lastMid: MIDData.一般.mid, data: best)
        let result = HaniWordHomophoneList.inserting([first], reading: "かんしんした", margin: 3.0, alternatives: { covers[$0.ruby] ?? [] }, pathValue: Self.sum)
        XCTAssertEqual(result.added, ["関心した": "hmy"])
        let kana = [e("箱", "ハコ", 1285, value: -6), e("の", "ノ", 300, value: -1), e("した", "シタ", 1285, value: -5)]
        let nouns: [String: [[DicdataElement]]] = ["シタ": [[e("下", "シタ", 1285, value: -5.5)], [e("舌", "シタ", 1285, value: -6)]]]
        XCTAssertTrue(HaniWordHomophoneList.spotVariants(kana, alternatives: { nouns[$0.ruby] ?? [] }, pathValue: Self.sum, margin: 3.0).isEmpty)
    }

    func testSpanReplacesTheContentWordWithItsAttachedWords() {
        // 案 Z: 替える所を 自立語＋すぐ後ろの付属語 のまとまりにする。AI の切り方 (名詞＋動詞の接尾 して) のまま語だけ替えると連接が悪く線を越えるとき、
        // まとまりの読みを 3 語まで (頭の語が漢字を含み、残りがかなだけ) で覆う辞書の並びに替える (自作の語の並び。道の点は値の和に、名詞の次の接尾の動詞の悪い連接を足した物)
        let best = [e("池", "イケ", 1285, value: -6), e("で", "デ", 151, value: -1), e("感心", "カンシン", 1285, value: -8), e("して", "シテ", 883, value: -3)]
        let path = { (data: [DicdataElement]) -> PValue in
            var value = Self.sum(data)
            for (a, b) in zip(data, data.dropFirst()) where a.lcid == 1283 && b.lcid == 883 {
                value -= 10
            }
            return value
        }
        let words: [String: [[DicdataElement]]] = ["カンシン": [[e("関心", "カンシン", 1283, value: -8.5)]]]
        let spans: [String: [[DicdataElement]]] = [
            "カンシンシテ": [[e("関心", "カンシン", 1283, value: -8.5), e("し", "シ", 610, value: -1), e("て", "テ", 307, value: -1)],
                           [e("寒", "カン", 1285, value: -8), e("心して", "シンシテ", 1285, value: -4)]],
            "イケデ": [],
        ]
        // 語だけを替える形では、関心＋して の連接が悪く線 5 を越える
        XCTAssertTrue(HaniWordHomophoneList.spotVariants(best, alternatives: { words[$0.ruby] ?? [] }, pathValue: path, margin: 5.0).isEmpty)
        // まとまりで替える形では 関心＋し＋て。残りに漢字を含む分け方 (寒＋心して) は数えない
        let found = HaniWordHomophoneList.spotVariants(best, alternatives: { spans[$0.ruby] ?? [] }, pathValue: path, margin: 5.0, spans: true)
        XCTAssertEqual(found.map { $0.data.map(\.word).joined() }, ["池で関心して"])
        XCTAssertEqual(found.first?.data.map(\.word), ["池", "で", "関心", "し", "て"])
        let first = Candidate(text: "池で感心して", value: -18, composingCount: .inputCount(17), lastMid: MIDData.一般.mid, data: best)
        let result = HaniWordHomophoneList.inserting([first], reading: "いけでかんしんして", margin: 5.0, spans: true, alternatives: { spans[$0.ruby] ?? [] }, pathValue: path)
        XCTAssertEqual(result.added, ["池で関心して": "hmyz"])
    }

    func testReplacementKeepsTheMajorPartOfSpeech() {
        // 替えの頭の語の品詞の大きな分けは、元の自立語とそろえる (名詞 家 を同じ読みの動詞 言え に替えない。自作の語の並び)
        let best = [e("家", "イエ", 1285, value: -6), e("で", "デ", 151, value: -1), e("休む", "ヤスム", 600, value: -7)]
        let covers: [String: [[DicdataElement]]] = [
            "イエ": [[e("言え", "イエ", 640, value: -6.2)], [e("癒え", "イエ", 650, value: -6.5)]],
            "イエデ": [[e("言え", "イエ", 640, value: -6.2), e("で", "デ", 151, value: -1)]],
        ]
        XCTAssertTrue(HaniWordHomophoneList.spotVariants(best, alternatives: { covers[$0.ruby] ?? [] }, pathValue: Self.sum, margin: 3.0).isEmpty)
        XCTAssertTrue(HaniWordHomophoneList.spotVariants(best, alternatives: { covers[$0.ruby] ?? [] }, pathValue: Self.sum, margin: 3.0, spans: true).isEmpty)
        XCTAssertNotEqual(HaniWordHomophoneList.majorPOS(1285), HaniWordHomophoneList.majorPOS(640))
        XCTAssertEqual(HaniWordHomophoneList.majorPOS(1283), HaniWordHomophoneList.majorPOS(1285))
    }

    func testFallsBackToSpansOnlyWhenWordsFindNothing() {
        // 語だけを替える形を先にかけ、何も出なかったときだけ、まとまりで替える形をかける (自作の語の並び)
        let best = [e("池", "イケ", 1285, value: -6), e("で", "デ", 151, value: -1), e("感心", "カンシン", 1285, value: -8), e("して", "シテ", 883, value: -3)]
        let path = { (data: [DicdataElement]) -> PValue in
            var value = Self.sum(data)
            for (a, b) in zip(data, data.dropFirst()) where a.lcid == 1283 && b.lcid == 883 {
                value -= 10
            }
            return value
        }
        let words: [String: [[DicdataElement]]] = ["カンシン": [[e("関心", "カンシン", 1283, value: -8.5)]]]
        let spans: [String: [[DicdataElement]]] = [
            "カンシンシテ": [[e("関心", "カンシン", 1283, value: -8.5), e("し", "シ", 610, value: -1), e("て", "テ", 307, value: -1)]],
        ]
        var asked: [Bool] = []
        let lookup = { (element: DicdataElement, useSpans: Bool) -> [[DicdataElement]] in
            asked.append(useSpans)
            return (useSpans ? spans : words)[element.ruby] ?? []
        }
        let first = Candidate(text: "池で感心して", value: -18, composingCount: .inputCount(17), lastMid: MIDData.一般.mid, data: best)
        let fallback = HaniWordHomophoneList.insertingWithFallback([first], reading: "いけでかんしんして", margin: 5.0, alternatives: lookup, pathValue: path)
        XCTAssertTrue(fallback.usedSpans)
        XCTAssertEqual(fallback.added, ["池で関心して": "hmyz"])
        XCTAssertTrue(asked.contains(true))
        // 語だけの形で出れば、まとまりの形は引かない
        asked = []
        let plain = [e("本", "ホン", 1285, value: -6), e("を", "ヲ", 300, value: -1), e("返す", "カエス", 600, value: -9)]
        let plainFirst = Candidate(text: "本を返す", value: -16, composingCount: .inputCount(10), lastMid: MIDData.一般.mid, data: plain)
        let table: [String: [[DicdataElement]]] = ["カエス": [[e("帰す", "カエス", 600, value: -9.5)]]]
        let direct = HaniWordHomophoneList.insertingWithFallback([plainFirst], reading: "ほんをかえす", margin: 5.0,
                                                                 alternatives: { element, useSpans in asked.append(useSpans); return table[element.ruby] ?? [] },
                                                                 pathValue: Self.sum)
        XCTAssertFalse(direct.usedSpans)
        XCTAssertEqual(direct.added, ["本を帰す": "hm"])
        XCTAssertFalse(asked.contains(true))
    }

    func testReplacementHeadStartsWithKanji() {
        // 替えの頭の語は漢字で始まる物だけ (かなで始まる い＋漢字 の型の語に替えない。自作の語の並び)
        let best = [e("荷物", "ニモツ", 1285, value: -6), e("を", "ヲ", 158, value: -1), e("移送", "イソウ", 1283, value: -8), e("し", "シ", 610, value: -1),
                    e("た", "タ", 435, value: -1)]
        let words: [String: [[DicdataElement]]] = ["イソウ": [[e("い送", "イソウ", 1283, value: -8.1)], [e("位相", "イソウ", 1285, value: -8.6)]]]
        let found = HaniWordHomophoneList.spotVariants(best, alternatives: { words[$0.ruby] ?? [] }, pathValue: Self.sum, margin: 3.0)
        XCTAssertEqual(found.map { $0.data.map(\.word).joined() }, ["荷物を位相した"])
        XCTAssertTrue(HaniWordHomophoneList.startsWithKanji("位相") && !HaniWordHomophoneList.startsWithKanji("い送"))
    }

    func testReplacementHeadCoversAlmostTheSameReading() {
        // 替えの頭の語の読みは、元の自立語の読みとほぼ同じ所を覆う (どちらかがもう一方の頭で、長さの差は 1 字まで)
        XCTAssertTrue(HaniWordHomophoneList.headCovers("カンシン", "カンシン") && HaniWordHomophoneList.headCovers("カンシン", "カンシンシ"))
        XCTAssertFalse(HaniWordHomophoneList.headCovers("カン", "カンシン") || HaniWordHomophoneList.headCovers("シン", "カンシン"))
        // まとまりの形で、読みの頭のごく一部しか覆わない語 (間＋しん＋して) には替えない (自作の語の並び)
        let best = [e("池", "イケ", 1285, value: -6), e("で", "デ", 151, value: -1), e("感心", "カンシン", 1285, value: -8), e("して", "シテ", 883, value: -3)]
        let spans: [String: [[DicdataElement]]] = [
            "カンシンシテ": [[e("間", "カン", 1285, value: -6), e("しん", "シン", 1285, value: -1), e("して", "シテ", 883, value: -3)],
                           [e("関心", "カンシン", 1283, value: -8.5), e("し", "シ", 610, value: -1), e("て", "テ", 307, value: -1)]],
        ]
        let found = HaniWordHomophoneList.spotVariants(best, alternatives: { spans[$0.ruby] ?? [] }, pathValue: Self.sum, margin: 5.0, spans: true)
        XCTAssertEqual(found.map { $0.data.map(\.word).joined() }, ["池で関心して"])
    }
}

