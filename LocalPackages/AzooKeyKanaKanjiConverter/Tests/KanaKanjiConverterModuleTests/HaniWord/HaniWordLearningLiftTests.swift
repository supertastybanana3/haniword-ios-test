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

    /// 動詞の、字も読みも同じ 2 つの形 (五段の 仮定形 と 命令形、一段の 未然形 と 連用形) は、それだけで選んだら、それだけで終わる形で覚える
    func testFormsSelectedAloneAreLearnedAsSentenceFinal() {
        let saved = (HaniWordLearningLift.enabled, HaniWordLearningLift.holdsBackDanglingForms)
        defer {
            (HaniWordLearningLift.enabled, HaniWordLearningLift.holdsBackDanglingForms) = saved
            HaniWordLearningLift.clearWithheld()
        }
        HaniWordLearningLift.enabled = true
        HaniWordLearningLift.holdsBackDanglingForms = true
        func element(_ word: String, _ ruby: String, _ cid: Int) -> DicdataElement {
            DicdataElement(word: word, ruby: ruby, cid: cid, mid: 4, value: -9)
        }
        // 咲け 675 → 685、並べ (一段) 622 → 625。終わりの語の右の品詞だけを替え、続きの語がある形・終われる形は替えない
        XCTAssertEqual(HaniWordLearningLift.learnedAsSelected([element("もう", "モウ", 1281), element("咲け", "サケ", 675)]).map(\.rcid), [1281, 685])
        XCTAssertEqual(HaniWordLearningLift.learnedAsSelected([element("並べ", "ナラベ", 622)]).map(\.rcid), [625])
        XCTAssertEqual(HaniWordLearningLift.learnedAsSelected([element("並べ", "ナラベ", 622)]).map(\.lcid), [622])
        XCTAssertEqual(HaniWordLearningLift.learnedAsSelected([element("咲け", "サケ", 675), element("ば", "バ", 318)]).map(\.rcid), [675, 318])
        XCTAssertEqual(HaniWordLearningLift.learnedAsSelected([element("咲い", "サイ", 687)]).map(\.rcid), [687])
        XCTAssertTrue(HaniWordLearningLift.learnedAsSelected([]).isEmpty)

        // 「咲けば」と「咲け」の両方で覚えていれば、辞書の 仮定形 の候補でも 1 番目に置く。「咲けば」だけなら 2 番目まで
        let top = Candidate(text: "ほか", value: -7, composingCount: .surfaceCount(2), lastMid: 4, data: [element("ほか", "サケ", 1285)])
        let filler = Candidate(text: "べつ", value: -7.5, composingCount: .surfaceCount(2), lastMid: 4, data: [element("べつ", "サケ", 1285)])
        let chosen = Candidate(text: "咲け", value: -8, composingCount: .surfaceCount(2), lastMid: 4, data: [element("咲け", "サケ", 675)])
        let key = "サケ\t咲け"
        HaniWordLearningLift.clearWithheld()
        HaniWordLearningLift.noteWithheld(key: key, amount: 3, isDangling: true)
        XCTAssertEqual(HaniWordLearningLift.promotingExactLearned([top, filler, chosen], reading: "さけ").map(\.text), ["ほか", "咲け", "べつ"])
        HaniWordLearningLift.noteWithheld(key: key, amount: 3)
        HaniWordLearningLift.noteWithheld(key: key, amount: 0, isDangling: true)
        XCTAssertEqual(HaniWordLearningLift.promotingExactLearned([top, filler, chosen], reading: "さけ").map(\.text), ["咲け", "ほか", "べつ"])
    }

    /// 後ろに た・ない・ば などが要る形 (咲い・咲か・咲け) の学習の語: 入力の終わりに来たときは持ち上げを引き、同じ読みの打ち直しでも 1 番目には置かない。
    /// 終わりに置ける形 (名詞・連用形・基本形) は今までどおり
    func testLearnedFormsThatNeedAFollowingWord() {
        let saved = (HaniWordLearningLift.enabled, HaniWordLearningLift.firstLift, HaniWordLearningLift.maxLift, HaniWordLearningLift.exactLift, HaniWordLearningLift.holdsBackDanglingForms)
        defer {
            (HaniWordLearningLift.enabled, HaniWordLearningLift.firstLift, HaniWordLearningLift.maxLift, HaniWordLearningLift.exactLift, HaniWordLearningLift.holdsBackDanglingForms) = saved
            HaniWordLearningLift.clearWithheld()
        }
        HaniWordLearningLift.enabled = true
        HaniWordLearningLift.firstLift = 1
        HaniWordLearningLift.maxLift = 4
        HaniWordLearningLift.exactLift = .infinity
        HaniWordLearningLift.holdsBackDanglingForms = true
        let learnedValue = PValue(-1 - 4 / 2.0 - 3 * Foundation.pow(1 - 2.0 / 255, 3))
        // 咲い (連用タ接続 687)・咲か (未然形 683)・咲け (仮定形 675) は後ろの語が要る。咲き (連用形 689)・名詞 (1285) は要らない
        for (word, ruby, cid, needs) in [("咲い", "サイ", 687, true), ("咲か", "サカ", 683, true), ("咲け", "サケ", 675, true), ("咲き", "サキ", 689, false), ("際", "サイ", 1285, false)] {
            HaniWordLearningLift.clearWithheld()
            let dictionary = DicdataElement(word: word, ruby: ruby, cid: cid, mid: 4, value: -9)
            var learned = DicdataElement(word: word, ruby: ruby, cid: cid, mid: 4, value: learnedValue)
            learned.metadata = .isLearned
            var elements: [(element: DicdataElement, endIndex: Lattice.LatticeIndex)] = [(dictionary, .surface(1)), (learned, .surface(1))]
            DicdataStore.capLearnedValues(&elements)
            // 格子の節の点は今までどおり 1 回分だけ持ち上がる (た が続けばこの点でつながる)
            XCTAssertEqual(Float(elements[1].element.value()), -8, accuracy: 0.05, word)
            XCTAssertEqual(HaniWordLearningLift.needsFollowingWord(learned), needs, word)
            XCTAssertEqual(Float(HaniWordLearningLift.danglingLift(of: elements[1].element)), needs ? 1 : 0, accuracy: 0.05, word)
            XCTAssertEqual(HaniWordLearningLift.danglingLift(of: dictionary), 0, word)

            let top = Candidate(text: "ほか", value: -7, composingCount: .surfaceCount(2), lastMid: 4, data: [DicdataElement(word: "ほか", ruby: ruby, cid: 1285, mid: 4, value: -7)])
            let filler = Candidate(text: "べつ", value: -7.5, composingCount: .surfaceCount(2), lastMid: 4, data: [DicdataElement(word: "べつ", ruby: ruby, cid: 1285, mid: 4, value: -7.5)])
            let chosen = Candidate(text: word, value: needs ? -9 : -8, composingCount: .surfaceCount(2), lastMid: 4, data: [elements[1].element])
            let order = HaniWordLearningLift.promotingExactLearned([top, filler, chosen], reading: ruby).map(\.text)
            XCTAssertEqual(order, needs ? ["ほか", word, "べつ"] : [word, "ほか", "べつ"], word)
        }
        // それだけで文が終わる形は対象に入れない: たら (433)・なら (452)・だろ (455)・でしょ (463)、動詞の 仮定縮約 (677)・命令ｙｏ (642)
        for cid in [433, 452, 455, 463, 677, 642] {
            XCTAssertFalse(HaniWordLearningLift.needsFollowingWord(DicdataElement(word: "例", ruby: "レイ", cid: cid, mid: 4, value: -9)), "\(cid)")
        }
        // 切ったときは前の形 (打ち直しとみなして 1 番目へ)
        HaniWordLearningLift.holdsBackDanglingForms = false
        HaniWordLearningLift.clearWithheld()
        let dictionary = DicdataElement(word: "咲い", ruby: "サイ", cid: 687, mid: 4, value: -9)
        var learned = DicdataElement(word: "咲い", ruby: "サイ", cid: 687, mid: 4, value: learnedValue)
        learned.metadata = .isLearned
        var elements: [(element: DicdataElement, endIndex: Lattice.LatticeIndex)] = [(dictionary, .surface(1)), (learned, .surface(1))]
        DicdataStore.capLearnedValues(&elements)
        XCTAssertEqual(HaniWordLearningLift.danglingLift(of: elements[1].element), 0)
        let top = Candidate(text: "ほか", value: -7, composingCount: .surfaceCount(2), lastMid: 4, data: [DicdataElement(word: "ほか", ruby: "サイ", cid: 1285, mid: 4, value: -7)])
        let chosen = Candidate(text: "咲い", value: -8, composingCount: .surfaceCount(2), lastMid: 4, data: [elements[1].element])
        XCTAssertEqual(HaniWordLearningLift.promotingExactLearned([top, chosen], reading: "さい").first?.text, "咲い")
    }

    /// 同じ字の候補をまとめるとき: 残すほう (値の高いほう) に学習の印が無く、もう一方にあれば、中身は印のあるほう・値は高いほう。字と値は替わらない
    func testMergingSameTextKeepsLearnedMark() {
        let saved = HaniWordLearningLift.enabled
        defer { HaniWordLearningLift.enabled = saved }
        HaniWordLearningLift.enabled = true
        let noun = DicdataElement(word: "港", ruby: "ミナト", cid: 1285, mid: 4, value: -9)
        let particle = DicdataElement(word: "を", ruby: "ヲ", cid: 200, mid: 4, value: -2)
        var joined = DicdataElement(word: "港を", ruby: "ミナトヲ", lcid: 1285, rcid: 1285, mid: 4, value: -11.5)
        joined.metadata = .isLearned
        let path = Candidate(text: "港を", value: -12, composingCount: .surfaceCount(4), lastMid: 4, data: [noun, particle])
        let learned = Candidate(text: "港を", value: -12.5, composingCount: .surfaceCount(4), lastMid: 4, data: [joined])
        for merged in [HaniWordLearningLift.mergingSameText(path, learned), HaniWordLearningLift.mergingSameText(learned, path)] {
            XCTAssertEqual(merged.text, "港を")
            XCTAssertEqual(merged.value, path.value)
            XCTAssertTrue(merged.data.contains { $0.metadata.contains(.isLearned) })
        }
        // 学習の候補のほうが値が高ければ、そのまま学習の候補
        let strong = Candidate(text: "港を", value: -11, composingCount: .surfaceCount(4), lastMid: 4, data: [joined])
        XCTAssertEqual(HaniWordLearningLift.mergingSameText(path, strong), strong)
        // 読みが違う候補どうし (同じ字でも) は、中身を入れ替えない
        var other = DicdataElement(word: "港を", ruby: "コウヲ", lcid: 1285, rcid: 1285, mid: 4, value: -13)
        other.metadata = .isLearned
        let otherReading = Candidate(text: "港を", value: -13, composingCount: .surfaceCount(3), lastMid: 4, data: [other])
        XCTAssertEqual(HaniWordLearningLift.mergingSameText(path, otherReading), path)
        // 抑えないとき (前の形) は今までどおり値の高いほう
        HaniWordLearningLift.enabled = false
        XCTAssertEqual(HaniWordLearningLift.mergingSameText(path, learned), path)
    }

    /// 飾り文字の見分け: 数学用英数字が交ざる語は当たり。ℝ・ℂ などだけの語は、読みが英字のときだけ (かなで読む記号は残す)
    func testDecoratedLatinDetection() {
        func element(_ word: String, _ ruby: String) -> DicdataElement {
            DicdataElement(word: word, ruby: ruby, cid: CIDData.固有名詞.cid, mid: MIDData.一般.mid, value: -10)
        }
        for (word, ruby) in [("𝐁𝐎𝐋𝐃", "BOLD"), ("𝑎ℎ", "ah"), ("𝟏𝟐", "12"), ("ℂ", "C"), ("𝐏𝐂に", "PCニ")] {
            XCTAssertTrue(DicdataStore.isDecoratedLatin(element(word, ruby)), word)
        }
        for (word, ruby) in [("BOLD", "BOLD"), ("ＢＯＬＤ", "BOLD"), ("ℝ", "ジッスウ"), ("数学", "スウガク"), ("α", "アルファ"), ("™", "tm"), ("", "")] {
            XCTAssertFalse(DicdataStore.isDecoratedLatin(element(word, ruby)), word)
        }
    }
}
