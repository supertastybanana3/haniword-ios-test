//
//  HaniWordTypableSymbolTests.swift
//  HaniWord: 1 番の候補がキーボードで打って出せる記号だけの表記 (または頭の語がそうである全文) で、同じ読みの語の候補があれば、頭の文節の候補の後ろへ下げる
//  (HaniWordCandidates.demotingTypableSymbols)。例は自作の読み
//

import Foundation
@testable import HaniWordEnglish
import KanaKanjiConverterModuleWithDefaultDictionary
import XCTest

final class HaniWordTypableSymbolTests: XCTestCase {
    /// 打って出せる記号の字: ローマ字の表の z で始まる規則の記号 (表から) と、試験で使うスライドの記号 ( ) (キーの表は KeyboardViews にあるので、ここでは 2 字だけ)
    private let symbols: Set<Character> = Set((HaniWordRomanSymbols.zPrefixedOutputs + ["(", ")"]).flatMap { Array($0) })

    private func candidate(_ text: String, _ ruby: String) -> Candidate {
        Candidate(text: text, value: -10, composingCount: .inputCount(ruby.count), lastMid: MIDData.一般.mid,
                  data: [DicdataElement(word: text, ruby: ruby, cid: CIDData.一般名詞.cid, mid: MIDData.一般.mid, value: -10)])
    }

    private func joined(_ parts: [(String, String)]) -> Candidate {
        let data = parts.map { DicdataElement(word: $0.0, ruby: $0.1, cid: CIDData.一般名詞.cid, mid: MIDData.一般.mid, value: -10) }
        return Candidate(text: parts.map(\.0).joined(), value: -20, composingCount: .inputCount(10), lastMid: MIDData.一般.mid, data: data)
    }

    func testRomanTableSymbols() {
        // z の組み合わせの記号は表から (→ ← ↑ ↓ … など)。かなを出す規則 (zz → っz) は入らない
        let outputs = HaniWordRomanSymbols.zPrefixedOutputs
        XCTAssertTrue(["→", "←", "↑", "↓", "…"].allSatisfy(outputs.contains))
        XCTAssertFalse(outputs.contains { $0.contains("っ") })
    }

    func testBracketsGoAfterTheHeadCandidates() {
        let list = [candidate("()", "カッコ"), candidate("カッコ", "カッコ"), candidate("格好", "カッコ"), candidate("括弧", "カッコ"),
                    candidate("カ", "カ"), candidate("か", "カ")]
        let placed = HaniWordCandidates.demotingTypableSymbols(list, reading: "かっこ", symbols: self.symbols)
        XCTAssertEqual(placed.map(\.text), ["カッコ", "格好", "括弧", "カ", "か", "()"])
    }

    func testArrowGoesAfterTheHeadCandidates() {
        let list = [candidate("→", "ヤジルシ"), candidate("矢印", "ヤジルシ"), candidate("やじるし", "ヤジルシ"), candidate("矢", "ヤ"), candidate("や", "ヤ")]
        let placed = HaniWordCandidates.demotingTypableSymbols(list, reading: "やじるし", symbols: self.symbols)
        XCTAssertEqual(placed.map(\.text), ["矢印", "やじるし", "矢", "や", "→"])
    }

    func testSymbolHeadedSentencesAlsoMove() {
        // 頭の語が記号だけの全文 (()付き) も、語の全文より前にあれば頭の候補の後ろへ。頭の候補が 3 つあれば 3 つ目の後ろ
        let list = [joined([("()", "カッコ"), ("付き", "ツキ")]), joined([("()", "カッコ"), ("つき", "ツキ")]),
                    joined([("カッコ", "カッコ"), ("付き", "ツキ")]), joined([("格好", "カッコ"), ("付き", "ツキ")]),
                    candidate("カッコ", "カッコ"), candidate("括弧", "カッコ"), candidate("格好", "カッコ"), candidate("か", "カ")]
        let placed = HaniWordCandidates.demotingTypableSymbols(list, reading: "かっこつき", symbols: self.symbols)
        XCTAssertEqual(placed.map(\.text), ["カッコ付き", "格好付き", "カッコ", "括弧", "格好", "()付き", "()つき", "か"])
    }

    func testOtherSymbolsAndSymbolOnlyReadingsStay() {
        // 打って出せない記号 (×・○) はそのまま
        let cross = [candidate("×", "バツ"), candidate("罰", "バツ"), candidate("バツ", "バツ")]
        XCTAssertEqual(HaniWordCandidates.demotingTypableSymbols(cross, reading: "ばつ", symbols: self.symbols).map(\.text), ["×", "罰", "バツ"])
        let circles = [candidate("○○○", "マルマルマル"), candidate("丸", "マル")]
        XCTAssertEqual(HaniWordCandidates.demotingTypableSymbols(circles, reading: "まるまるまる", symbols: self.symbols).map(\.text), ["○○○", "丸"])
        // 語の候補が無い読み (記号しか無い) は打って出せる記号でもそのまま
        let arrows = [candidate("→→", "ヤジルシヤジルシ"), candidate("矢", "ヤ")]
        XCTAssertEqual(HaniWordCandidates.demotingTypableSymbols(arrows, reading: "やじるしやじるし", symbols: self.symbols).map(\.text), ["→→", "矢"])
    }
}
