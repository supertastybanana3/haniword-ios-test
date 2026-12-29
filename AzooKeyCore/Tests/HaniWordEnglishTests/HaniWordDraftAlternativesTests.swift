//
//  HaniWordDraftAlternativesTests.swift
//  HaniWord: AI の清書の一覧に、辞書だけの変換の一覧にあった全文を 2 つまで足す (HaniWordDraftAlternatives)。語の並びは自作
//

import Foundation
@testable import HaniWordEnglish
import KanaKanjiConverterModuleWithDefaultDictionary
import XCTest

final class HaniWordDraftAlternativesTests: XCTestCase {
    private func c(_ words: [(String, String)], value: Float, lcid: Int = 1285) -> Candidate {
        let data = words.enumerated().map { index, word in
            DicdataElement(word: word.0, ruby: word.1, lcid: lcid, rcid: lcid, mid: MIDData.一般.mid, value: PValue(index == 0 ? value : 0))
        }
        return Candidate(text: words.map(\.0).joined(), value: PValue(value), composingCount: .surfaceCount(words.map(\.1.count).reduce(0, +)), lastMid: MIDData.一般.mid, data: data)
    }

    private static func sum(_ data: [DicdataElement]) -> PValue {
        PValue(data.reduce(Float(0)) { $0 + Float($1.value()) })
    }

    private let reading = "ここではきものをぬぐ"
    private var refined: [Candidate] {
        [
            c([("ここで", "ココデ"), ("履物を", "ハキモノヲ"), ("脱ぐ", "ヌグ")], value: -40),
            c([("ここで", "ココデ")], value: -10),
            c([("個々", "ココ")], value: -9),
            c([("ココデハキモノヲヌグ", "ココデハキモノヲヌグ")], value: -14, lcid: 1288),
        ]
    }

    private func texts(_ draft: [Candidate], refined: [Candidate]? = nil, limit: Int = 2) -> [String] {
        HaniWordDraftAlternatives.inserting(refined ?? self.refined, draft: draft, reading: self.reading, limit: limit, margin: 2.0, pathValue: Self.sum).map(\.text)
    }

    func testAddsOtherSegmentationsRightAfterTheWholeSentences() {
        let other = c([("ここでは", "ココデハ"), ("着物を", "キモノヲ"), ("脱ぐ", "ヌグ")], value: -41)
        let kana = c([("ここで", "ココデ"), ("はきものを", "ハキモノヲ"), ("脱ぐ", "ヌグ")], value: -41.5)
        let third = c([("ここでは", "ココデハ"), ("着物を", "キモノヲ"), ("ぬぐ", "ヌグ")], value: -41.8)
        // 1 番は替えず、頭の文節の候補より前に。2 つまで
        XCTAssertEqual(self.texts([refined[0], other, kana, third]),
                       ["ここで履物を脱ぐ", "ここでは着物を脱ぐ", "ここではきものを脱ぐ", "ここで", "個々", "ココデハキモノヲヌグ"])
        XCTAssertEqual(self.texts([other], limit: 0), refined.map(\.text))
        // AI の一覧の後ろの方にもう居る全文は、前へ上げて 1 つだけ
        XCTAssertEqual(self.texts([other], refined: refined + [other]),
                       ["ここで履物を脱ぐ", "ここでは着物を脱ぐ", "ここで", "個々", "ココデハキモノヲヌグ"])
    }

    func testMarginIsIgnoredOnlyForTheFirstOfTheDraft() {
        let far = c([("ここでは", "ココデハ"), ("木物を", "キモノヲ"), ("脱ぐ", "ヌグ")], value: -46)
        XCTAssertEqual(self.texts([refined[0], far]), refined.map(\.text))
        XCTAssertEqual(self.texts([far, refined[0]])[1], "ここでは木物を脱ぐ")
    }

    func testSkipsLiteralsPredictionsAndLatin() {
        let literals = [
            c([("ここではきものをぬぐ", "ココデハキモノヲヌグ")], value: -14, lcid: 1288),
            c([("ｺｺﾃﾞﾊｷﾓﾉｦﾇｸﾞ", "ココデハキモノヲヌグ")], value: -15, lcid: 1288),
            c([("ここで", "ココデ"), ("履物を", "ハキモノヲ"), ("脱ぐな", "ヌグナ")], value: -40),
            c([("ここでは", "ココデハ"), ("KIMONOを", "キモノヲ"), ("脱ぐ", "ヌグ")], value: -40),
        ]
        XCTAssertEqual(self.texts(literals), refined.map(\.text))
        // 前の読みの一覧が残っていても、読みの違う物は足さない。1 番が全文でなければ何もしない
        XCTAssertEqual(self.texts([c([("ここでは", "ココデハ"), ("着物", "キモノ")], value: -20)]), refined.map(\.text))
        let other = c([("ここでは", "ココデハ"), ("着物を", "キモノヲ"), ("脱ぐ", "ヌグ")], value: -41)
        XCTAssertEqual(self.texts([other], refined: Array(refined.dropFirst())), refined.dropFirst().map(\.text))
        XCTAssertEqual(self.texts([other], refined: []), [])
    }
}
