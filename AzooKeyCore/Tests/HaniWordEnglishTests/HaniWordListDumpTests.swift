//
//  HaniWordListDumpTests.swift
//  HaniWord: 調べ (作業の枝だけ)。打った並びを、キーボードと同じ順に 1 字ずつ打ち (英字の打ち分けつき)、キーボードと同じ設定の変換器で、
//  辞書だけ・AI ありの一覧を、変換器の生の並びと setResult の並べ直しのあとの並びで書き出す。ライブ変換の字と頭の文節の候補も。
//  頭の文節を確定して先へ進む流れ (rest) も、正しい文の頭に合う頭の候補を選んだときの残りの一覧を書く。
//  入力は環境変数 HANIWORD_LISTDUMP_INPUT (JSONL: id・keys・gold)、書き出す先は HANIWORD_LISTDUMP_OUTPUT。記録には数だけ
//

import Foundation
import HaniWordDomains
@testable import HaniWordEnglish
import KanaKanjiConverterModuleWithDefaultDictionary
import XCTest

final class HaniWordListDumpTests: XCTestCase {
    private struct Input: Decodable {
        let id: String
        let keys: String
        let gold: String?
    }

    private var directory = FileManager.default.temporaryDirectory
    private var okuriganaMemo: [String: DicdataElement?] = [:]
    /// 同音語の全文の線 (nil なら足さない)。AI ありの一覧だけにかける (キーボードと同じ)
    private var homophoneMargin: Float?
    private var homophoneSpans = false
    private var homophoneFallback = false
    /// 調べ: 同音語の全文の、1 番の語の並び (語/品詞/値) と、語だけの形・まとまりの形それぞれの替えた全文 (差・替えた語の並び)
    private var homophoneDebug: [String: Any] = [:]

    private static var zenzWeight: URL? {
        ProcessInfo.processInfo.environment["HANIWORD_ZENZ_WEIGHT"].map { URL(fileURLWithPath: $0) }
            .flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
    }

    private func options(zenz: URL?, left: String, nBest: Int = 10) -> ConvertRequestOptions {
        ConvertRequestOptions(
            N_best: nBest,
            requireJapanesePrediction: .autoMix,
            requireEnglishPrediction: .autoMix,
            keyboardLanguage: .ja_JP,
            englishCandidateInRoman2KanaInput: true,
            fullWidthRomanCandidate: true,
            halfWidthKanaCandidate: true,
            learningType: .nothing,
            maxMemoryCount: 0,
            memoryDirectoryURL: self.directory,
            sharedContainerURL: self.directory,
            textReplacer: .withDefaultEmojiDictionary(),
            specialCandidateProviders: [.calendar, .commaSeparatedNumber, .emailAddress, .timeExpression, .unicode, .version],
            zenzaiMode: zenz.map { .on(weight: $0, inferenceLimit: 3, personalizationMode: nil, versionDependentMode: .v3(.init(leftSideContext: left, maxLeftSideContextLength: 20))) } ?? .off,
            metadata: .init(versionString: "HaniWord list dump")
        )
    }

