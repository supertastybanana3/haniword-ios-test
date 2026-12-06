//
//  HaniWordLeftPosDumpTests.swift
//  HaniWord (作業の枝だけ): 左の文脈のあとに新しく打ち始めた続きの変換の書き出し。暗号にして置いた組 (欄: 番号・種類・出どころ・左の表記・左の読み・
//  続きの表記・続きの読み・続きのローマ字) を、左の文脈に「左の表記」を入れて「続きのローマ字」をキーボードと同じ順に打ち、
//  場ごと (辞書だけの仮表示・AI の清書・次候補 (空白) で出る一覧) に、行ごとの id と一覧の先頭 5 つ (shown) を JSONL に書き出す (B の ph_count.py ipad で数える形)。
//  入力は HANIWORD_LEFTPOS_INPUT、書き出す先は HANIWORD_LEFTPOS_OUTPUT。
//  HANIWORD_LEFTPOS_MODE: before (直しの前の左の品詞の決め) か after (HaniWordLeftPos の決まりと見分け。(A) は左の表記を確定したとみる)。
//  after では、AI の清書にも左の品詞を効かせた場 (ai_left) も書き出す。記録には数だけを出す
//

import Foundation
@testable import HaniWordEnglish
import HaniWordDomains
@testable import KanaKanjiConverterModule
@testable import KanaKanjiConverterModuleWithDefaultDictionary
import XCTest

final class HaniWordLeftPosDumpTests: XCTestCase {
    private static var zenzWeight: URL? {
        ProcessInfo.processInfo.environment["HANIWORD_ZENZ_WEIGHT"].map { URL(fileURLWithPath: $0) }
            .flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
    }

    private var directory = FileManager.default.temporaryDirectory

    /// 調べ: 予測 (読みの続きを補う候補) を切る
    private var noPrediction = false

