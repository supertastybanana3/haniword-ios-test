//
//  HaniWordPredictionOrderTests.swift
//  HaniWord: 予測 (読みの続きを補う候補) を、頭の文節の別の候補の 3 つ目のすぐ後ろへ回す並べ (HaniWordCandidates.placingPredictionsAfterHeads)
//

import Foundation
@testable import HaniWordEnglish
import KanaKanjiConverterModuleWithDefaultDictionary
import XCTest

final class HaniWordPredictionOrderTests: XCTestCase {
    private func candidate(_ text: String, _ ruby: String) -> Candidate {
        Candidate(text: text, value: -10, composingCount: .inputCount(5), lastMid: MIDData.一般.mid,
                  data: [DicdataElement(word: text, ruby: ruby, cid: CIDData.一般名詞.cid, mid: MIDData.一般.mid, value: -10)])
    }

    private let reading = "やまのぼり"

    func testPredictionsGoAfterTheThirdHead() {
        let list = [
            candidate("山登り", "ヤマノボリ"),
            candidate("山登り大会", "ヤマノボリタイカイ"),
            candidate("山のぼり", "ヤマノボリ"),
            candidate("山", "ヤマ"),
            candidate("山登り用品", "ヤマノボリヨウヒン"),
            candidate("山の", "ヤマノ"),
            candidate("やまのぼり", "ヤマノボリ"),
            candidate("やま", "ヤマ"),
            candidate("ヤマ", "ヤマ"),
            candidate("ヤマノボリ", "ヤマノボリ"),
        ]
        let placed = HaniWordCandidates.placingPredictionsAfterHeads(list, reading: self.reading)
        XCTAssertEqual(placed.map(\.text), ["山登り", "山のぼり", "山", "山の", "やまのぼり", "やま", "山登り大会", "山登り用品", "ヤマ", "ヤマノボリ"])
        // 1 番目は動かず、全文の候補・頭の候補の順は替わらず、どれも後ろへは下がらない
        XCTAssertEqual(placed.first?.text, list.first?.text)
        let isPrediction = { (c: Candidate) in HaniWordCandidates.reading(of: c).count > 5 }
        XCTAssertEqual(placed.filter { !isPrediction($0) }.map(\.text), list.filter { !isPrediction($0) }.map(\.text))
        for (index, item) in placed.enumerated() where !isPrediction(item) {
            XCTAssertLessThanOrEqual(index, list.firstIndex { $0.text == item.text }!, item.text)
        }
        // 予測が頭の候補の 3 つ目より前に来ない
        let thirdHead = placed.indices.filter { HaniWordCandidates.reading(of: placed[$0]).count < 5 }[2]
        XCTAssertTrue(placed.indices.filter { isPrediction(placed[$0]) }.allSatisfy { $0 > thirdHead })
    }

    /// 半角カナの全文は一番後ろ (顔文字より後ろ)。全角カタカナ・ひらがなの全文、顔文字と予測を回す決まりの置き場所は替わらない
    func testHalfwidthKanaGoesLast() {
        let list = [
            candidate("山登り", "ヤマノボリ"),
            candidate("山登り大会", "ヤマノボリタイカイ"),
            candidate("ヤマノボリ", "ヤマノボリ"),
            candidate("ﾔﾏﾉﾎﾞﾘ", "ヤマノボリ"),
            candidate("山", "ヤマ"),
            candidate("やまのぼり", "ヤマノボリ"),
            candidate("山の", "ヤマノ"),
            candidate("やま", "ヤマ"),
            candidate("(^_^)", "ヤマノボリ"),
        ]
        // キーボードと同じ順: 予測を回す → 顔文字を下へ → 半角カナを最後へ
        let before = HaniWordKaomoji.movingToEnd(HaniWordCandidates.placingPredictionsAfterHeads(list, reading: self.reading))
        let placed = HaniWordCandidates.movingHalfwidthKanaToEnd(before, reading: self.reading)
        XCTAssertEqual(placed.map(\.text), ["山登り", "ヤマノボリ", "山", "やまのぼり", "山の", "やま", "山登り大会", "(^_^)", "ﾔﾏﾉﾎﾞﾘ"])
        XCTAssertEqual(placed.last?.text, "ﾔﾏﾉﾎﾞﾘ")
        // 半角カナのほかの並びは、半角カナを回す前と同じ
        XCTAssertEqual(placed.dropLast().map(\.text), before.filter { $0.text != "ﾔﾏﾉﾎﾞﾘ" }.map(\.text))
        // 1 番目は動かさない (読みの違う 1 番目でも、半角カナの全文でも)
        let firstHalf = [candidate("ﾔﾏﾉﾎﾞﾘ", "ヤマノボリ"), candidate("山登り", "ヤマノボリ"), candidate("山", "ヤマ")]
        XCTAssertEqual(HaniWordCandidates.movingHalfwidthKanaToEnd(firstHalf, reading: self.reading).map(\.text), firstHalf.map(\.text))
        // 半角カナでも読みが全文でない候補 (頭の文節) は動かさない
        let headHalf = [candidate("山登り", "ヤマノボリ"), candidate("ﾔﾏ", "ヤマ"), candidate("山", "ヤマ")]
        XCTAssertEqual(HaniWordCandidates.movingHalfwidthKanaToEnd(headHalf, reading: self.reading).map(\.text), headHalf.map(\.text))
    }

    func testFirstStaysAndFewHeads() {
        // 1 番目が予測でも動かさない
        let first = [candidate("山登り大会", "ヤマノボリタイカイ"), candidate("山登り用品", "ヤマノボリヨウヒン"), candidate("山登り", "ヤマノボリ"), candidate("山", "ヤマ")]
        XCTAssertEqual(HaniWordCandidates.placingPredictionsAfterHeads(first, reading: self.reading).map(\.text), ["山登り大会", "山登り", "山", "山登り用品"])
        // 頭の候補が 3 つ無ければ最後の頭の候補の後ろ、1 つも無ければ一覧の終わり
        let oneHead = [candidate("山登り", "ヤマノボリ"), candidate("山登り大会", "ヤマノボリタイカイ"), candidate("山", "ヤマ"), candidate("山のぼり", "ヤマノボリ")]
        XCTAssertEqual(HaniWordCandidates.placingPredictionsAfterHeads(oneHead, reading: self.reading).map(\.text), ["山登り", "山", "山登り大会", "山のぼり"])
        let noHead = [candidate("山登り", "ヤマノボリ"), candidate("山登り大会", "ヤマノボリタイカイ"), candidate("山のぼり", "ヤマノボリ")]
        XCTAssertEqual(HaniWordCandidates.placingPredictionsAfterHeads(noHead, reading: self.reading).map(\.text), ["山登り", "山のぼり", "山登り大会"])
        // 予測が無ければそのまま
        let plain = [candidate("山登り", "ヤマノボリ"), candidate("山", "ヤマ"), candidate("山のぼり", "ヤマノボリ")]
        XCTAssertEqual(HaniWordCandidates.placingPredictionsAfterHeads(plain, reading: self.reading).map(\.text), plain.map(\.text))
    }
}
