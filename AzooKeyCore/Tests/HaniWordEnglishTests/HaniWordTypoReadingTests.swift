//
//  HaniWordTypoReadingTests.swift
//  HaniWord: 打ち間違いの直しを読みの自然さで選ぶ所 (HaniWordTypoReading) の、替え方の出し方と選び方を確かめる (AI の計算はしない)
//

import Foundation
@testable import HaniWordEnglish
import KanaKanjiConverterModuleWithDefaultDictionary
import XCTest

final class HaniWordTypoReadingTests: XCTestCase {
    private let model = HaniWordSpatialModel.standard(landscape: false)

    private func center(_ typed: String) -> [HaniWordTouchPoint?] {
        typed.map { _ in HaniWordTouchPoint.zero }
    }

    private func entries(_ typed: String, pendingTail: String = "") -> HaniWordTypoReading.EntryList {
        var list = HaniWordTypoReading.EntryList(original: HaniWordTypo.composing(typed).convertTarget)
        for alternative in HaniWordTypoReading.alternatives(typed: typed, touches: self.center(typed), model: self.model, pendingTail: pendingTail) {
            list.add(alternative, input: HaniWordTypo.composing(alternative.typed))
        }
        return list
    }

    private func readings(_ typed: String, pendingTail: String = "") -> [String] {
        self.entries(typed, pendingTail: pendingTail).entries.map(\.reading)
    }

    func testReadableMistakesHaveTheIntendedReading() {
        // となりの母音 (i の代わりに u)・2 字の順・母音の打ち忘れ・子音の打ち忘れ
        XCTAssertTrue(self.readings("ikumono").contains("いきもの"))
        XCTAssertTrue(self.readings("hikuoki").contains("ひこうき"))
        XCTAssertTrue(self.readings("enptu").contains("えんぴつ"))
        XCTAssertTrue(self.readings("kaaduke").contains("かたづけ"))
    }

    func testOmissions() {
        let typed = { (text: String) in HaniWordTypoReading.omissions(text).map(\.typed) }
        // 子音が続く所に母音を足す。読めない字が減らない物は出さない
        XCTAssertEqual(typed("enptu"), ["enpatu", "enpitu", "enputu", "enpetu", "enpotu"])
        // 母音が続く所に子音を足す (や行は あ・う・お の前、わ行は あ・お の前だけ)
        XCTAssertEqual(typed("kai").count, 12)
        XCTAssertTrue(typed("kau").contains("kayu"))
        XCTAssertFalse(typed("kau").contains("kawu"))
        // っ の重なり・tch は打ち忘れではない
        XCTAssertEqual(typed("kitte"), [])
        XCTAssertEqual(typed("matcha"), [])
        // 読めるローマ字の中の子音の続き (しゃ など) には、足しても読めない字が減らないが、読める列なら出す
        XCTAssertTrue(typed("sha").contains("suha"))
    }

    func testDoubleNAndTrailingNAreNotMade() {
        for reading in self.readings("sanpomichi") + self.readings("kanban") {
            XCTAssertFalse(reading.contains("んん"), reading)
        }
        for entry in self.entries("kanban").entries where entry.alternative.kind != .substitution {
            XCTAssertTrue(entry.alternative.typed.hasSuffix("n"), entry.alternative.typed)
        }
    }

    func testEntriesAreUniqueAndKeepTheirInputs() {
        let list = self.entries("hikuoki")
        XCTAssertEqual(Set(list.entries.map(\.reading)).count, list.entries.count)
        XCTAssertFalse(list.entries.map(\.reading).contains("ひくおき"))
        XCTAssertEqual(list.inputs.map(\.convertTarget), list.entries.map(\.reading))
    }

    func testPendingTailIsNotReplaced() {
        for entry in self.entries("tukuek", pendingTail: "k").entries {
            XCTAssertTrue(entry.alternative.typed.hasSuffix("k"), entry.alternative.typed)
        }
    }

    private func entry(_ typed: String, spatial: Double, timing: Double = 0) -> HaniWordTypoReading.Entry {
        .init(alternative: HaniWordTypoAlternative(typed: typed, index: 0, from: "a", to: "b", spatial: spatial, readableGain: 0, timing: timing), reading: typed)
    }

    func testChooseNeedsTheLineAndTheLead() {
        let entries = [self.entry("a", spatial: -2), self.entry("b", spatial: -1), self.entry("c", spatial: -6)]
        let line = HaniWordTypoReading.line
        let lead = HaniWordTypoReading.lead
        func confident(_ gains: [(index: Int, gain: Double)], latin: Bool = false) -> Bool? {
            HaniWordTypoReading.choose(entries, gains: gains, containsLatin: latin)?.confident
        }
        // 差と位置の点の和で比べる
        XCTAssertEqual(HaniWordTypoReading.choose(entries, gains: [(0, line + 2), (1, 0), (2, -3)], containsLatin: false)?.entry, entries[0])
        XCTAssertEqual(confident([(0, line + 2), (1, 0), (2, -3)]), true)
        // 線に届かなければ、1 番目でなく 2 番目に添える
        XCTAssertEqual(confident([(0, line + 1.9), (1, 0)]), false)
        // 2 番目と近いときも同じ
        XCTAssertEqual(confident([(0, line + 2), (1, line + 1 - lead + 0.1)]), false)
        XCTAssertEqual(confident([(0, line + 2), (1, line + 1 - lead)]), true)
        // 英字の語を含む入力は線が高い
        XCTAssertEqual(confident([(0, line + 2)], latin: true), false)
        XCTAssertEqual(confident([(0, HaniWordTypoReading.latinLine + 2)], latin: true), true)
    }

    func testChooseReturnsNothingBelowTheSecondLine() {
        let entries = [self.entry("a", spatial: -2), self.entry("b", spatial: -1)]
        let line = HaniWordTypoReading.secondLine + 2
        XCTAssertEqual(HaniWordTypoReading.choose(entries, gains: [(0, line)], containsLatin: false)?.confident, false)
        XCTAssertNil(HaniWordTypoReading.choose(entries, gains: [(0, line - 0.1)], containsLatin: false))
        // 2 番目とほとんど同じなら、どちらとも言えない
        XCTAssertNil(HaniWordTypoReading.choose(entries, gains: [(0, line), (1, line - 1.5)], containsLatin: false))
        XCTAssertNil(HaniWordTypoReading.choose(entries, gains: [(0, line)], containsLatin: true))
        XCTAssertEqual(HaniWordTypoReading.choose(entries, gains: [(0, HaniWordTypoReading.secondLatinLine + 2)], containsLatin: true)?.confident, false)
        // 計算できなかった物・番号の外れた物は使わない
        XCTAssertNil(HaniWordTypoReading.choose(entries, gains: [(0, .nan), (7, 99)], containsLatin: false))
        XCTAssertNil(HaniWordTypoReading.choose(entries, gains: [], containsLatin: false))
    }

    func testTimingIsCounted() {
        let entries = [self.entry("a", spatial: -5, timing: 2)]
        XCTAssertEqual(HaniWordTypoReading.choose(entries, gains: [(0, 20)], containsLatin: false)?.score, 17)
    }
}
