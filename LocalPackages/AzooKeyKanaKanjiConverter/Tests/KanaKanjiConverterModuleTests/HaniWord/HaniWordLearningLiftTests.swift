//
//  HaniWordLearningLiftTests.swift
//
//  HaniWord (iPad、学習の効きすぎの根の直し): 学習の語の点を、辞書の同じ語の値＋持ち上げ (上限つき、回数で少しずつ) までに抑える (HaniWordLearningLift)。
//  例は自作 (読みと字の組だけ。値は試験のために置いた数)
//

import Foundation
@testable import KanaKanjiConverterModule
import XCTest

final class HaniWordLearningLiftTests: XCTestCase {
    /// azooKey の学習の点 (LongTermLearningMemory.valueForData と同じ式) から回数を戻せる
    func testUnitsFromLearnedValue() {
        for rubyCount in [1, 2, 4, 7] {
            for count in [1, 2, 3, 6, 20] {
                let d = 1 - Double(count) / 255
                let value = Float(-1 - 4 / Double(rubyCount) - 3 * Foundation.pow(d, 3))
                XCTAssertEqual(HaniWordLearningLift.units(fromLearnedValue: value, rubyCount: rubyCount), Float(count), accuracy: 0.05, "\(rubyCount) \(count)")
            }
        }
    }

    /// 持ち上げ: 弱め 1 回は半分、ふつう 1 回で firstLift、回数とともに増えて selectionsToMax 回で maxLift
    func testLiftGrowsWithCount() {
        let saved = (HaniWordLearningLift.firstLift, HaniWordLearningLift.maxLift, HaniWordLearningLift.selectionsToMax)
        defer { (HaniWordLearningLift.firstLift, HaniWordLearningLift.maxLift, HaniWordLearningLift.selectionsToMax) = saved }
        HaniWordLearningLift.firstLift = 1
        HaniWordLearningLift.maxLift = 2.5
        HaniWordLearningLift.selectionsToMax = 4
        let unit = Float(HaniWordLearningLift.unitsPerSelection)
        XCTAssertEqual(HaniWordLearningLift.lift(units: 0), 0)
        XCTAssertEqual(HaniWordLearningLift.lift(units: Float(HaniWordLearningLift.Strength.weak.units)), 0.5, accuracy: 1e-5)
        XCTAssertEqual(HaniWordLearningLift.lift(units: unit), 1, accuracy: 1e-5)
        XCTAssertEqual(HaniWordLearningLift.lift(units: unit * 2), 1.5, accuracy: 1e-5)
        XCTAssertEqual(HaniWordLearningLift.lift(units: unit * 4), 2.5, accuracy: 1e-5)
        XCTAssertEqual(HaniWordLearningLift.lift(units: unit * 40), 2.5, accuracy: 1e-5)
        XCTAssertGreaterThan(HaniWordLearningLift.Strength.strong.units, HaniWordLearningLift.Strength.normal.units)
        XCTAssertLessThan(HaniWordLearningLift.Strength.weak.units, HaniWordLearningLift.Strength.normal.units)
    }

    /// 同じ読み・同じ字の辞書の語がある学習の語は、辞書の値＋持ち上げまで下がる。辞書に無い学習の要素 (つないだ要素) はそのまま。今の点のほうが低ければそのまま
    func testCapLearnedValues() {
        let saved = (HaniWordLearningLift.enabled, HaniWordLearningLift.firstLift, HaniWordLearningLift.maxLift)
        defer { (HaniWordLearningLift.enabled, HaniWordLearningLift.firstLift, HaniWordLearningLift.maxLift) = saved }
        HaniWordLearningLift.enabled = true
        HaniWordLearningLift.firstLift = 1
        HaniWordLearningLift.maxLift = 2
        func learnedValue(units: Int, rubyCount: Int) -> PValue {
            PValue(-1 - 4 / Double(rubyCount) - 3 * Foundation.pow(1 - Double(units) / 255, 3))
        }
        var dictionary = DicdataElement(word: "萩", ruby: "ハギ", cid: 1291, mid: 4, value: -11)
        dictionary.metadata = []
        var learned = DicdataElement(word: "萩", ruby: "ハギ", cid: 1291, mid: 4, value: learnedValue(units: 2, rubyCount: 2))
        learned.metadata = .isLearned
        var joined = DicdataElement(word: "萩色", ruby: "ハギイロ", cid: 1291, mid: 4, value: learnedValue(units: 2, rubyCount: 4))
        joined.metadata = .isLearned
        var strongDictionary = DicdataElement(word: "脛", ruby: "ハギ", cid: 1291, mid: 4, value: -4.5)
        strongDictionary.metadata = []
        var learnedStrong = DicdataElement(word: "脛", ruby: "ハギ", cid: 1291, mid: 4, value: learnedValue(units: 2, rubyCount: 2))
        learnedStrong.metadata = .isLearned
        var elements: [(element: DicdataElement, endIndex: Lattice.LatticeIndex)] = [
            (dictionary, .surface(1)), (learned, .surface(1)), (joined, .surface(3)), (strongDictionary, .surface(1)), (learnedStrong, .surface(1)),
        ]
        DicdataStore.capLearnedValues(&elements)
        XCTAssertEqual(Float(elements[1].element.value()), -10, accuracy: 0.05)
        XCTAssertEqual(elements[2].element.value(), joined.value())
        XCTAssertEqual(elements[4].element.value(), learnedStrong.value())
        // 抑えないとき (前の形) はそのまま
        HaniWordLearningLift.enabled = false
        var untouched: [(element: DicdataElement, endIndex: Lattice.LatticeIndex)] = [(dictionary, .surface(1)), (learned, .surface(1))]
        DicdataStore.capLearnedValues(&untouched)
        XCTAssertEqual(untouched[1].element.value(), learned.value())
    }

