//
//  HaniWordZenzDraftRetryTests.swift
//
//  HaniWord: AI の変換で、前の入力から引き継いだ制約 (候補の先頭の字) を満たす辞書の道が 1 つも無いとき、変換した候補の無い一覧を返さず、
//  制約なしの辞書だけの変換からやり直す。モデルは読まない (評価はいつも「できなかった」)。例は自作
//

import Foundation
@testable import KanaKanjiConverterModule
@testable import KanaKanjiConverterModuleWithDefaultDictionary
import XCTest

final class HaniWordZenzDraftRetryTests: XCTestCase {
    private func composing(_ reading: String) -> ComposingText {
        var input = ComposingText()
        input.insertAtCursorPosition(reading, inputStyle: .direct)
        return input
    }

    private func convert(_ reading: String, cache: Kana2Kanji.ZenzaiCache?, kanaKanji: Kana2Kanji, inferenceLimit: Int) -> (texts: [String], cache: Kana2Kanji.ZenzaiCache) {
        let result = kanaKanji.all_zenzai(
            self.composing(reading),
            zenz: Zenz(withoutModelAt: URL(fileURLWithPath: "/dev/null")),
            zenzaiCache: cache,
            zenzaiMemoizationCache: ZenzaiMemoizationCache(),
            inferenceLimit: inferenceLimit,
            requestRichCandidates: false,
            personalizationMode: nil,
            versionDependentConfig: .v3(.init()),
            dicdataStoreState: kanaKanji.dicdataStore.prepareState()
        )
        return (result.result.getCandidateData().map { kanaKanji.processClauseCandidate($0).text }, result.cache)
    }

    func testUnsatisfiableInheritedConstraintFallsBackToDictionary() {
        let kanaKanji = Kana2Kanji(dicdataStore: DicdataStore.withDefaultDictionary(preloadDictionary: false))
        for (before, reading) in [("さくら", "さくらがさいた"), ("ほん", "ほんをよむ")] {
            for limit in [0, 1, 3] {
                let expected = self.convert(reading, cache: nil, kanaKanji: kanaKanji, inferenceLimit: limit).texts
                XCTAssertFalse(expected.isEmpty)
                // この読みの辞書の道には無い字を、制約として引き継ぐ (格子は引き継ぐ場合と引き継がない場合)
                let lattice = kanaKanji.kana2lattice_all(self.composing(before), N_best: 2, needTypoCorrection: false, dicdataStoreState: kanaKanji.dicdataStore.prepareState()).lattice
                for inherited in [nil, lattice] {
                    let cache = Kana2Kanji.ZenzaiCache(self.composing(before), constraint: .init(Array("鯨".utf8)), satisfyingCandidate: nil, lattice: inherited)
                    XCTAssertFalse(cache.getNewConstraint(for: self.composing(reading)).isEmpty)
                    let result = self.convert(reading, cache: cache, kanaKanji: kanaKanji, inferenceLimit: limit)
                    XCTAssertEqual(result.texts.first, expected.first, "\(reading) \(limit)")
                    // 満たせなかった制約は次の入力に引き継がない
                    let next = result.cache.getNewConstraint(for: self.composing(reading + "よ"))
                    XCTAssertFalse(String(decoding: next.constraint, as: UTF8.self).hasPrefix("鯨"))
                }
            }
        }
    }

    /// 満たせる制約は今までどおり効く (やり直さない)
    func testSatisfiableInheritedConstraintIsKept() {
        let kanaKanji = Kana2Kanji(dicdataStore: DicdataStore.withDefaultDictionary(preloadDictionary: false))
        let cache = Kana2Kanji.ZenzaiCache(self.composing("はし"), constraint: .init(Array("箸".utf8)), satisfyingCandidate: nil)
        XCTAssertEqual(self.convert("はしをもつ", cache: cache, kanaKanji: kanaKanji, inferenceLimit: 0).texts.first?.first, "箸")
        let other = Kana2Kanji.ZenzaiCache(self.composing("はし"), constraint: .init(Array("橋".utf8)), satisfyingCandidate: nil)
        XCTAssertEqual(self.convert("はしをもつ", cache: other, kanaKanji: kanaKanji, inferenceLimit: 0).texts.first?.first, "橋")
    }
}