    private func options(zenz: URL?, left: String) -> ConvertRequestOptions {
        ConvertRequestOptions(
            N_best: 10, requireJapanesePrediction: self.noPrediction ? .disabled : .autoMix, requireEnglishPrediction: .autoMix, keyboardLanguage: .ja_JP,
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
        let modeName = environment["HANIWORD_LEFTPOS_MODE"] ?? "before"
        // 調べ: 名前が _fresh で終われば、行ごとに新しい変換器を作る (前の行の変換の残りを持ち越さない)
        // 調べ: 頭が助詞の続きの直しのつまみ (_koff 全部切・_kon 1 と 2・_k1 活用の行の控えだけ・_k2 頭の助詞の文節の意味の連接だけ)。変換器を作る前に置く
        var knobName = modeName
        for (suffix, backoff, neutral) in [("_koff", false, false), ("_kon", true, true), ("_k1", true, false), ("_k2", false, true)] where knobName.hasSuffix(suffix) {
            ConjugationRowBackoff.isEnabled = backoff
            RegisteredNode.neutralHeadFunctionClause = neutral
            knobName = String(knobName.dropLast(suffix.count))
        }
        print("HANIWORD_LEFTPOS_DUMP_START knobs backoff=\(ConjugationRowBackoff.isEnabled) neutral=\(RegisteredNode.neutralHeadFunctionClause)")
        // 調べ: _aiph なら AI の清書は頭が助詞の組 (種類 助詞・名詞) の行だけ
        let aiParticleOnly = knobName.hasSuffix("_aiph")
        if aiParticleOnly {
            knobName = String(knobName.dropLast("_aiph".count))
        }
        let noAIName = knobName.hasSuffix("_noai") ? String(knobName.dropLast("_noai".count)) : knobName
        let skipAI = knobName.hasSuffix("_noai")
        self.noPrediction = noAIName.hasSuffix("_nopred")
        let baseName = self.noPrediction ? String(noAIName.dropLast("_nopred".count)) : noAIName
        let fresh = baseName.hasSuffix("_fresh")
        let mode = fresh ? String(baseName.dropLast("_fresh".count)) : baseName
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
        func makeConverter() -> KanaKanjiConverter {
            let converter = KanaKanjiConverter.withDefaultDictionary()
            converter.updateSuppressedReadings(HaniWordDomainDictionaries.suppressedReadings)
        converter.updateValueOverrides(HaniWordDomainDictionaries.valueOverrides)
        converter.updateDomainDictionaries(
            directoryURL: HaniWordDomainDictionaries.directoryURL,
            identifiers: HaniWordDomainDictionaries.allIdentifiers(off: [], dialects: [], internetSlang: false),
            readingCorrectionIdentifiers: HaniWordDomainDictionaries.readingCorrectionIdentifiers(),
            rareSpellingIdentifiers: HaniWordDomainDictionaries.rareSpellingIdentifiers()
            )
            return converter
        }
        var converter = makeConverter()
        var scenes: [String: [String]] = ["dict": [], "ai": [], "space": [], "ai_left": [], "space_left": [], "dict_kl": [], "ai_kl": [], "space_kl": []]
        let encoder = JSONEncoder()
        var currentTarget = ""
        var currentStyles = ""
        func line(_ id: String, _ list: [Candidate]) -> String {
            // 1 番目の候補の語の並び (表記・読み・品詞・印) と、入力中の字・入力の形 (r ローマ字かな・d そのまま) も書く (調べの見分け用)
            let data = list.first?.data.map { "\($0.word)|\($0.ruby)|\($0.lcid)|\($0.metadata.rawValue)" } ?? []
            let object: [String: AnyEncodable] = ["id": AnyEncodable(id), "shown": AnyEncodable(list.prefix(5).map(\.text)), "data": AnyEncodable(data),
                                                  "target": AnyEncodable(currentTarget), "styles": AnyEncodable(currentStyles),
                                                  "values": AnyEncodable(list.prefix(5).map { Double($0.value) })]
            return (try? encoder.encode(object)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        }
        var counts: [String: Int] = [:]
        for row in rows {
            let (id, kind, left, gold, keys) = (row[0], row[1], row[3], row[5], row[7])
            if fresh {
                converter = makeConverter()
            }
            converter.stopComposition()
            HaniWordAutoEnglish.forgetContext()
            let plain = self.options(zenz: nil, left: left)
            // 直しの後: 左の品詞 ((A) 左の表記を確定したとみて、左の読みを辞書だけで引いた表記の合う候補の最後の語。(B) と 1285 は決まりどおり)
            var start: Int? = nil
            if mode == "after", !left.isEmpty {
                let leftReading = row[4]
                var leftComposing = ComposingText()
                leftComposing.insertAtCursorPosition(leftReading, inputStyle: .direct)
                converter.updateLeftContext(rcid: nil)
                let committedRcid = converter.requestCandidates(leftComposing, options: plain).mainResults.first { $0.text == left }?.data.last?.rcid
                converter.stopComposition()
                start = HaniWordLeftPos.startRcid(leftText: left, committed: committedRcid.map { (text: left, rcid: $0) }) { key in
                    var composing = ComposingText()
                    composing.insertAtCursorPosition(key, inputStyle: .direct)
                    let rcid = converter.requestCandidates(composing, options: plain).mainResults.first { $0.text == key }?.data.last?.rcid
                    converter.stopComposition()
                    return rcid
                }
            }
            // 直しの前の左の品詞の決め (左が半角の英字のときだけ 名詞・一般)
            let beforeRcid = HaniWordCandidates.leftContextRcid(leftText: left)
            converter.updateLeftContext(rcid: mode == "after" ? nil : beforeRcid)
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
            currentTarget = composing.convertTarget
            currentStyles = String(composing.input.map { $0.inputStyle == .direct ? "d" : "r" })
            var dictList = converter.requestCandidates(composing, options: plain).mainResults
            if mode == "after", let start, let bosFirst = HaniWordCandidates.firstExactReading(dictList, reading: composing.convertTarget)?.data.first {
                // キーボードの requestCandidatesFromLeftWord と同じ: 文頭からの結果と、左の品詞からつないだ結果を見分けで選ぶ
                converter.updateLeftContext(rcid: start)
                let converted = converter.requestCandidates(composing, options: plain).mainResults
                if let first = HaniWordCandidates.firstExactReading(converted, reading: composing.convertTarget)?.data.first,
                   HaniWordLeftPos.gate(leftFirst: (first.lcid, first.ruby, first.value()), starterConnection: converter.connectionValue(CIDData.BOS.cid, first.lcid), bosFirst: {
                       (bosFirst.lcid, bosFirst.ruby, bosFirst.value())
                   }) {
                    dictList = converted
                }
                converter.updateLeftContext(rcid: nil)
            }
            if HaniWordAutoEnglish.pendingRomanTail(of: composing).isEmpty {
                HaniWordCandidates.preferExactReading(&dictList, reading: composing.convertTarget)
            }
            scenes["dict"]?.append(line(id, dictList))
            // 設定「かなで打った所を英字に変えた候補を自動で選ぶ」がオフ (既定) のときの並べ方
            let klDict = HaniWordKanaLatin.keepingRewritesOutOfFirst(dictList, composing: composing)
            scenes["dict_kl"]?.append(line(id, klDict))
            let dictFirst = dictList.first?.text ?? "-"
            let short = HaniWordLiveStaging.isShort(composing.convertTarget)
            var aiFirst = "-"
            var spaceFirst = dictFirst
            if !skipAI, !aiParticleOnly || kind == "助詞" || kind == "名詞", let zenz = Self.zenzWeight {
                // AI の清書は直しの前と同じ決め (左が英字のときだけ 1285)
                converter.updateLeftContext(rcid: beforeRcid)
                var ai = converter.requestCandidates(composing, options: self.options(zenz: zenz, left: left)).mainResults
                HaniWordCandidates.preferExactReading(&ai, reading: composing.convertTarget)
                scenes["ai"]?.append(line(id, ai))
                aiFirst = ai.first?.text ?? "-"
                // 次候補: 短い入力は辞書の一覧の 1 番目を残して AI の変換を 2 番目に、長い入力は AI の清書の一覧
                let aiBest = HaniWordCandidates.firstExactReading(ai, reading: composing.convertTarget) ?? ai.first
                let space = short ? HaniWordLiveStaging.mixAIBesideDictionary(dictList, ai: aiBest) : ai
                scenes["space"]?.append(line(id, space))
                let klAI = HaniWordKanaLatin.keepingRewritesOutOfFirst(ai, composing: composing)
                scenes["ai_kl"]?.append(line(id, klAI))
                scenes["space_kl"]?.append(line(id, short ? HaniWordLiveStaging.mixAIBesideDictionary(klDict, ai: aiBest) : klAI))
                spaceFirst = space.first?.text ?? "-"
                if mode == "after" {
                    // 参考: AI の清書にも左の品詞を効かせた場 (見分けなし)
                    converter.updateLeftContext(rcid: start)
                    var aiLeft = converter.requestCandidates(composing, options: self.options(zenz: zenz, left: left)).mainResults
                    HaniWordCandidates.preferExactReading(&aiLeft, reading: composing.convertTarget)
                    scenes["ai_left"]?.append(line(id, aiLeft))
                    let aiLeftBest = HaniWordCandidates.firstExactReading(aiLeft, reading: composing.convertTarget) ?? aiLeft.first
                    scenes["space_left"]?.append(line(id, short ? HaniWordLiveStaging.mixAIBesideDictionary(dictList, ai: aiLeftBest) : aiLeft))
                }
            }
            converter.updateLeftContext(rcid: nil)
            for (name, value) in [("dict", dictFirst), ("ai", aiFirst), ("space", spaceFirst)] where value == gold {
                counts["\(kind)_\(name)", default: 0] += 1
            }
        }
        for (scene, lines) in scenes where !lines.isEmpty {
            try (lines.joined(separator: "\n") + "\n").write(to: outputDirectory.appendingPathComponent("leftpos_\(modeName)_\(scene).jsonl"), atomically: true, encoding: .utf8)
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
