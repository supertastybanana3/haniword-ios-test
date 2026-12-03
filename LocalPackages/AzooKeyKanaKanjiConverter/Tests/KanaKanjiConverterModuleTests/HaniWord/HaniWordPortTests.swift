//
//  HaniWordPortTests.swift
//
//  HaniWord (azooKey-Windows の写し) の変換器の直しを、本家 5a9c4f6 に写し替えたものの試験。
//  ZShortcutTests・LearningOrderTests は Windows 版の試験 (server-swift/Tests/azookey-serverTests の
//  z_shortcut_tests.swift・learning_order_tests.swift、HaniWord 0.1.1) をそのまま写したもの (同じ例で同じ答え)。
//

import Foundation
@testable import KanaKanjiConverterModule
import XCTest

/// 2026-11-06 (まとめ役 09:57): z ＋記号の近道 (Mozc と同じ)。IME 本体は記号を全角にして渡す (. → 。 , → 、 / → ・ - → ー [ → 「 ] → 」)
final class ZShortcutTests: XCTestCase {
    func typed(_ keys: [String]) -> String {
        var text = ComposingText()
        for key in keys { text.insertAtCursorPosition(key, inputStyle: .roman2kana) }
        return text.convertTarget
    }

    func testZAndSymbolBecomeTheMark() {
        XCTAssertEqual(typed(["z", "。"]), "…")
        XCTAssertEqual(typed(["z", "、"]), "‥")
        XCTAssertEqual(typed(["z", "・"]), "・")
        XCTAssertEqual(typed(["z", "ー"]), "〜")
        XCTAssertEqual(typed(["z", "「"]), "『")
        XCTAssertEqual(typed(["z", "」"]), "』")
        XCTAssertEqual(typed(["k", "o", "r", "e", "z", "。"]), "これ…")
        XCTAssertEqual(typed(["z", "。", "z", "。"]), "……")
    }

    func testOtherZSpellingsAreUnchanged() {
        XCTAssertEqual(typed(["z", "u"]), "ず")
        XCTAssertEqual(typed(["z", "e", "h", "i"]), "ぜひ")
        XCTAssertEqual(typed(["z", "h"]), "←")
        // z のあとでない記号は今までどおり
        XCTAssertEqual(typed(["k", "a", "。"]), "か。")
    }
}

/// ローマ字の表の HaniWord の直し (xn → ん を外す・t + ch → っ + ch)。例は自作
final class HaniWordRomanTableTests: XCTestCase {
    func typed(_ keys: String) -> String {
        var text = ComposingText()
        for key in keys { text.insertAtCursorPosition(String(key), inputStyle: .roman2kana) }
        return text.convertTarget
    }

    /// 2026-10-30: xn → ん は外した (数式の xn・x の 2 乗 = xno2jou の x を食っていた)。ん は nn か n＋子音で打つ
    func testXnIsNotN() {
        XCTAssertEqual(typed("xno"), "xの")
        XCTAssertEqual(typed("nn"), "ん")
        XCTAssertEqual(typed("kanta"), "かんた")
        XCTAssertEqual(typed("xa"), "ぁ")
    }

    /// 2026-10-13: t + ch は っ + ch (Mozc と同じ)
    func testTchBecomesSmallTsu() {
        XCTAssertEqual(typed("matcha"), "まっちゃ")
        XCTAssertEqual(typed("ketchi"), "けっち")
        XCTAssertEqual(typed("kitte"), "きって")
        XCTAssertEqual(typed("chiri"), "ちり")
    }
}

final class LearningOrderTests: XCTestCase {
    private func word(_ text: String) -> DicdataElement {
        DicdataElement(word: text, ruby: "タカイ", cid: CIDData.一般名詞.cid,
            mid: MIDData.一般.mid, value: -10)
    }

