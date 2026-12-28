//
//  HaniWordLiveStagingTests.swift
//  HaniWord: ライブ変換の段取りのうち、画面にも変換器にも結びつかない決まりを確かめる。
//  iPad のシミュレーター (HaniWordEnglishTests) と Linux (HaniWordEnglish/linux) の両方で流す。
//

@testable import HaniWordEnglish
import KanaKanjiConverterModuleWithDefaultDictionary
import XCTest

final class HaniWordLiveStagingTests: XCTestCase {
    /// 候補の一覧の 1 番目を、入力欄に見せているライブ変換の字に合わせる (同じ字の候補は二重にしない。もう同じなら触らない)
    func testLiveTextIsFirstInTheList() {
        func candidate(_ text: String) -> Candidate {
            Candidate(text: text, value: 0, composingCount: .inputCount(1), lastMid: 0, data: [DicdataElement(word: text, ruby: "ヨミ", cid: 0, mid: 0, value: 0)])
        }
        let list = ["紙を織る", "髪を折る", "紙を折る", "かみをおる"].map(candidate)
        XCTAssertEqual(HaniWordLiveStaging.placingLiveFirst(list, live: candidate("紙を折る")).map(\.text), ["紙を折る", "紙を織る", "髪を折る", "かみをおる"])
        XCTAssertEqual(HaniWordLiveStaging.placingLiveFirst(list, live: candidate("神を織る")).map(\.text), ["神を織る", "紙を織る", "髪を折る", "紙を折る", "かみをおる"])
        XCTAssertEqual(HaniWordLiveStaging.placingLiveFirst(list, live: candidate("紙を織る")).map(\.text), list.map(\.text))
        XCTAssertEqual(HaniWordLiveStaging.placingLiveFirst(list, live: candidate("")).map(\.text), list.map(\.text))
        XCTAssertEqual(HaniWordLiveStaging.placingLiveFirst([], live: candidate("紙")).map(\.text), ["紙"])
    }
}
