//
//  HaniWordZenzFusionTests.swift
//
//  HaniWord: AI の答えを辞書だけの変換の候補と比べ直す段 (HaniWordZenzFusion) の、点の付け方・比べる候補の並べ方・頭の重なる並びの木。
//  例は自作 (語の値は試験のために置いた数)
//

import Foundation
@testable import KanaKanjiConverterModule
import XCTest

final class HaniWordZenzFusionTests: XCTestCase {
    private let weights = HaniWordZenzFusion.Weights(words: -0.25, lattice: 0.3, latticeDeadZone: 5, headParticle: 2)

    private func word(_ word: String, _ ruby: String, cid: Int = CIDData.一般名詞.cid, value: PValue = -8, metadata: DicdataElementMetadata = .empty) -> DicdataElement {
        DicdataElement(word: word, ruby: ruby, lcid: cid, rcid: cid, mid: MIDData.一般.mid, value: value, metadata: metadata)
    }

    private func candidate(_ data: [DicdataElement], value: PValue) -> Candidate {
        Candidate(text: data.map(\.word).joined(), value: value, composingCount: .surfaceCount(data.reduce(0) { $0 + $1.ruby.count }), lastMid: MIDData.一般.mid, data: data)
    }

    private func entry(_ data: [DicdataElement], logProbability: Float, pathValue: Float) -> HaniWordZenzFusion.Entry {
        .init(data: data, logProbability: logProbability, pathValue: pathValue)
    }

    /// AI が僅差で選んだ、語が多く辞書の値がずっと悪い割り方は、辞書の割り方に戻す
    func testNarrowlyPreferredSplitReturnsToDictionary() {
        let split = self.entry([self.word("ずっと", "ズット"), self.word("モ", "モ"), self.word("ミジ", "ミジ")], logProbability: -10, pathValue: -60)
        let whole = self.entry([self.word("ずっと", "ズット"), self.word("紅葉", "モミジ")], logProbability: -10.6, pathValue: -30)
        XCTAssertEqual(HaniWordZenzFusion.selectedIndex([split, whole], leftSideContext: "", weights: self.weights), 1)
        // モデルの点の差が大きければ AI の答えのまま
        let unlikely = self.entry(whole.data, logProbability: -30, pathValue: -30)
        XCTAssertEqual(HaniWordZenzFusion.selectedIndex([split, unlikely], leftSideContext: "", weights: self.weights), 0)
    }

    /// 語の数が同じ候補どうしでは、辞書の値が良いことは効かせない (同音の語の選びはモデルに任せる)
    func testDictionaryValueIsIgnoredForSameWordCount() {
        let best = self.entry([self.word("回答", "カイトウ"), self.word("する", "スル")], logProbability: -5, pathValue: -40)
        let other = self.entry([self.word("解答", "カイトウ"), self.word("する", "スル")], logProbability: -5.1, pathValue: -10)
        XCTAssertEqual(HaniWordZenzFusion.selectedIndex([best, other], leftSideContext: "", weights: self.weights), 0)
        XCTAssertEqual(HaniWordZenzFusion.score(other, against: best, leftSideContext: "", weights: self.weights), -5.6, accuracy: 1e-4)
    }

    /// 辞書の値の差は latticeDeadZone を超えて良い分だけ、語の数が少ない候補に効く
    func testLatticeDifferenceBeyondDeadZone() {
        let best = self.entry([self.word("朝", "アサ"), self.word("日", "ヒ")], logProbability: 0, pathValue: -20)
        for (path, expected) in [(-20, 0), (-16, 0), (-10, 1.5), (-30, 0)] as [(Float, Float)] {
            let other = self.entry([self.word("朝日", "アサヒ")], logProbability: 0, pathValue: path)
            XCTAssertEqual(HaniWordZenzFusion.score(other, against: best, leftSideContext: "", weights: self.weights), -0.25 + expected, accuracy: 1e-4, "\(path)")
        }
        // 語の数が AI の答えと同じか多い候補には効かない
        for path in [-30, -20, -10] as [Float] {
            let more = self.entry([self.word("朝", "アサ"), self.word("日", "ヒ"), self.word("", "")], logProbability: 0, pathValue: path)
            XCTAssertEqual(HaniWordZenzFusion.score(more, against: best, leftSideContext: "", weights: self.weights), -0.75, accuracy: 1e-4, "\(path)")
        }
    }

