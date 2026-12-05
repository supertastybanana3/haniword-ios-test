//
//  HaniWordKaomojiOrderTests.swift
//  HaniWord: 読みがちょうど同じ最初の候補を選ぶ所 (ライブ変換・AI の変換の 1 つ目・1 番目に上げる候補) で、顔文字を交ぜた候補を飛ばすか。
//  iPad のシミュレーターと Linux の両方で流す
//

import Foundation
@testable import HaniWordEnglish
import KanaKanjiConverterModuleWithDefaultDictionary
import XCTest

final class HaniWordKaomojiOrderTests: XCTestCase {
    private func candidate(_ words: [(String, String)], cid: Int = CIDData.一般名詞.cid) -> Candidate {
        let data = words.map { DicdataElement(word: $0.0, ruby: $0.1, cid: cid, mid: MIDData.一般.mid, value: -10) }
        return Candidate(text: words.map(\.0).joined(), value: -10, composingCount: .surfaceCount(data.map(\.ruby).joined().count), lastMid: MIDData.一般.mid, data: data)
    }

    func testExactReadingSkipsKaomoji() {
        let list = [candidate([("^^;", "アセ")]), candidate([("汗", "アセ")]), candidate([("あせ", "アセ")])]
        XCTAssertEqual(HaniWordCandidates.firstExactReading(list, reading: "あせ")?.text, "汗")
        // 読みが合うのが顔文字だけなら無い (ライブ変換は読みのかなのまま)
        XCTAssertNil(HaniWordCandidates.firstExactReading([candidate([("(^_^;)", "アセ")])], reading: "あせ"))
        // 1 番目の読みが違うとき、上げるのは顔文字でない最初の候補
        var predicted = [candidate([("汗だく", "アセダク")]), candidate([("^^;", "アセ")]), candidate([("汗", "アセ")])]
        HaniWordCandidates.preferExactReading(&predicted, reading: "あせ")
        XCTAssertEqual(predicted.map(\.text), ["汗", "汗だく", "^^;"])
        // 顔文字を交ぜた文の候補も飛ばす
        let sentences = [candidate([("^^;", "アセ"), ("と", "ト")]), candidate([("汗", "アセ"), ("と", "ト")])]
        XCTAssertEqual(HaniWordCandidates.firstExactReading(sentences, reading: "あせと")?.text, "汗と")
    }
}