    /// 2026-12-06: 同じ字の語が辞書に無いつないだ要素は、辞書の語で切り分けた道の値が分かれば、その値＋持ち上げまで下がる。
    /// 同じ並びの打ち直しのときの持ち上げとの差を覚え、入力の全体がその要素の読みとちょうど同じときだけ、候補を並べるときに足す
    func testCapComposedElementsAndPromoteExact() {
        let saved = (HaniWordLearningLift.enabled, HaniWordLearningLift.firstLift, HaniWordLearningLift.maxLift, HaniWordLearningLift.exactLift, HaniWordLearningLift.capsComposedElements)
        defer {
            (HaniWordLearningLift.enabled, HaniWordLearningLift.firstLift, HaniWordLearningLift.maxLift, HaniWordLearningLift.exactLift, HaniWordLearningLift.capsComposedElements) = saved
            HaniWordLearningLift.clearWithheld()
        }
        HaniWordLearningLift.enabled = true
        HaniWordLearningLift.firstLift = 1
        HaniWordLearningLift.maxLift = 4
        HaniWordLearningLift.exactLift = 4
        HaniWordLearningLift.capsComposedElements = true
        HaniWordLearningLift.clearWithheld()
        let learnedValue = PValue(-1 - 4 / 4.0 - 3 * Foundation.pow(1 - 2.0 / 255, 3))
        var joined = DicdataElement(word: "硬貨を", ruby: "コウカヲ", cid: 1285, mid: 4, value: learnedValue)
        joined.metadata = .isLearned
        var elements: [(element: DicdataElement, endIndex: Lattice.LatticeIndex)] = [(joined, .surface(3))]
        DicdataStore.capLearnedValues(&elements) { ruby, word in
            ruby == "コウカヲ" && word == "硬貨を" ? -16 : nil
        }
        XCTAssertEqual(Float(elements[0].element.value()), -15, accuracy: 0.05)
        // 切り分けられない要素 (新しい語) はそのまま
        var coined: [(element: DicdataElement, endIndex: Lattice.LatticeIndex)] = [(joined, .surface(3))]
        DicdataStore.capLearnedValues(&coined) { _, _ in nil }
        XCTAssertEqual(coined[0].element.value(), joined.value())

        let commonElement = DicdataElement(word: "効果を", ruby: "コウカヲ", cid: 1285, mid: 4, value: -14)
        let common = Candidate(text: "効果を", value: -14, composingCount: .surfaceCount(4), lastMid: 4, data: [commonElement])
        let chosen = Candidate(text: "硬貨を", value: -15, composingCount: .surfaceCount(4), lastMid: 4, data: [elements[0].element])
        // 同じ並びの打ち直し: −15 ＋ (4 − 1) が 1 番目の −14 を越えるので 1 番目に
        XCTAssertEqual(HaniWordLearningLift.promotingExactLearned([common, chosen], reading: "こうかを").first?.text, "硬貨を")
        // 1 番目の値を越えないときは 2 番目に (一覧の奥に沈めない)
        let strong = Candidate(text: "効果を", value: -5, composingCount: .surfaceCount(4), lastMid: 4, data: [commonElement])
        let filler = Candidate(text: "高価を", value: -13, composingCount: .surfaceCount(4), lastMid: 4, data: [DicdataElement(word: "高価を", ruby: "コウカヲ", cid: 1285, mid: 4, value: -13)])
        XCTAssertEqual(HaniWordLearningLift.promotingExactLearned([strong, filler, chosen], reading: "こうかを").map(\.text), ["効果を", "硬貨を", "高価を"])
        // 入力がもっと長いとき (別の文の一部) は替えない
        XCTAssertEqual(HaniWordLearningLift.promotingExactLearned([common, chosen], reading: "こうかをみる").first?.text, "効果を")
        // 学習を忘れたあとは替えない
        HaniWordLearningLift.clearWithheld()
        XCTAssertEqual(HaniWordLearningLift.promotingExactLearned([common, chosen], reading: "こうかを").first?.text, "効果を")
    }
}