    /// 同点なら AI の答えのまま
    func testTieKeepsBest() {
        let a = self.entry([self.word("橋", "ハシ")], logProbability: -3, pathValue: -10)
        let b = self.entry([self.word("箸", "ハシ")], logProbability: -3, pathValue: -10)
        XCTAssertEqual(HaniWordZenzFusion.selectedIndex([a, b], leftSideContext: "", weights: self.weights), 0)
        XCTAssertEqual(HaniWordZenzFusion.selectedIndex([], leftSideContext: "", weights: self.weights), 0)
    }

    /// 文の頭の助詞は、文の頭だけで引く
    func testHeadParticle() {
        let particle = [self.word("に", "ニ", cid: 151), self.word("次", "ジ")]
        XCTAssertTrue(CIDData.isJoshi(cid: 151))
        for left in ["", "  ", "着いた。", "着いた。 ", "本当？", "1 行目\n"] {
            XCTAssertTrue(HaniWordZenzFusion.isSentenceHead(left), left)
            XCTAssertTrue(HaniWordZenzFusion.startsWithParticleAtSentenceHead(particle, leftSideContext: left), left)
        }
        for left in ["駅", "昨日は、", "「駅」"] {
            XCTAssertFalse(HaniWordZenzFusion.isSentenceHead(left), left)
            XCTAssertFalse(HaniWordZenzFusion.startsWithParticleAtSentenceHead(particle, leftSideContext: left), left)
        }
        XCTAssertFalse(HaniWordZenzFusion.startsWithParticleAtSentenceHead([self.word("虹", "ニジ")], leftSideContext: ""))
    }

    /// 利用者が作った語・登録した語・読み間違いの本来の形を含む答えは比べ直さない。辞書にある語の学習だけなら比べ直す
    func testUserWordsAreNotReselected() {
        func best(_ metadata: DicdataElementMetadata) -> Candidate {
            self.candidate([self.word("雛森", "ヒナモリ", metadata: metadata), self.word("駅", "エキ")], value: -10)
        }
        XCTAssertFalse(HaniWordZenzFusion.canReselect(best([.isLearned, .isFromUserDictionary])))
        XCTAssertFalse(HaniWordZenzFusion.canReselect(best(.isUserRegistered)))
        XCTAssertFalse(HaniWordZenzFusion.canReselect(best(.isReadingCorrection)))
        XCTAssertTrue(HaniWordZenzFusion.canReselect(best(.isLearned)))
        XCTAssertTrue(HaniWordZenzFusion.canReselect(best(.empty)))
    }