    func testEqualFrequencyPrefersFirstAndHigherFrequencyStillWins() {
        var trie = TemporalLearningMemoryTrie()
        trie.memorize(dicdataElement: word("高い"), chars: [1, 2, 3])
        trie.memorize(dicdataElement: word("髙い"), chars: [1, 2, 3])
        var entries = trie.perfectMatch(chars: [1, 2, 3])
        XCTAssertGreaterThan(entries[0].value(), entries[1].value())
        trie.memorize(dicdataElement: word("髙い"), chars: [1, 2, 3])
        entries = trie.perfectMatch(chars: [1, 2, 3])
        XCTAssertGreaterThan(entries[1].value(), entries[0].value())
        trie.memorize(dicdataElement: word("高い"), chars: [1, 2, 3])
        entries = trie.perfectMatch(chars: [1, 2, 3])
        XCTAssertGreaterThan(entries[0].value(), entries[1].value())
    }

    private func stored(_ directory: URL) throws -> [DicdataElement] {
        let paths = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasSuffix(".loudstxt3") }
        var entries: [DicdataElement] = []
        for path in paths {
            let data = try Data(contentsOf: path)
            let count = data.withUnsafeBytes { Int($0.loadUnaligned(as: UInt16.self)) }
            let indices: [Int] = (0..<count).map { index in
                data.withUnsafeBytes { Int($0.loadUnaligned(fromByteOffset: 2 + index * 4, as: UInt32.self)) }
            }
            for (index, start) in indices.enumerated() {
                let end = index + 1 < count ? indices[index + 1] : data.count
                entries += LOUDS.parseBinary(binary: data[start..<end])
            }
        }
        return entries.filter { $0.ruby == "タカイ" }
    }

    func testSavingAndReloadingDoesNotPutNewLearningBeforeEstablishedWords() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("azk-learning-order-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let chars: [Character: UInt8] = ["タ": 1, "カ": 2, "イ": 3]
        func save(_ text: String) throws {
            var recent = TemporalLearningMemoryTrie()
            recent.memorize(dicdataElement: word(text), chars: [1, 2, 3])
            try LongTermLearningMemory.merge(tempTrie: recent, directoryURL: directory,
                maxMemoryCount: 100, char2UInt8: chars)
        }
        try save("高い")
        try save("髙い")
        var entries = try stored(directory)
        XCTAssertEqual(entries.map(\.word), ["高い", "髙い"])
        XCTAssertGreaterThan(entries[0].value(), entries[1].value())
        var fresh = TemporalLearningMemoryTrie()
        fresh.memorize(dicdataElement: word("新しい表記"), chars: [1, 2, 3])
        XCTAssertGreaterThan(entries[1].value(), fresh.perfectMatch(chars: [1, 2, 3])[0].value())
        try save("髙い")
        entries = try stored(directory)
        XCTAssertGreaterThan(entries[1].value(), entries[0].value())
        try save("高い")
        entries = try stored(directory)
        XCTAssertEqual(entries.map(\.word), ["高い", "髙い"])
        XCTAssertGreaterThan(entries[0].value(), entries[1].value())
    }

    /// 候補一覧の項目名 (単漢字…) や誤変換にしかならない語 (LearningDiscard.words) を覚えていたら、保存のときに捨てる。例は自作
    func testDiscardedWordsAreDroppedWhenSaving() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("azk-learning-discard-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: directory)
            LearningDiscard.words = []
        }
        let chars: [Character: UInt8] = ["タ": 1, "カ": 2, "イ": 3]
        func save(_ text: String) throws {
            var recent = TemporalLearningMemoryTrie()
            recent.memorize(dicdataElement: word(text), chars: [1, 2, 3])
            try LongTermLearningMemory.merge(tempTrie: recent, directoryURL: directory, maxMemoryCount: 100, char2UInt8: chars)
        }
        try save("高い")
        try save("単漢字…")
        LearningDiscard.words = ["鷹井"]
        try save("鷹井")
        // 今回の学習 (鷹井) は保存してから次の保存で捨てる (Windows 版と同じく、捨てるのは保存してあった学習)
        try save("高い")
        XCTAssertEqual(try stored(directory).map(\.word), ["高い"])
    }
}