    private static func hiragana(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.map { scalar in
            (0x30A1 ... 0x30F6).contains(scalar.value) ? Unicode.Scalar(scalar.value - 0x60) ?? scalar : scalar
        }))
    }

    /// キーボードの InputManager.input と同じ順に打つ
    private func type(_ keys: String) -> (HaniWordAutoEnglish, ComposingText) {
        var english = HaniWordAutoEnglish()
        var composing = ComposingText()
        for c in keys {
            let key = String(c)
            if english.scriptInput(key, composingText: &composing, textBefore: composing.isEmpty ? "" : nil) {
                continue
            }
            english.willInput(key, inputStyle: .roman2kana, composingText: composing, textBefore: composing.isEmpty ? "" : nil)
            composing.insertAtCursorPosition(HaniWordAutoEnglish.keySymbolForm(key), inputStyle: .roman2kana)
            english.didInput(composingText: &composing)
        }
        return (english, composing)
    }

    private func okuriganaLookup(_ converter: KanaKanjiConverter, ruby: String, word: String, lcid: Int, rcid: Int) -> DicdataElement? {
        let key = "\(ruby)\t\(word)\t\(lcid)\t\(rcid)"
        if let hit = self.okuriganaMemo[key] {
            return hit
        }
        var composing = ComposingText()
        composing.insertAtCursorPosition(Self.hiragana(ruby), inputStyle: .direct)
        let found = converter.requestCandidates(composing, options: self.options(zenz: nil, left: "")).mainResults
            .first { $0.data.count == 1 && $0.data[0].ruby == ruby && $0.data[0].word == word && $0.data[0].lcid == lcid && $0.data[0].rcid == rcid }?.data.first
        self.okuriganaMemo[key] = found
        return found
    }

    /// キーボードの setResult の並べ直し (同じ順。学習の語の繰り上げ・語の途中の差し込み・同音の選び直しは、学習なし・左右の文脈なしなので除く)。段ごとの並びも返す
    private func arranged(_ list: [Candidate], converter: KanaKanjiConverter, english: HaniWordAutoEnglish, input: ComposingText) -> ([Candidate], [String: [String]]) {
        var stages: [String: [String]] = [:]
        let reading = input.convertTarget
        let note = { (name: String, list: [Candidate]) in stages[name] = list.prefix(12).map(\.text) }
        var list = list
        if LiveConversionManager.prefersExactReading && HaniWordAutoEnglish.pendingRomanTail(of: input).isEmpty {
            HaniWordCandidates.preferExactReading(&list, reading: reading)
        }
        note("1_exact", list)
        HaniWordAutoEnglish.ensureLiteralCandidate(&list, composingText: input)
        english.insertKanaAlternatives(&list, composingText: input)
        note("2_english", list)
        list = HaniWordCandidates.placingPredictionsAfterHeads(list, reading: reading)
        note("3_predictions", list)
        if let margin = self.homophoneMargin, self.lastZenzOn {
            var lookupOptions = self.options(zenz: nil, left: "")
            lookupOptions.N_best = 20
            var memo: [String: [[DicdataElement]]] = [:]
            let lookup = { (element: DicdataElement, useSpans: Bool) -> [[DicdataElement]] in
                let key = "\(element.ruby)\t\(useSpans)"
                if let hit = memo[key] {
                    return hit
                }
                var composing = ComposingText()
                composing.insertAtCursorPosition(Self.hiragana(element.ruby), inputStyle: .direct)
                let found = converter.dictionaryCoverCandidates(composing, options: lookupOptions, maxWords: useSpans ? 3 : 2)
                memo[key] = found
                return found
            }
            if let first = list.first {
                let describe = { (data: [DicdataElement]) in data.map { "\($0.word)/\($0.lcid)/\(String(format: "%.2f", Double($0.value())))" }.joined(separator: " ") }
                var debug: [String: Any] = ["first": describe(first.data), "firstPath": Double(converter.pathValue(first.data))]
                for spans in [false, true] {
                    let found = HaniWordHomophoneList.spotVariants(first.data, alternatives: { lookup($0, spans) }, pathValue: { converter.pathValue($0) },
                                                                   margin: margin, excluded: [first.text], spans: spans)
                    debug[spans ? "z" : "x"] = found.map { ["text": $0.data.map(\.word).joined(), "gap": Double($0.gap), "replaced": describe([$0.replaced]),
                                                            "replacement": describe($0.replacement), "path": Double(converter.pathValue($0.data))] as [String: Any] }
                }
                self.homophoneDebug = debug
            }
            if self.homophoneFallback {
                let result = HaniWordHomophoneList.insertingWithFallback(list, reading: reading, margin: margin, alternatives: lookup,
                                                                         pathValue: { converter.pathValue($0) })
                list = result.candidates
                self.homophoneDebug["added"] = result.added
                self.homophoneDebug["usedSpans"] = result.usedSpans
            } else {
                let spans = self.homophoneSpans
                list = HaniWordHomophoneList.inserting(list, reading: reading, margin: margin, spans: spans, alternatives: { lookup($0, spans) },
                                                       pathValue: { converter.pathValue($0) }).candidates
            }
            note("3b_homophones", list)
        }
        HaniWordEmojiCandidates.promote(&list, reading: reading)
        list = HaniWordOkurigana.reordering(list, reading: HaniWordCandidates.katakana(reading)) { ruby, word, lcid, rcid in
            self.okuriganaLookup(converter, ruby: ruby, word: word, lcid: lcid, rcid: rcid)
        }
        note("4_emoji_okurigana", list)
        if HaniWordMisreadings.matches(reading: reading) {
            let ruby = HaniWordCandidates.katakana(reading)
            list = HaniWordMisreadings.inserting(list, reading: reading, text: \.text) { form in
                Candidate(text: form, value: -20, composingCount: .inputCount(input.input.count), lastMid: MIDData.一般.mid,
                          data: [DicdataElement(word: form, ruby: ruby, cid: CIDData.固有名詞.cid, mid: MIDData.一般.mid, value: -20)])
            }
        }
        if let head = list.first, let data = HaniWordCaseAlternate.wordOnly(data: head.data, text: head.text, alternates: english.caseAlternates) {
            let alternate = Candidate(text: data.map(\.word).joined(), value: head.value, composingCount: .surfaceCount(data.map(\.ruby).joined().count),
                                      lastMid: data.last?.mid ?? head.lastMid, data: data)
            let homophones = Set((self.homophoneDebug["added"] as? [String: String])?.keys.map { $0 } ?? [])
            list = HaniWordCaseAlternate.placing(list, alternate: alternate, homophones: homophones, keepSecond: false, text: \.text)
        }
        note("5_misreading_case", list)
        list = HaniWordKaomoji.movingToEnd(list)
        list = HaniWordCandidates.movingHalfwidthKanaToEnd(list, reading: reading)
        note("6_kaomoji_halfwidth", list)
        return (list, stages)
    }

    private static func describe(_ candidate: Candidate, reading: String) -> [String] {
        let target = HaniWordCandidates.katakana(reading)
        let ruby = HaniWordCandidates.reading(of: candidate)
        let kind = ruby == target ? "f" : (!ruby.isEmpty && ruby.count < target.count && target.hasPrefix(ruby) ? "h" : "o")
        let parts = candidate.data.map { "\($0.word)/\($0.lcid)" }.joined(separator: " ")
        return [candidate.text, Self.hiragana(ruby), kind, String(format: "%.2f", Double(candidate.value)), parts]
    }

    private var lastZenzOn = false

    private func snapshot(_ converter: KanaKanjiConverter, english: HaniWordAutoEnglish, input: ComposingText, zenz: URL?, left: String) -> [String: Any] {
        self.lastZenzOn = zenz != nil
        self.homophoneDebug = [:]
        let result = converter.requestCandidates(input, options: self.options(zenz: zenz, left: left))
        let reading = input.convertTarget
        let (shown, stages) = self.arranged(result.mainResults, converter: converter, english: english, input: input)
        let live = LiveConversionManager(enabled: true)
        let liveText = live.updateWithNewResults(input, shown, firstClauseResults: result.firstClauseResults,
                                                 convertTargetCursorPosition: input.convertTargetCursorPosition, convertTarget: reading)
        // 全文の候補を広く (N-best 50、辞書だけ): 同音語が奥にあるか
        let wide = converter.requestCandidates(input, options: self.options(zenz: nil, left: left, nBest: 50)).mainResults
            .filter { HaniWordCandidates.reading(of: $0) == HaniWordCandidates.katakana(reading) }.prefix(12).map(\.text)
        converter.stopComposition()
        return [
            "reading": reading,
            "raw": result.mainResults.prefix(20).map { Self.describe($0, reading: reading) },
            "shown": shown.prefix(20).map { Self.describe($0, reading: reading) },
            "first": shown.first?.text ?? "",
            "live": liveText,
            "firstClause": result.firstClauseResults.prefix(8).map { Self.describe($0, reading: reading) },
            "stages": stages,
            "hmdebug": self.homophoneDebug,
            "wideFull": Array(wide),
        ]
    }

    func testDumpLists() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let inputPath = environment["HANIWORD_LISTDUMP_INPUT"], FileManager.default.fileExists(atPath: inputPath),
              let outputPath = environment["HANIWORD_LISTDUMP_OUTPUT"] else {
            throw XCTSkip("no input")
        }
        HaniWordAutoEnglish.prepare()
        let deadline = Date().addingTimeInterval(20)
        while !HaniWordAutoEnglish.isReady && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        let outputDirectory = URL(fileURLWithPath: outputPath, isDirectory: true)
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        self.directory = FileManager.default.temporaryDirectory.appendingPathComponent("haniword_listdump_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: self.directory) }
        let inputs = try String(contentsOfFile: inputPath, encoding: .utf8).split(whereSeparator: \.isNewline)
            .compactMap { try? JSONDecoder().decode(Input.self, from: Data($0.utf8)) }
        var variants: [(String, URL?)] = [("dict", nil)]
        if let zenz = Self.zenzWeight {
            variants.append(("ai", zenz))
        }
        print("HANIWORD_LISTDUMP_START inputs=\(inputs.count) ai=\(Self.zenzWeight != nil)")
        var lines: [String] = []
        let labels: [String] = ["off"] + (ProcessInfo.processInfo.environment["HANIWORD_LISTDUMP_HM"] ?? "").split(separator: ",").map(String.init)
        for label in labels {
        let letters = String(label.prefix { $0.isLetter })
        let margin = label == "off" ? nil : Float(label.dropFirst(letters.count))
        self.homophoneMargin = margin
        self.homophoneSpans = letters.hasPrefix("z")
        self.homophoneFallback = letters.hasPrefix("xz")
        for (variant, zenz) in variants {
            let converter = KanaKanjiConverter.withDefaultDictionary()
            converter.updateSuppressedReadings(HaniWordDomainDictionaries.suppressedReadings)
            converter.updateValueOverrides(HaniWordDomainDictionaries.valueOverrides)
            converter.updateDomainDictionaries(
                directoryURL: HaniWordDomainDictionaries.directoryURL,
                identifiers: HaniWordDomainDictionaries.allIdentifiers(off: [], dialects: [], internetSlang: false),
                readingCorrectionIdentifiers: HaniWordDomainDictionaries.readingCorrectionIdentifiers(),
                rareSpellingIdentifiers: HaniWordDomainDictionaries.rareSpellingIdentifiers()
            )
            converter.updateDomainPredictionRestriction(domains: HaniWordDomainDictionaries.predictionRestrictedIdentifiers,
                                                        minimumRatio: HaniWordDomainDictionaries.predictionMinimumRatio)
            for input in inputs {
                HaniWordAutoEnglish.forgetContext()
                converter.stopComposition()
                let (english, composing) = self.type(input.keys)
                var row: [String: Any] = ["id": input.id, "variant": variant, "keys": input.keys, "english": english.englishActive, "hm": label]
                row["top"] = self.snapshot(converter, english: english, input: composing, zenz: zenz, left: "")
                // 頭の文節を確定して先へ進む流れ: 正しい文の頭に合う頭の候補 (読みの長い順) を選び、残りを左の文脈つきで変換し直す (2 段まで)
                if let gold = input.gold {
                    var rest: [[String: Any]] = []
                    var left = ""
                    var remainingKeys = composing
                    for _ in 0 ..< 2 {
                        let result = converter.requestCandidates(remainingKeys, options: self.options(zenz: zenz, left: left))
                        converter.stopComposition()
                        let heads = result.firstClauseResults + result.mainResults.filter { HaniWordCandidates.reading(of: $0).count < remainingKeys.convertTarget.count }
                        guard let head = heads.first(where: { gold.hasPrefix(left + $0.text) && !$0.text.isEmpty }) else {
                            break
                        }
                        let rubyCount = HaniWordCandidates.reading(of: head).count
                        var next = remainingKeys
                        next.prefixComplete(composingCount: .surfaceCount(rubyCount))
                        left += head.text
                        if next.isEmpty {
                            break
                        }
                        let index = (result.mainResults.firstIndex { $0.text == head.text }).map { $0 + 1 } ?? -1
                        var step = self.snapshot(converter, english: english, input: next, zenz: zenz, left: left)
                        step["chosenHead"] = head.text
                        step["chosenHeadIndexInMain"] = index
                        rest.append(step)
                        remainingKeys = next
                    }
                    row["rest"] = rest
                }
                let data = try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys])
                lines.append(String(decoding: data, as: UTF8.self))
            }
        }
        }
        try (lines.joined(separator: "\n") + "\n").write(to: outputDirectory.appendingPathComponent("listdump.jsonl"), atomically: true, encoding: .utf8)
        print("HANIWORD_LISTDUMP_SUMMARY rows=\(lines.count)")
    }
}