    /// 比べる候補: 先頭は AI の答え、読みが同じもので辞書の道の点がはっきり良いものだけ、同じ字は値の高い区切り、値の高い順に上限まで
    func testPool() {
        let saved = HaniWordZenzFusion.maxPool
        defer { HaniWordZenzFusion.maxPool = saved }
        HaniWordZenzFusion.maxPool = 3
        let best = self.candidate([self.word("歯", "ハ"), self.word("氏", "シ")], value: -50)
        let others = [
            self.candidate([self.word("葉", "ハ")], value: -1),
            self.candidate([self.word("端", "ハシ")], value: -30),
            self.candidate([self.word("橋", "ハ"), self.word("", "シ")], value: -25),
            self.candidate([self.word("橋", "ハシ")], value: -10),
            self.candidate([self.word("歯氏", "ハシ")], value: -5),
            self.candidate([self.word("箸", "ハシ")], value: -20),
            self.candidate([self.word("嘴", "ハシ")], value: -2)
        ]
        // 辞書の道の点: 端 (差 4)・歯氏 (差 5) は AI の答えと大差なし、ほかは AI の答えよりはっきり良い
        let paths: [String: Float] = ["歯/氏": -30, "端": -26, "歯氏": -25, "橋/": -20, "橋": -12, "箸": -18, "嘴": -5, "葉": -5]
        func pool() -> [(item: Candidate, pathValue: Float)] {
            HaniWordZenzFusion.pool(
                best: best, others: others, reading: "ハシ", isExcluded: { $0.text == "嘴" }, candidate: \.self,
                pathValue: { paths[$0.map(\.word).joined(separator: "/")] ?? .nan }, weights: self.weights
            )
        }
        XCTAssertEqual(pool().map(\.item.text), ["歯氏", "橋", "箸"])
        XCTAssertEqual(pool().map(\.pathValue), [-30, -12, -18])
        XCTAssertEqual(pool().map(\.item.data.count), [2, 1, 1])
        HaniWordZenzFusion.maxPool = 2
        XCTAssertEqual(pool().map(\.item.text), ["歯氏", "橋"])
        HaniWordZenzFusion.maxPool = 1
        XCTAssertEqual(pool().map(\.item.text), ["歯氏"])
    }

    /// 読みの区切りが AI の答えと同じ所は AI の語を残し、区切りが違う所だけ替える
    func testKeepingWordsReplacesOnlyDifferentSegments() {
        func text(_ best: [DicdataElement], _ other: [DicdataElement]) -> String {
            HaniWordZenzFusion.keepingWords(of: best, in: other, element: \.self).map(\.word).joined(separator: "/")
        }
        let kimitsu = self.word("気密", "キミツ"), secret = self.word("機密", "キミツ"), room = self.word("室", "シツ"), quality = self.word("質", "シツ")
        // 同じ区切りの同音の語だけの違いは、AI の答えと同じ字になる
        XCTAssertEqual(text([kimitsu, room], [secret, quality]), "気密/室")
        // 前の所の区切りが違っても、後ろの同じ区切りの語は AI の語
        let koto = self.word("古都", "コト"), ko = self.word("子", "コ"), to = self.word("と", "ト")
        XCTAssertEqual(text([ko, to, kimitsu], [koto, secret]), "古都/気密")
        XCTAssertEqual(text([koto, kimitsu], [ko, to, secret]), "子/と/気密")
        // 区切りの位置がずれている語は、読みが同じでも替えない
        XCTAssertEqual(text([self.word("箱", "ハコ"), self.word("都", "ト")], [self.word("葉", "ハ"), koto]), "葉/古都")
        // 字が同じ語は other のまま (品詞が前後に合っている)
        let mata = self.word("また", "マタ", cid: 555), conjunction = self.word("また", "マタ", cid: 1282)
        XCTAssertEqual(HaniWordZenzFusion.keepingWords(of: [conjunction, koto], in: [mata, ko, to], element: \.self).first?.lcid, 555)
        XCTAssertEqual(text([], [koto]), "古都")
        // AI の語が読みをそのままカタカナにしただけなら、比べる側の語のまま
        XCTAssertEqual(text([self.word("アー", "アー"), ko, to], [self.word("あー", "アー"), koto]), "あー/古都")
    }

    /// 頭の重なる並びは同じ節を使い、最後の字は節にしない
    func testTokenTreeSharesPrefixes() {
        var tree = HaniWordTokenTree()
        tree.append([1, 2, 3, 9], sequence: 2)
        tree.append([1, 2, 4, 5, 9], sequence: 3)
        tree.append([7, 9], sequence: 4)
        XCTAssertEqual(tree.nodes.map(\.token), [1, 2, 3, 4, 5, 7])
        XCTAssertEqual(tree.nodes.map(\.depth), [0, 1, 2, 2, 3, 0])
        XCTAssertEqual(tree.nodes.map(\.sequences), [[2, 3], [2, 3], [2], [3], [3], [4]])
        XCTAssertEqual(tree.paths, [[0, 1, 2], [0, 1, 3, 4], [5]])
    }
}
