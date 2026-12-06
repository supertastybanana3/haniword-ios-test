//
//  HaniWordStableOrderTests.swift
//
//  HaniWord (iPad): 辞書を引く順を決まった並びにした (DicdataStore の束を番号の順に・辞書の口を決まった順に・動的な語を深さの順に) ので、
//  同じ入力を新しい変換器で何回変換しても、一覧の頭が替わらない。前は Swift の Dictionary の並び (作るたびに替わる) で格子に入る語の順が替わり、
//  N_best の同点の崩しが揺れて、回ごとに 1 番が替わる入力があった。例は自作の短い読み
//

import Foundation
@testable import KanaKanjiConverterModuleWithDefaultDictionary
import XCTest

final class HaniWordStableOrderTests: XCTestCase {
    private func options(memory: URL) -> ConvertRequestOptions {
        ConvertRequestOptions(
            N_best: 10,
            requireJapanesePrediction: .disabled,
            requireEnglishPrediction: .disabled,
            keyboardLanguage: .ja_JP,
            englishCandidateInRoman2KanaInput: true,
            fullWidthRomanCandidate: false,
            halfWidthKanaCandidate: false,
            learningType: .nothing,
            maxMemoryCount: 0,
            shouldResetMemory: false,
            memoryDirectoryURL: memory,
            sharedContainerURL: memory,
            textReplacer: .empty,
            specialCandidateProviders: [],
            typoCorrectionMode: .disabled,
            metadata: nil
        )
    }

    func testSameInputGivesSameHeadWithFreshConverters() throws {
        let memory = FileManager.default.temporaryDirectory.appendingPathComponent("haniword_stable_order_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: memory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: memory) }
        for reading in ["のりもの", "かきかた", "はなしあい", "そらいろ", "のはら", "あめがふる"] {
            var seen: Set<[String]> = []
            for _ in 0 ..< 8 {
                let converter = KanaKanjiConverter.withDefaultDictionary()
                var composing = ComposingText()
                composing.insertAtCursorPosition(reading, inputStyle: .direct)
                let head = converter.requestCandidates(composing, options: self.options(memory: memory)).mainResults.prefix(5).map(\.text)
                seen.insert(Array(head))
            }
            print("HANIWORD_STABLE_ORDER \(reading) kinds=\(seen.count) \(seen.first ?? [])")
            XCTAssertEqual(seen.count, 1, reading)
        }
    }
}
