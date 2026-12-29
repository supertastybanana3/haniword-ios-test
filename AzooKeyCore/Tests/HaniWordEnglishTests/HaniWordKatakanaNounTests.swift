//
//  HaniWordKatakanaNounTests.swift
//  HaniWord: 名詞の並びをまるごとカタカナの 1 語にした全文を足す (HaniWordKatakanaNoun)。語の並びは自作
//

import Foundation
@testable import HaniWordEnglish
import KanaKanjiConverterModuleWithDefaultDictionary
import XCTest

final class HaniWordKatakanaNounTests: XCTestCase {
    private typealias Word = (word: String, ruby: String, cid: Int)

    private func c(_ words: [Word]) -> Candidate {
        let data = words.map { DicdataElement(word: $0.word, ruby: $0.ruby, lcid: $0.cid, rcid: $0.cid, mid: MIDData.一般.mid, value: -10) }
        return Candidate(text: words.map(\.word).joined(), value: -30, composingCount: .surfaceCount(words.map(\.ruby.count).reduce(0, +)), lastMid: MIDData.一般.mid, data: data)
    }

    private func texts(_ candidates: [Candidate], _ reading: String) -> [String] {
        HaniWordKatakanaNoun.inserting(candidates, reading: reading).map(\.text)
    }

    func testMakesTheWholeNounKatakana() {
        let ga: Word = ("が", "ガ", 148), iru: Word = ("いる", "イル", 619)
        let best = c([("縞", "シマ", 1285), ("泥鰌", "ドジョウ", 1285), ga, iru])
        let homophone = c([("島", "シマ", 1285), ("泥鰌", "ドジョウ", 1285), ga, iru])
        let cue = c([("シマドジョ", "シマドジョ", 1288), ("鵜", "ウ", 1285), ga, iru])
        let head = c([("縞", "シマ", 1285)])
        let result = HaniWordKatakanaNoun.inserting([best, homophone, cue, head], reading: "しまどじょうがいる")
        XCTAssertEqual(result.map(\.text), ["縞泥鰌がいる", "島泥鰌がいる", "シマドジョウがいる", "シマドジョ鵜がいる", "縞"])
        // 選んだら 1 語として覚える形 (名詞の 1 語と、あとの語)
        XCTAssertEqual(result[2].data.map(\.word), ["シマドジョウ", "が", "いる"])
        XCTAssertEqual(result[2].data.map(\.ruby), ["シマドジョウ", "ガ", "イル"])
        // もう 1 回かけても増えない
        XCTAssertEqual(self.texts(result, "しまどじょうがいる"), result.map(\.text))
    }

    func testCueMayCoverAParticleInsideTheName() {
        let best = c([("山", "ヤマ", 1285), ("の", "ノ", 368), ("掛け橋", "カケハシ", 1285)])
        let cue = c([("ヤマノ", "ヤマノ", 1288), ("カケ", "カケ", 1285), ("橋", "ハシ", 1285)])
        XCTAssertEqual(self.texts([best, cue], "やまのかけはし"), ["山の掛け橋", "ヤマノカケハシ", "ヤマノカケ橋"])
    }

    func testLeavesOrdinarySentencesAlone() {
        let sen: Word = ("線", "セン", 1298), ni: Word = ("に", "ニ", 151)
        // 1 番がもうカタカナの語 (辞書にある語) で書いている所
        let model = c([("モノレール", "モノレール", 1285), sen, ni])
        let other = c([("モノレール", "モノレール", 1285), ("専", "セン", 1298), ni])
        XCTAssertEqual(self.texts([model, other], "ものれーるせんに"), ["モノレール線に", "モノレール専に"])
        // 1 番が英字の語で書いている所
        let latin = c([("CHAMPION", "チャンピオン", 1288), ("前", "マエ", 1300)])
        XCTAssertEqual(self.texts([latin, c([("チャンピオン", "チャンピオン", 1285), ("前", "マエ", 1300)])], "ちゃんぴおんまえ"), ["CHAMPION前", "チャンピオン前"])
        // 手がかりのカタカナが短い
        let best = c([("縞", "シマ", 1285), ("泥鰌", "ドジョウ", 1285)])
        let short = c([("シマド", "シマド", 1288), ("ジョウ", "ジョウ", 1285)])
        XCTAssertEqual(self.texts([best, c([("シマド", "シマド", 1288), ("定", "ジョウ", 1285)])], "しまどじょう"), ["縞泥鰌", "シマド定"])
        // もうカタカナの全文があれば足さない
        XCTAssertEqual(self.texts([best, short], "しまどじょう"), ["縞泥鰌", "シマドジョウ"])
        // 名詞の後ろが動詞に続く・1 番が全文でない
        let verb = c([("縞", "シマ", 1285), ("泥", "ドロ", 1285), ("掛ける", "カケル", 619)])
        XCTAssertEqual(self.texts([verb, c([("シマドロ", "シマドロ", 1288), ("駆ける", "カケル", 619)])], "しまどろかける"), ["縞泥掛ける", "シマドロ駆ける"])
        XCTAssertEqual(self.texts([c([("縞", "シマ", 1285)]), short], "しまどじょう"), ["縞", "シマドジョウ"])
        XCTAssertEqual(self.texts([], "しま"), [])
    }
}
