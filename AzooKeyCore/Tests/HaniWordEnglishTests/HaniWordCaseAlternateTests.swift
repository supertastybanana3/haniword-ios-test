//
//  HaniWordCaseAlternateTests.swift
//  HaniWord: 英字の語の大文字小文字のもう一方の形を一覧の 2〜3 番に出す決まり (HaniWordCaseAlternate)。
//  例は Windows 版の case_alternate_goes_second_or_third (c6dcf49) と同じ自作の語 (Trevlin)。iPad のシミュレーターと Linux の両方で流す
//

@testable import HaniWordEnglish
import XCTest

final class HaniWordCaseAlternateTests: XCTestCase {
    private let alternates = [HaniWordAutoEnglish.CaseAlternate(shown: "Trevlin", other: "trevlin")]

    func testAlternateTextReplacesTheFirstWholeWord() {
        XCTAssertEqual(HaniWordCaseAlternate.alternateText(head: "Trevlinで", alternates: self.alternates)?.text, "trevlinで")
        // 1 語の一部 (Trevlins) や、頭に入れた形が無い候補には作らない
        XCTAssertNil(HaniWordCaseAlternate.alternateText(head: "Trevlinsで", alternates: self.alternates))
        // 数字のすぐ後ろの語も替える (数字は語の外。Windows 版 f4daadc)
        XCTAssertEqual(HaniWordCaseAlternate.alternateText(head: "3Trevlinで", alternates: self.alternates)?.text, "3trevlinで")
        XCTAssertNil(HaniWordCaseAlternate.alternateText(head: "とれぶりんで", alternates: self.alternates))
        XCTAssertEqual(HaniWordCaseAlternate.alternateText(head: "新しいTrevlinの", alternates: self.alternates)?.text, "新しいtrevlinの")
    }

    func testPlacingSecondOrThird() {
        let place = { (list: [String], keep: Bool) in
            HaniWordCaseAlternate.placing(list, alternate: "trevlinで", keepSecond: keep, text: { $0 })
        }
        XCTAssertEqual(place(["Trevlinで", "Trevlin手", "トレブリンで", "trevlinで"], false), ["Trevlinで", "trevlinで", "Trevlin手", "トレブリンで"])
        XCTAssertEqual(place(["Trevlinで", "Trevlin手", "トレブリンで", "trevlinで"], true), ["Trevlinで", "Trevlin手", "trevlinで", "トレブリンで"])
        // 3 番以内にもうあれば動かさない。1 番目は替えない
        XCTAssertEqual(place(["trevlinで", "Trevlinで", "x"], false), ["trevlinで", "Trevlinで", "x"])
        // 一覧が短ければ後ろ
        XCTAssertEqual(place(["Trevlinで"], true), ["Trevlinで", "trevlinで"])
    }

    func testPlanDecodesCaseAlternates() {
        let plan = HaniWordAutoEnglish.decode("english=1\nDTrevlin\nRde\nCTrevlin\ttrevlin")
        XCTAssertEqual(plan?.pieces, [.direct("Trevlin"), .roman("de")])
        XCTAssertEqual(plan?.caseAlternates, self.alternates)
        // もう一方の形の行が無ければ空
        XCTAssertEqual(HaniWordAutoEnglish.decode("english=1\nDabc")?.caseAlternates, [])
    }
}
