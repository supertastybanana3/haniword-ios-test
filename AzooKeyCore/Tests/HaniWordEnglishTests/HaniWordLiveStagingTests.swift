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

    /// 1 字ずつのカタカナの語の並び (エ + モ) の最後の 1 字だけを、入力欄でひらがなにしない (前は 青空エも と出て、一覧の 1 番目の 青空エモ とも
    /// 食い違った)。ひらがなにした形で終わる候補があれば (ケーキと)・すぐ前がカタカナでなければ (青空え) 今までどおり直す
    func testLastKatakanaIsKeptUnlessTheListHasTheHiragana() {
        func candidate(_ words: [(String, String)]) -> Candidate {
            let data = words.map { DicdataElement(word: $0.0, ruby: $0.1, cid: 0, mid: 0, value: 0) }
            return Candidate(text: words.map(\.0).joined(), value: 0, composingCount: .inputCount(1), lastMid: 0, data: data)
        }
        func keeps(_ shown: Candidate, _ others: [Candidate]) -> Bool {
            HaniWordLiveStaging.keepsLastKatakana(shown.data, candidates: [shown] + others)
        }
        let sky = ("青空", "アオゾラ"), cake = ("ケーキ", "ケーキ")
        XCTAssertTrue(keeps(candidate([sky, ("エ", "エ"), ("モ", "モ")]), [candidate([sky, ("えも", "エモ")])]))
        XCTAssertTrue(keeps(candidate([("エ", "エ"), ("モ", "モ")]), []))
        XCTAssertFalse(keeps(candidate([cake, ("ト", "ト")]), [candidate([cake, ("と", "ト")])]))
        XCTAssertFalse(keeps(candidate([sky, ("エ", "エ")]), [candidate([sky, ("絵", "エ")])]))
        XCTAssertFalse(keeps(candidate([sky, ("絵", "エ")]), []))
        XCTAssertFalse(keeps(candidate([]), []))
    }

    /// 手が止まって清書した前のほうの最後の語が、続きの語の切れ端だったら、清書を残すのはその語の前まで (前は切れ端が残って ビタ民 になった)
    func testRefinedFrontGivesWayToAWordThatCrossesItsEnd() throws {
        func candidate(_ words: [(String, String)]) -> Candidate {
            let data = words.map { DicdataElement(word: $0.0, ruby: $0.1, cid: 0, mid: 0, value: 0) }
            return Candidate(text: words.map(\.0).joined(), value: 0, composingCount: .inputCount(1), lastMid: 0, data: data)
        }
        func shown(_ front: [(String, String)], anchor: Int, joined: [(String, String)]) -> String? {
            let data = candidate(front).data
            let refined = HaniWordLiveStaging.RefinedFront(data: data, text: data.map(\.word).joined(), reading: data.map(\.ruby).joined(), anchorReadingCount: anchor)
            let result = HaniWordLiveStaging.composite(front: refined, joined: candidate(joined), inputCount: 9)
            XCTAssertEqual(result?.data.map(\.word).joined(), result?.text)
            return result?.text
        }
        // つなぎは ビタ。続きの ミン と 1 語になる
        XCTAssertEqual(shown([("野菜", "ヤサイ"), ("の", "ノ"), ("ビタ", "ビタ")], anchor: 2, joined: [("ビタミン", "ビタミン"), ("と", "ト")]), "野菜のビタミンと")
        // つなぎは 本を。を から先だけが 1 語になるので、清書で選んだ 本 は残す
        let book = [("昔", "ムカシ"), ("の", "ノ"), ("本", "ホン"), ("を", "ヲ")]
        XCTAssertEqual(shown(book, anchor: 3, joined: [("翻", "ホン"), ("を通じて", "ヲツウジテ"), ("知る", "シル")]), "昔の本を通じて知る")
        // つなぎの終わりで切れるときは、前のほうを全部残す
        XCTAssertEqual(shown(book, anchor: 3, joined: [("翻", "ホン"), ("を", "ヲ"), ("読む", "ヨム")]), "昔の本を読む")
        XCTAssertEqual(shown(book, anchor: 3, joined: [("翻を", "ホンヲ"), ("読む", "ヨム")]), "昔の本を読む")
        // つなぎの後ろがない
        XCTAssertNil(shown(book, anchor: 3, joined: [("翻", "ホン"), ("を", "ヲ")]))
    }
}