/// Zenzai の採点での学習の優先 (HaniWord の決まり)。例は自作
final class HaniWordZenzaiPriorityTests: XCTestCase {
    private func element(_ word: String, _ ruby: String, _ metadata: DicdataElementMetadata) -> DicdataElement {
        DicdataElement(word: word, ruby: ruby, cid: CIDData.一般名詞.cid, mid: MIDData.一般.mid, value: 0, metadata: metadata)
    }

    func testContinuationRule() {
        let registered = element("青空堂", "アオゾラドウ", [.isFromUserDictionary, .isUserRegistered])
        let particle = element("と", "ト", [])
        let learned = element("湖月", "コゲツ", .isLearned)
        let userOnly = element("湖月", "コゲツ", .isFromUserDictionary)
        // 青 / 空堂 / と / 湖 / 月
        let tokens = [3, 6, 3, 3, 3]
        // 単語登録の語は 2 つ目以降のトークンを通す。学習した語は通さない (全部のトークンで、弱めた優先で判断する)
        XCTAssertEqual(ZenzCandidateEvaluator.userWordContinuations(data: [registered, particle, learned], text: "青空堂と湖月", tokenByteCounts: tokens,
                                                                     normalize: { $0 }, rule: ZenzCandidateEvaluator.haniwordContinuationRule),
                       [false, true, false, false, false])
        // 単語登録でないユーザ辞書の語 (HaniWord では配る追加辞書の語) も通さない
        XCTAssertEqual(ZenzCandidateEvaluator.userWordContinuations(data: [registered, particle, userOnly], text: "青空堂と湖月", tokenByteCounts: tokens,
                                                                     normalize: { $0 }, rule: ZenzCandidateEvaluator.haniwordContinuationRule),
                       [false, true, false, false, false])
        // 読み間違いの本来の形は先頭のトークンも通す
        let correction = element("湖月", "コゲツ", .isReadingCorrection)
        XCTAssertEqual(ZenzCandidateEvaluator.userWordContinuations(data: [registered, particle, correction], text: "青空堂と湖月", tokenByteCounts: tokens,
                                                                     normalize: { $0 }, rule: ZenzCandidateEvaluator.haniwordContinuationRule),
                       [false, true, false, true, true])
        // 本家の決まり (引数を渡さないとき) は今までどおり: 学習・ユーザ辞書の語は 2 つ目以降を通す
        XCTAssertEqual(ZenzCandidateEvaluator.userWordContinuations(data: [registered, particle, learned], text: "青空堂と湖月", tokenByteCounts: tokens,
                                                                     normalize: { $0 }),
                       [false, true, false, false, true])
    }

    func testTokenPriority() {
        // 読み 2 字: learningPriority は 4
        let base = logf(4)
        XCTAssertEqual(ZenzCandidateEvaluator.haniwordTokenPriority(data: element("湖月", "コゲツ", .isLearned)), logf(5) * 0.25, accuracy: 1e-6)
        XCTAssertEqual(ZenzCandidateEvaluator.haniwordTokenPriority(data: element("湖月", "コゲ", [.isLearned, .isFromUserDictionary])), base * 3, accuracy: 1e-6)
        XCTAssertEqual(ZenzCandidateEvaluator.haniwordTokenPriority(data: element("湖月", "コゲ", [.isFromUserDictionary, .isUserRegistered])), base * 3, accuracy: 1e-6)
        XCTAssertEqual(ZenzCandidateEvaluator.haniwordTokenPriority(data: element("湖月", "コゲ", .isFromUserDictionary)), 0)
        XCTAssertEqual(ZenzCandidateEvaluator.haniwordTokenPriority(data: element("湖月", "コゲ", [])), 0)
    }

    /// Zenzai の直しの制約を素通しするのは、ユーザ辞書の語と読み間違いの本来の形だけ (学習した語は素通ししない)
    func testConstraintBypass() {
        XCTAssertEqual(Kana2Kanji.constraintBypass, [.isFromUserDictionary, .isReadingCorrection])
        XCTAssertTrue(DicdataElementMetadata.isLearned.isDisjoint(with: Kana2Kanji.constraintBypass))
    }
}
