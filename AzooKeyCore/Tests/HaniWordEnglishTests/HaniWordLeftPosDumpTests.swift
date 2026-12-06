//
//  HaniWordLeftPosDumpTests.swift
//  HaniWord (作業の枝だけ): 左の文脈のあとに新しく打ち始めた続きの変換の書き出し。暗号にして置いた組 (欄: 番号・種類・出どころ・左の表記・左の読み・
//  続きの表記・続きの読み・続きのローマ字) を、左の文脈に「左の表記」を入れて「続きのローマ字」をキーボードと同じ順に打ち、
//  場ごと (辞書だけの仮表示・AI の清書・次候補 (空白) で出る一覧) に、行ごとの id と一覧の先頭 5 つ (shown) を JSONL に書き出す (B の ph_count.py ipad で数える形)。
//  入力は HANIWORD_LEFTPOS_INPUT、書き出す先は HANIWORD_LEFTPOS_OUTPUT。
//  HANIWORD_LEFTPOS_MODE は before (今のキーボードの左の品詞の決め) だけ。記録には数だけを出す
//

import Foundation
@testable import HaniWordEnglish
import HaniWordDomains
@testable import KanaKanjiConverterModuleWithDefaultDictionary
import XCTest

final class HaniWordLeftPosDumpTests: XCTestCase {
    private static var zenzWeight: URL? {
        ProcessInfo.processInfo.environment["HANIWORD_ZENZ_WEIGHT"].map { URL(fileURLWithPath: $0) }
            .flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
    }

    private var directory = FileManager.default.temporaryDirectory

    private func options(zenz: URL?, left: String) -> ConvertRequestOptions {
        ConvertRequestOptions(
            N_best: 10, requireJapanesePrediction: .autoMix, requireEnglishPrediction: .autoMix, keyboardLanguage: .ja_JP,
            englishCandidateInRoman2KanaInput: true, fullWidthRomanCandidate: true, halfWidthKanaCandidate: true,
            learningType: .nothing, maxMemoryCount: 0, memoryDirectoryURL: self.directory, sharedContainerURL: self.directory,
            textReplacer: .withDefaultEmojiDictionary(),
            specialCandidateProviders: [.calendar, .commaSeparatedNumber, .emailAddress, .timeExpression, .unicode, .version, .typography],
            zenzaiMode: zenz.map { .on(weight: $0, inferenceLimit: 3, personalizationMode: nil, versionDependentMode: .v3(.init(leftSideContext: left, maxLeftSideContextLength: 20))) } ?? .off,
            metadata: .init(versionString: "HaniWord leftpos dump")
        )
    }

