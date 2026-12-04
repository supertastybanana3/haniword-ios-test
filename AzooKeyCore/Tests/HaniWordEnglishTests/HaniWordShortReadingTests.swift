//
//  HaniWordShortReadingTests.swift
//  HaniWord: 調べ。かな 2 字の読みを、キーボードの変換と同じ形 (直接の入力・既定の辞書・AI あり〈重みがあれば〉) で変換し、
//  読みがそのまま合う 1 番目と一覧の頭を記録する (記号が 1 番になる読みを見る)
//

import Foundation
@testable import HaniWordEnglish
import KanaKanjiConverterModuleWithDefaultDictionary
import XCTest

final class HaniWordShortReadingTests: XCTestCase {
    private static var zenzWeight: URL? {
        ProcessInfo.processInfo.environment["HANIWORD_ZENZ_WEIGHT"].map { URL(fileURLWithPath: $0) }
            .flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
    }

    private static func options(zenz: URL?) -> ConvertRequestOptions {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("haniword_short_tests", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return ConvertRequestOptions(
            N_best: 10,
            requireJapanesePrediction: .autoMix,
            requireEnglishPrediction: .autoMix,
            keyboardLanguage: .ja_JP,
            englishCandidateInRoman2KanaInput: true,
            fullWidthRomanCandidate: true,
            halfWidthKanaCandidate: true,
            learningType: .nothing,
            maxMemoryCount: 0,
            memoryDirectoryURL: directory,
            sharedContainerURL: directory,
            textReplacer: .empty,
            specialCandidateProviders: [.calendar, .commaSeparatedNumber, .emailAddress, .timeExpression, .unicode, .version],
            zenzaiMode: zenz.map { .on(weight: $0, inferenceLimit: 3, personalizationMode: nil, versionDependentMode: .v3(.init(leftSideContext: "", maxLeftSideContextLength: 20))) } ?? .off,
            metadata: .init(versionString: "HaniWord tests")
        )
    }

    private static func isSymbolOnly(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.allSatisfy { c in
            switch c.properties.generalCategory {
            case .otherSymbol, .mathSymbol, .modifierSymbol, .currencySymbol, .otherPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation,
                 .initialPunctuation, .finalPunctuation, .nonspacingMark, .enclosingMark, .format:
                return true
            default:
                return c.properties.isEmojiPresentation || c.value == 0xFE0F
            }
        }
    }

    /// かな 2 字の読み全部 (清音・濁音・半濁音・小さい ゃゅょっ・ー) で、読みがそのまま合う 1 番目が記号になる数 (辞書だけ・AI あり)。
    /// AI ありは、辞書だけの一覧に記号がある読みだけ変換する
    func testSymbolFirstCount() throws {
        let kana = Array("あいうえおかきくけこさしすせそたちつてとなにぬねのはひふへほまみむめもやゆよらりるれろわをんがぎぐげござじずぜぞだぢづでどばびぶべぼぱぴぷぺぽゃゅょっー")
        let dictionary = KanaKanjiConverter.withDefaultDictionary()
        let plain = Self.options(zenz: nil)
        var withSymbol: [String] = []
        var dictFirst = 0
        for a in kana {
            for b in kana {
                let reading = String([a, b])
                var composing = ComposingText()
                composing.insertAtCursorPosition(reading, inputStyle: .direct)
                let results = dictionary.requestCandidates(composing, options: plain).mainResults
                dictionary.stopComposition()
                let target = HaniWordCandidates.katakana(reading)
                let exact = results.filter { HaniWordCandidates.reading(of: $0) == target }
                if exact.contains(where: { Self.isSymbolOnly($0.text) }) {
                    withSymbol.append(reading)
                }
                if let first = exact.first, Self.isSymbolOnly(first.text) {
                    dictFirst += 1
                    print("HANIWORD_SHORT_SYM dict \(reading) \(first.text)")
                }
            }
        }
        var aiFirst = 0
        if let zenz = Self.zenzWeight {
            let converter = KanaKanjiConverter.withDefaultDictionary()
            let options = Self.options(zenz: zenz)
            for reading in withSymbol {
                var composing = ComposingText()
                composing.insertAtCursorPosition(reading, inputStyle: .direct)
                let results = converter.requestCandidates(composing, options: options).mainResults
                converter.stopComposition()
                if let first = HaniWordCandidates.firstExactReading(results, reading: reading), Self.isSymbolOnly(first.text) {
                    aiFirst += 1
                    print("HANIWORD_SHORT_SYM ai \(reading) \(first.text)")
                }
            }
        }
        print("HANIWORD_SHORT_SYM_SUMMARY readings=\(kana.count * kana.count) with_symbol=\(withSymbol.count) dict_first=\(dictFirst) ai_first=\(aiFirst) ai=\(Self.zenzWeight != nil)")
    }

    func testShortReadingsFirstCandidate() throws {
        let readings = ["まる", "まど", "ばつ", "かく", "さんかく", "しかく", "ほし", "こめ", "やじるし", "おんぷ"]
        for (label, zenz) in [("dict", nil as URL?), ("ai", Self.zenzWeight)] {
            if label == "ai" && zenz == nil {
                continue
            }
            let converter = KanaKanjiConverter.withDefaultDictionary()
            let options = Self.options(zenz: zenz)
            for reading in readings {
                var composing = ComposingText()
                composing.insertAtCursorPosition(reading, inputStyle: .direct)
                let results = converter.requestCandidates(composing, options: options).mainResults
                converter.stopComposition()
                let first = HaniWordCandidates.firstExactReading(results, reading: reading)?.text ?? "-"
                print("HANIWORD_SHORT_AI \(label) \(reading) first_exact=\(first) main=\(results.prefix(6).map(\.text))")
            }
        }
    }
}
