//
//  HaniWordOkuriganaPathTests.swift
//  HaniWord: 送り仮名の本則の形の並べ直しが、ふつうの変換のどの段で効くか・効かないかを記録する (辞書だけ・AI あり、ライブ変換の字)。
//  例は自作の短い文
//

import Foundation
@testable import HaniWordEnglish
import KanaKanjiConverterModuleWithDefaultDictionary
import XCTest

@MainActor
final class HaniWordOkuriganaPathTests: XCTestCase {
    private static var zenzWeight: URL? {
        ProcessInfo.processInfo.environment["HANIWORD_ZENZ_WEIGHT"].map { URL(fileURLWithPath: $0) }
            .flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
    }

    private static func options(zenz: URL?, learning: LearningType, directory: URL) -> ConvertRequestOptions {
        ConvertRequestOptions(
            N_best: 10,
            requireJapanesePrediction: .autoMix,
            requireEnglishPrediction: .autoMix,
            keyboardLanguage: .ja_JP,
            englishCandidateInRoman2KanaInput: true,
            fullWidthRomanCandidate: true,
            halfWidthKanaCandidate: true,
            learningType: learning,
            maxMemoryCount: 65536,
            memoryDirectoryURL: directory,
            sharedContainerURL: directory,
            textReplacer: .empty,
            specialCandidateProviders: [],
            zenzaiMode: zenz.map { .on(weight: $0, inferenceLimit: 3, personalizationMode: nil, versionDependentMode: .v3(.init(leftSideContext: "", maxLeftSideContextLength: 20))) } ?? .off,
            typoCorrectionMode: .disabled,
            metadata: .init(versionString: "HaniWord tests")
        )
    }

    /// 打った列を 1 字ずつ入れ、最後の候補欄の頭 5 つとライブ変換の字を、並べ直しの前と後で
    private func run(_ keys: String, converter: KanaKanjiConverter, options: ConvertRequestOptions, plain: ConvertRequestOptions, label: String) {
        var composing = ComposingText()
        var last: ConversionResult?
        for key in keys {
            composing.insertAtCursorPosition(String(key), inputStyle: .roman2kana)
            last = converter.requestCandidates(composing.prefixToCursorPosition(), options: options)
        }
        guard var results = last else {
            return
        }
        let input = composing.prefixToCursorPosition()
        HaniWordCandidates.preferExactReading(&results.mainResults, reading: input.convertTarget)
        let before = results.mainResults
        let liveBefore = LiveConversionManager(enabled: true).updateWithNewResults(input, before, firstClauseResults: results.firstClauseResults, convertTargetCursorPosition: input.convertTargetCursorPosition, convertTarget: input.convertTarget)
        let after = HaniWordOkurigana.reordering(before, reading: HaniWordCandidates.katakana(input.convertTarget)) { ruby, word, lcid, rcid in
            var c = ComposingText()
            c.insertAtCursorPosition(ruby.toHiragana(), inputStyle: .direct)
            return converter.requestCandidates(c, options: plain).mainResults
                .first { $0.data.count == 1 && $0.data[0].ruby == ruby && $0.data[0].word == word && $0.data[0].lcid == lcid && $0.data[0].rcid == rcid }?.data.first
        }
        let liveAfter = LiveConversionManager(enabled: true).updateWithNewResults(input, after, firstClauseResults: results.firstClauseResults, convertTargetCursorPosition: input.convertTargetCursorPosition, convertTarget: input.convertTarget)
        let words = before.first.map { $0.data.map { "\($0.word)/\($0.lcid)/\($0.metadata.contains(.isLearned) ? "L" : "-")" } } ?? []
        print("HANIWORD_OKURI_PATH \(label) \(keys) before=\(before.prefix(5).map(\.text)) live=\(liveBefore) words=\(words) after=\(after.prefix(5).map(\.text)) live=\(liveAfter)")
        converter.stopComposition()
    }

    func testWhereAllowedFormComesFrom() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("haniword_okuri_path_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let sentences = ["owari", "owarino", "owariga", "owarida", "natunoowari", "maturi", "maturida", "natumaturi"]
        let plain = Self.options(zenz: nil, learning: .nothing, directory: directory)
        for (label, zenz) in [("dict", nil as URL?), ("ai", Self.zenzWeight)] {
            if label == "ai" && zenz == nil {
                continue
            }
            let converter = KanaKanjiConverter.withDefaultDictionary()
            let options = Self.options(zenz: zenz, learning: .nothing, directory: directory)
            for keys in sentences {
                self.run(keys, converter: converter, options: options, plain: plain, label: label)
            }
        }
        // 学習に 終 が入っているとき (1 番をそのまま確定したのと同じ)
        let learnDirectory = directory.appendingPathComponent("learn", isDirectory: true)
        try FileManager.default.createDirectory(at: learnDirectory, withIntermediateDirectories: true)
        let converter = KanaKanjiConverter.withDefaultDictionary()
        let learning = Self.options(zenz: nil, learning: .inputAndOutput, directory: learnDirectory)
        var composing = ComposingText()
        composing.insertAtCursorPosition("おわり", inputStyle: .direct)
        if let allowed = converter.requestCandidates(composing, options: learning).mainResults.first(where: { $0.text == "終" && $0.data.count == 1 }) {
            converter.updateLearningData(allowed)
            converter.updateLearningData(allowed)
        }
        converter.stopComposition()
        for keys in ["owari", "owarino", "natunoowari"] {
            self.run(keys, converter: converter, options: learning, plain: plain, label: "learned")
        }
    }
}
