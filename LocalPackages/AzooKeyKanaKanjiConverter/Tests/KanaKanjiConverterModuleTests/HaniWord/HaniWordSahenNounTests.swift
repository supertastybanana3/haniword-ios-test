//
//  HaniWordSahenNounTests.swift
//
//  HaniWord: AI が する の前の語を、する の付かない同音の名詞に替えた所を、辞書だけの変換の語に戻す段 (HaniWordSahenNoun)。
//  例は自作 (語の値は試験のために置いた数)
//

import Foundation
@testable import KanaKanjiConverterModule
import XCTest

final class HaniWordSahenNounTests: XCTestCase {
    private func word(_ word: String, _ ruby: String, _ cid: Int, metadata: DicdataElementMetadata = .empty) -> DicdataElement {
        DicdataElement(word: word, ruby: ruby, cid: cid, mid: MIDData.一般.mid, value: -8, metadata: metadata)
    }

    private func restored(_ best: [DicdataElement], from dictionary: [DicdataElement], sahen: Set<String> = []) -> String? {
        HaniWordSahenNoun.restoring(from: dictionary, in: best, element: { $0 }, hasSahenEntry: { sahen.contains($0.word) })?.map(\.word).joined()
    }

    private var suru: DicdataElement { self.word("する", "スル", 599) }
    private var shi: DicdataElement { self.word("し", "シ", 610) }

    /// 一般の名詞・固有名詞・カタカナの名前 + する は、辞書の サ変接続の名詞 + する に戻す
    func testNounWithoutSuruReturnsToDictionary() {
        let dictionary = [self.word("後援", "コウエン", 1283), self.suru]
        XCTAssertEqual(self.restored([self.word("公園", "コウエン", 1285), self.suru], from: dictionary), "後援する")
        XCTAssertEqual(self.restored([self.word("広遠", "コウエン", 1287), self.suru], from: dictionary), "後援する")
        XCTAssertEqual(self.restored([self.word("コウエン", "コウエン", 1288), self.suru], from: dictionary), "後援する")
        XCTAssertEqual(self.restored([self.word("康円", "コウエン", 1291), self.suru], from: dictionary), "後援する")
    }

    /// AI の字で引き直した道では、後ろの する が別の語 (接続詞の すると・したら) や 2 つの語に割れていても戻す
    func testSuruSplitDifferently() {
        let noun = self.word("公園", "コウエン", 1285)
        let dictionary = [self.word("後援", "コウエン", 1283), self.suru, self.word("と", "ト", 309)]
        XCTAssertEqual(self.restored([noun, self.word("すると", "スルト", 555)], from: dictionary), "後援すると")
        XCTAssertEqual(self.restored([noun, self.word("す", "ス", 11), self.word("ると", "ルト", 920)], from: dictionary), "後援すると")
        XCTAssertNil(self.restored([noun, self.word("スルト", "スルト", 1288)], from: dictionary))
        XCTAssertTrue(HaniWordSahenNoun.mayBeSuru("したら"))
        XCTAssertFalse(HaniWordSahenNoun.mayBeSuru("に"))
    }

    /// ほかの所の AI の選びは残す (前後の語・文の中の 2 か所目)
    func testOnlyTheWordBeforeSuruChanges() {
        let wa = self.word("は", "ハ", 261)
        let dictionary = [self.word("橋", "ハシ", 1285), wa, self.word("後援", "コウエン", 1283), self.shi, self.word("利口", "リコウ", 1283), self.suru]
        let best = [self.word("箸", "ハシ", 1285), wa, self.word("公園", "コウエン", 1285), self.shi, self.word("履行", "リコウ", 1283), self.suru]
        XCTAssertEqual(self.restored(best, from: dictionary), "箸は後援し履行する")
    }

    /// AI の語も サ変接続の登録を持つなら、同音の選びは AI に任せる
    func testSahenNounStays() {
        let dictionary = [self.word("講演", "コウエン", 1283), self.suru]
        XCTAssertNil(self.restored([self.word("公演", "コウエン", 1283), self.suru], from: dictionary))
        XCTAssertNil(self.restored([self.word("公演", "コウエン", 1285), self.suru], from: dictionary, sahen: ["公演"]))
    }

    /// 辞書に サ変接続 の登録が無いだけで、する がふつうに付く語 (退所する・再戦する) は、AI の選びのまま
    func testNounUsuallyFollowedBySuruStays() {
        XCTAssertNil(self.restored([self.word("再戦", "サイセン", 1285), self.suru], from: [self.word("再選", "サイセン", 1283), self.suru]))
        XCTAssertNil(self.restored([self.word("退所", "タイショ", 1285), self.shi], from: [self.word("対処", "タイショ", 1283), self.shi]))
        XCTAssertFalse(HaniWordSuruNouns.words.contains("公園"))
        XCTAssertFalse(HaniWordSuruNouns.words.contains("大将"))
        XCTAssertTrue(HaniWordSuruNouns.words.allSatisfy { $0.count >= 2 })
    }

    /// 辞書の 1 番が サ変接続 + する と読んでいない所、後ろが する でない所は替えない
    func testOtherReadingsStay() {
        let ko = self.word("公園", "コウエン", 1285)
        XCTAssertNil(self.restored([ko, self.suru], from: [self.word("好演", "コウエン", 1285), self.suru]))
        XCTAssertNil(self.restored([ko, self.word("に", "ニ", 156)], from: [self.word("後援", "コウエン", 1283), self.word("に", "ニ", 156)]))
        // 語の切れ目が合わない
        XCTAssertNil(self.restored([self.word("子", "コ", 1285), self.word("右縁", "ウエン", 1285), self.suru], from: [self.word("後援", "コウエン", 1283), self.suru]))
        // AI の答えの後ろが する でない
        XCTAssertNil(self.restored([ko, self.word("擦る", "スル", 724)], from: [self.word("後援", "コウエン", 1283), self.suru]))
    }

    /// 覚えた語・登録した語・1 字の語・かなの交じる語・数は替えない
    func testKeptWords() {
        let dictionary = [self.word("後援", "コウエン", 1283), self.suru]
        for metadata in [.isLearned, .isFromUserDictionary, .isUserRegistered] as [DicdataElementMetadata] {
            XCTAssertNil(self.restored([self.word("公園", "コウエン", 1285, metadata: metadata), self.suru], from: dictionary))
        }
        XCTAssertNil(self.restored([self.word("苑", "コウエン", 1285), self.suru], from: dictionary))
        XCTAssertNil(self.restored([self.word("公えん", "コウエン", 1285), self.suru], from: dictionary))
        XCTAssertNil(self.restored([self.word("五円", "コウエン", 1295), self.suru], from: dictionary))
    }
}
