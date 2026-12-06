//
//  HaniWordConjugationRowBackoffTests.swift
//
//  HaniWord (iPad): 品詞の連接の表の、自立の動詞の活用の行ごとのまばらさを埋める控え (ConjugationRowBackoff) と、
//  意味の連接を出やすさで割る形にするつまみ (DicdataStore.centeredMMValues、既定は切)。
//

@testable import KanaKanjiConverterModule
import XCTest

final class HaniWordConjugationRowBackoffTests: XCTestCase {
    /// 五段・ラ行 の基本形 (772) だけがよく続く左の品詞の行で、ほかの行の基本形 (五段・タ行 738・五段・カ行 679) が、まとまりの控えまで上がる
    func testSparseRowsAreRaisedToTheGroupBackoff() {
        var line = [PValue](repeating: -20, count: 1319)
        line[772] = -2
        ConjugationRowBackoff.apply(to: &line)
        // 元の点の方が高い組は替わらない
        XCTAssertEqual(line[772], -2, accuracy: 0.001)
        // log(exp(-2) + わずか) + log 割合。割合は 1 より小さいので -2 より下、-20 よりずっと上
        XCTAssertGreaterThan(line[738], -8)
        XCTAssertLessThan(line[738], -2)
        XCTAssertGreaterThan(line[679], -8)
        XCTAssertLessThan(line[679], -2)
        // まとまりの外 (名詞・一般 1285、接尾の動詞 868、非自立の動詞の基本形 919) は替わらない
        XCTAssertEqual(line[1285], -20)
        XCTAssertEqual(line[868], -20)
        XCTAssertEqual(line[919], -20)
        // 別の活用形のまとまり (連用形 743) には、基本形の点は移らない (どれも -20 のまま: 控えは -20 + log 割合 で元より低い)
        XCTAssertEqual(line[743], -20)
    }

    func testBackoffNeverLowersAValue() {
        var line = (0 ..< 1319).map { PValue(-3 - Float($0 % 17)) }
        let before = line
        ConjugationRowBackoff.apply(to: &line)
        for (a, b) in zip(before, line) {
            XCTAssertGreaterThanOrEqual(b, a)
        }
    }

    func testBackoffCanBeTurnedOff() {
        // 既定はオン。切れば控えを当てない
        XCTAssertTrue(ConjugationRowBackoff.isEnabled)
        ConjugationRowBackoff.isEnabled = false
        defer { ConjugationRowBackoff.isEnabled = true }
        var line = [PValue](repeating: -20, count: 1319)
        line[772] = -2
        ConjugationRowBackoff.apply(to: &line)
        XCTAssertEqual(line[738], -20)
    }

    /// 意味の連接のつまみ: 割合 0 はそのまま。1 にすると、どの前の分けからも同じ出やすさの後ろの分けは 0 になる
    func testCenteredMMValues() {
        let midCount = 502
        var values = [Float](repeating: -6, count: midCount * midCount)
        // 後ろの分け 7 は、前の分け 3 からだけ出やすい
        values[3 * midCount + 7] = -1
        XCTAssertEqual(DicdataStore.centeredMMValues(values, midCount: midCount, ratio: 0), values)
        let centered = DicdataStore.centeredMMValues(values, midCount: midCount, ratio: 1)
        XCTAssertEqual(centered[10 * midCount + 20], 0, accuracy: 0.01)
        XCTAssertGreaterThan(centered[3 * midCount + 7], 4)
        XCTAssertLessThan(centered[4 * midCount + 7], 0)
    }
}
