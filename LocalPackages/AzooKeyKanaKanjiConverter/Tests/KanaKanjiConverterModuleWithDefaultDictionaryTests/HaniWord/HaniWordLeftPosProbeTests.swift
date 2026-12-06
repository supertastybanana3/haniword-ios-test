//
//  HaniWordLeftPosProbeTests.swift
//  HaniWord (作業の枝だけ): 前を確定したあとに助詞・助動詞で始まる続きを新しく打つと、辞書だけの変換が文頭から変換して頭の助詞が名詞に取られる型の再現と、
//  直し方の案 (左の語の品詞からつなぐ・Windows 版の leftWordGate) の比べ。自作の組 (左の語・続きの打った列・期待) で、辞書だけの 1 番目 (読みが同じ最初) を記録に出す
//

import Foundation
@testable import KanaKanjiConverterModuleWithDefaultDictionary
import XCTest

final class HaniWordLeftPosProbeTests: XCTestCase {
    private func options(memory: URL) -> ConvertRequestOptions {
        ConvertRequestOptions(
            N_best: 10, requireJapanesePrediction: .autoMix, requireEnglishPrediction: .autoMix, keyboardLanguage: .ja_JP,
            englishCandidateInRoman2KanaInput: true, fullWidthRomanCandidate: true, halfWidthKanaCandidate: true,
            learningType: .nothing, maxMemoryCount: 0, memoryDirectoryURL: memory, sharedContainerURL: memory,
            textReplacer: .empty, specialCandidateProviders: [], metadata: nil
        )
    }

    private func roman(_ keys: String) -> ComposingText {
        var c = ComposingText()
        for key in keys {
            c.insertAtCursorPosition(String(key), inputStyle: .roman2kana)
        }
        return c
    }

    private func katakana(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.map { scalar in
            (0x3041...0x3096).contains(scalar.value) ? Unicode.Scalar(scalar.value + 0x60) ?? scalar : scalar
        }))
    }

    /// Windows 版の isNonStarterCID・majorPOS と同じ (IPADIC の left-id.def の並び)
    private func isNonStarter(_ cid: Int) -> Bool {
        (53...554).contains(cid) || (868...1280).contains(cid) || (1297...1305).contains(cid) || (1309...1313).contains(cid)
    }

    private func majorPOS(_ cid: Int) -> Int {
        for (k, r) in [4...10, 11...146, 147...368, 369...554, 555...556, 557...560, 561...1280, 1281...1282, 1283...1314].enumerated() where r.contains(cid) {
            return -1 - k
        }
        return cid
    }

    func testParticleHeadAfterCommittedWord() throws {
        let memory = FileManager.default.temporaryDirectory.appendingPathComponent("HaniWordLeftPos-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: memory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: memory) }
        let store = DicdataStore.withDefaultDictionary()
        let converter = KanaKanjiConverter(dicdataStore: store)
        let options = self.options(memory: memory)
        func first(_ keys: String, left: Int?) -> (text: String, element: DicdataElement?) {
            converter.updateLeftContext(rcid: left)
            let input = self.roman(keys)
            let results = converter.requestCandidates(input, options: options).mainResults
            converter.stopComposition()
            converter.updateLeftContext(rcid: nil)
            let target = self.katakana(input.convertTarget)
            let found = results.first { $0.data.map(\.ruby).joined() == target }
            return (found?.text ?? "-", found?.data.first)
        }
        /// 左の語 (読み・表記) を辞書だけで引き、表記の合う候補の最後の語の rcid (Windows 版の committedRcid と同じ引き方)
        func committedRcid(reading: String, text: String) -> Int? {
            var composing = ComposingText()
            composing.insertAtCursorPosition(reading, inputStyle: .direct)
            let results = converter.requestCandidates(composing, options: options).mainResults
            converter.stopComposition()
            return results.first { $0.text == text }?.data.last?.rcid
        }
        // (左の語の表記, 読み, 続きの打った列, 期待, 組) 組: p = 頭が助詞・助動詞 (期待が助詞で始まる)、n = 頭が名詞など (害の見込み)
        let cases: [(String, String, String, String, String)] = [
            ("メモ", "めも", "tokaku", "と書く", "p"), ("それ", "それ", "haiu", "は言う", "p"), ("先生", "せんせい", "gaiu", "が言う", "p"),
            ("道", "みち", "dearuku", "で歩く", "p"), ("部屋", "へや", "nikaeru", "に帰る", "p"), ("店", "みせ", "madearuku", "まで歩く", "p"),
            ("彼", "かれ", "tokuru", "と来る", "p"), ("車", "くるま", "dekuru", "で来る", "p"), ("紙", "かみ", "nikaku", "に書く", "p"),
            ("カメラ", "かめら", "demiru", "で見る", "p"), ("ノート", "のーと", "tokaita", "と書いた", "p"), ("箱", "はこ", "hakaru", "は軽", "p"),
            ("駅", "えき", "maenomise", "前の店", "n"), ("今日", "きょう", "tenkigaii", "天気がいい", "n"), ("それ", "それ", "haisya", "歯医者", "n"),
            ("メモ", "めも", "kaku", "書く", "n"), ("明日", "あした", "gakkou", "学校", "n"), ("会議", "かいぎ", "siryou", "資料", "n"),
        ]
        var counts: [String: Int] = [:]
        for (leftText, leftReading, keys, expected, group) in cases {
            let head = first(keys, left: nil)
            let noun = first(keys, left: 1285)
            let committed = committedRcid(reading: leftReading, text: leftText)
            let fromCommitted = committed.map { first(keys, left: $0) }
            // Windows 版の leftWordGate: 左からの最初の語が文の頭に来ない分けなら左から、文頭からのつながりが -6 より良ければ文頭から、
            // それ以外は文頭からの最初の語と読み・大きな品詞が同じなら語そのものの点の良いほう
            func gate(_ left: (text: String, element: DicdataElement?)) -> String {
                guard let e = left.element else {
                    return head.text
                }
                if self.isNonStarter(e.lcid) {
                    return left.text
                }
                if store.getCCValue(0, e.lcid) > -6 {
                    return head.text
                }
                if let b = head.element, b.ruby == e.ruby, self.majorPOS(b.lcid) == self.majorPOS(e.lcid) {
                    return e.value() >= b.value() ? left.text : head.text
                }
                return left.text
            }
            let gateNoun = gate(noun)
            let gateCommitted = fromCommitted.map(gate) ?? head.text
            for (mode, text) in [("head", head.text), ("noun1285", noun.text), ("gate1285", gateNoun), ("committed", fromCommitted?.text ?? head.text), ("gateCommitted", gateCommitted)] {
                counts["\(group)_\(mode)_\(text == expected ? "ok" : "ng")", default: 0] += 1
            }
            print("HANIWORD_LEFTPOS \(group) left=\(leftText) keys=\(keys) expected=\(expected) head=\(head.text) noun1285=\(noun.text) gate1285=\(gateNoun) committedRcid=\(committed.map(String.init) ?? "-") committed=\(fromCommitted?.text ?? "-") gateCommitted=\(gateCommitted)")
        }
        print("HANIWORD_LEFTPOS_SUMMARY \(counts.sorted { $0.key < $1.key })")
    }
}