    func testDumpLeftPos() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let inputPath = environment["HANIWORD_LEFTPOS_INPUT"], FileManager.default.fileExists(atPath: inputPath),
              let outputPath = environment["HANIWORD_LEFTPOS_OUTPUT"] else {
            throw XCTSkip("HANIWORD_LEFTPOS_INPUT が無いので流さない")
        }
        let mode = environment["HANIWORD_LEFTPOS_MODE"] ?? "before"
        HaniWordAutoEnglish.prepare()
        let deadline = Date().addingTimeInterval(20)
        while !HaniWordAutoEnglish.isReady && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        let outputDirectory = URL(fileURLWithPath: outputPath, isDirectory: true)
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        self.directory = FileManager.default.temporaryDirectory.appendingPathComponent("haniword_leftpos_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: self.directory) }
        let rows = try String(contentsOfFile: inputPath, encoding: .utf8).split(whereSeparator: \.isNewline)
            .filter { !$0.hasPrefix("#") }
            .map { $0.split(separator: "\t", omittingEmptySubsequences: false).map(String.init) }
            .filter { $0.count >= 8 }
        print("HANIWORD_LEFTPOS_DUMP_START rows=\(rows.count) mode=\(mode) ai=\(Self.zenzWeight != nil)")
        let converter = KanaKanjiConverter.withDefaultDictionary()
        converter.updateSuppressedReadings(HaniWordDomainDictionaries.suppressedReadings)
        converter.updateValueOverrides(HaniWordDomainDictionaries.valueOverrides)
        converter.updateDomainDictionaries(
            directoryURL: HaniWordDomainDictionaries.directoryURL,
            identifiers: HaniWordDomainDictionaries.allIdentifiers(off: [], dialects: [], internetSlang: false),
            readingCorrectionIdentifiers: HaniWordDomainDictionaries.readingCorrectionIdentifiers(),
            rareSpellingIdentifiers: HaniWordDomainDictionaries.rareSpellingIdentifiers()
        )
        var scenes: [String: [String]] = ["dict": [], "ai": [], "space": []]
        let encoder = JSONEncoder()
        func line(_ id: String, _ list: [Candidate]) -> String {
            let object: [String: AnyEncodable] = ["id": AnyEncodable(id), "shown": AnyEncodable(list.prefix(5).map(\.text))]
            return (try? encoder.encode(object)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        }
        var counts: [String: Int] = [:]
        for row in rows {
            let (id, kind, left, gold, keys) = (row[0], row[1], row[3], row[5], row[7])
            converter.stopComposition()
            HaniWordAutoEnglish.forgetContext()
            // 今のキーボードの左の品詞の決め (左が半角の英字のときだけ 名詞・一般)
            converter.updateLeftContext(rcid: HaniWordCandidates.leftContextRcid(leftText: left))
            let plain = self.options(zenz: nil, left: left)
            var english = HaniWordAutoEnglish()
            var composing = ComposingText()
            for c in keys {
                let key = String(c)
                if !english.scriptInput(key, composingText: &composing, textBefore: composing.isEmpty ? left : nil) {
                    english.willInput(key, inputStyle: .roman2kana, composingText: composing, textBefore: composing.isEmpty ? left : nil)
                    composing.insertAtCursorPosition(HaniWordAutoEnglish.keySymbolForm(key), inputStyle: .roman2kana)
                    english.didInput(composingText: &composing)
                }
                _ = converter.requestCandidates(composing, options: plain)
            }
            var dictList = converter.requestCandidates(composing, options: plain).mainResults
            if HaniWordAutoEnglish.pendingRomanTail(of: composing).isEmpty {
                HaniWordCandidates.preferExactReading(&dictList, reading: composing.convertTarget)
            }
            scenes["dict"]?.append(line(id, dictList))
            let dictFirst = dictList.first?.text ?? "-"
            let short = HaniWordLiveStaging.isShort(composing.convertTarget)
            var aiFirst = "-"
            var spaceFirst = dictFirst
            if let zenz = Self.zenzWeight {
                var ai = converter.requestCandidates(composing, options: self.options(zenz: zenz, left: left)).mainResults
                HaniWordCandidates.preferExactReading(&ai, reading: composing.convertTarget)
                scenes["ai"]?.append(line(id, ai))
                aiFirst = ai.first?.text ?? "-"
                // 次候補: 短い入力は辞書の一覧の 1 番目を残して AI の変換を 2 番目に、長い入力は AI の清書の一覧
                let aiBest = HaniWordCandidates.firstExactReading(ai, reading: composing.convertTarget) ?? ai.first
                let space = short ? HaniWordLiveStaging.mixAIBesideDictionary(dictList, ai: aiBest) : ai
                scenes["space"]?.append(line(id, space))
                spaceFirst = space.first?.text ?? "-"
            }
            converter.updateLeftContext(rcid: nil)
            for (name, value) in [("dict", dictFirst), ("ai", aiFirst), ("space", spaceFirst)] where value == gold {
                counts["\(kind)_\(name)", default: 0] += 1
            }
        }
        for (scene, lines) in scenes where !lines.isEmpty {
            try (lines.joined(separator: "\n") + "\n").write(to: outputDirectory.appendingPathComponent("leftpos_\(mode)_\(scene).jsonl"), atomically: true, encoding: .utf8)
        }
        // 記録には数だけ (種類ごとの正解の数)
        print("HANIWORD_LEFTPOS_DUMP_SUMMARY mode=\(mode) \(counts.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))")
    }
}

/// 書き出しの JSON の値 (字と字の並び)
private struct AnyEncodable: Encodable {
    private let encodeValue: (Encoder) throws -> Void
    init<T: Encodable>(_ value: T) {
        self.encodeValue = value.encode
    }
    func encode(to encoder: Encoder) throws {
        try self.encodeValue(encoder)
    }
}
