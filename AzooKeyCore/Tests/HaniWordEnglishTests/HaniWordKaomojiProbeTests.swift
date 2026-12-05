//
//  HaniWordKaomojiProbeTests.swift
//  HaniWord (作業の枝だけ。main には入れない): 打った列 (暗号にして置いた組) を 1 字ずつ打ち分けに通し、打つたびの候補の一覧・頭の文節の候補・
//  ライブ変換の字を、顔文字の決まりを切ったとき (前の形) と入れたときで書き出す。顔文字がどの道 (辞書の語・利用者辞書の絵文字・AI の変換) から
//  1 番目に来たかを見る。入力は HANIWORD_KAOMOJI_PROBE_INPUT (JSONL: id・keys)、書き出す先は HANIWORD_KAOMOJI_PROBE_OUTPUT。記録には数だけを出す
//

import Foundation
@testable import HaniWordEnglish
import HaniWordDomains
@testable import KanaKanjiConverterModuleWithDefaultDictionary
import SwiftUtils
import XCTest

final class HaniWordKaomojiProbeTests: XCTestCase {
    private struct Input: Decodable {
        let id: String
        let keys: String
    }

    private struct Element: Encodable {
        let w: String
        let r: String
        let l: Int
        let rc: Int
        let m: Int
        let v: Float
        let md: Int
        let k: Bool
    }

    private struct Item: Encodable {
        let text: String
        let k: Bool
        let data: [Element]
    }

    private struct Step: Encodable {
        let n: Int
        let target: String
        let tail: String
        let stage: String
        let top: [Item]
        let clause: [Item]
        let live: String
        let firstK: Int?
        let countK: Int
        let count: Int
    }

    private struct Row: Encodable {
        let id: String
        let variant: String
        let rule: Bool
        let steps: [Step]
    }

    private static var zenzWeight: URL? {
        ProcessInfo.processInfo.environment["HANIWORD_ZENZ_WEIGHT"].map { URL(fileURLWithPath: $0) }
            .flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
    }

    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    private var directory = FileManager.default.temporaryDirectory

    /// キーボードの getConvertRequestOptions と同じ (学習は使わない)。left は AI に渡す左の文脈
    private func options(zenz: URL?, left: String = "") -> ConvertRequestOptions {
        ConvertRequestOptions(
            N_best: 10,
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
            specialCandidateProviders: [.calendar, .commaSeparatedNumber, .emailAddress, .timeExpression, .unicode, .version, .typography],
            zenzaiMode: zenz.map { .on(weight: $0, inferenceLimit: 3, personalizationMode: nil, versionDependentMode: .v3(.init(leftSideContext: left, maxLeftSideContextLength: 20))) } ?? .off,
            metadata: .init(versionString: "HaniWord kaomoji probe")
        )
    }

    /// 本体アプリが書き出すのと同じ形で、絵文字の辞書を利用者辞書に (キーボードは既定で絵文字がオン)
    private func writeEmojiUserDictionary() throws -> Int {
        let storage = self.repoRoot.appendingPathComponent("LocalPackages/AzooKeyKanaKanjiConverter/Sources/KanaKanjiConverterModuleWithDefaultDictionary")
        let emoji = storage.appendingPathComponent("azooKey_emoji_dictionary_storage/EmojiDictionary/emoji_dict_E16.0.txt")
        let chid = storage.appendingPathComponent("azooKey_dictionary_storage/Dictionary/louds/charID.chid")
        guard let text = try? String(contentsOf: emoji, encoding: .utf8), FileManager.default.fileExists(atPath: chid.path) else {
            return 0
        }
        var entries: [DicdataElement] = []
        for line in text.split(separator: "\n") {
            let items = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard items.count == 6 else {
                continue
            }
            let lcid = Int(items[2]) ?? 0
            entries.append(DicdataElement(word: items[1], ruby: items[0], lcid: lcid, rcid: Int(items[3]) ?? lcid, mid: Int(items[4]) ?? 0, value: PValue(items[5]) ?? -30.0))
        }
        try DictionaryBuilder.exportDictionary(entries: entries, to: self.directory, baseName: "user", shardByFirstCharacter: false, charIDFileURL: chid)
        return entries.count
    }

    private func item(_ candidate: Candidate) -> Item {
        Item(text: candidate.text, k: HaniWordKaomoji.containsKaomoji(candidate), data: candidate.data.map {
            Element(w: $0.word, r: $0.ruby, l: $0.lcid, rc: $0.rcid, m: $0.mid, v: Float($0.value()), md: Int($0.metadata.rawValue), k: HaniWordKaomoji.isKaomoji($0))
        })
    }

    /// キーボードの setResult の並べ直し (送り仮名の本則・読み間違い・大文字小文字は、この組では何もしないので除く)
    private func arranged(_ list: [Candidate], clause: [Candidate], english: HaniWordAutoEnglish, input: ComposingText, rule: Bool) -> ([Candidate], [Candidate]) {
        var list = list
        if HaniWordAutoEnglish.pendingRomanTail(of: input).isEmpty {
            HaniWordCandidates.preferExactReading(&list, reading: input.convertTarget)
        }
        HaniWordAutoEnglish.ensureLiteralCandidate(&list, composingText: input)
        english.insertKanaAlternatives(&list, composingText: input)
        HaniWordEmojiCandidates.promote(&list, reading: input.convertTarget)
        guard rule else {
            return (list, clause)
        }
        return (HaniWordKaomoji.movingToEnd(list), HaniWordKaomoji.movingToEnd(clause))
    }

    private func step(_ n: Int, input: ComposingText, stage: String, list: [Candidate], clause: [Candidate], live: String) -> Step {
        let firstK = list.firstIndex(where: HaniWordKaomoji.containsKaomoji)
        return Step(n: n, target: input.convertTarget, tail: HaniWordAutoEnglish.pendingRomanTail(of: input), stage: stage,
                    top: list.prefix(6).map(self.item), clause: clause.prefix(3).map(self.item), live: live,
                    firstK: firstK, countK: list.filter(HaniWordKaomoji.containsKaomoji).count, count: list.count)
    }

    func testKaomojiProbe() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let inputPath = environment["HANIWORD_KAOMOJI_PROBE_INPUT"], FileManager.default.fileExists(atPath: inputPath),
              let outputPath = environment["HANIWORD_KAOMOJI_PROBE_OUTPUT"] else {
            throw XCTSkip("HANIWORD_KAOMOJI_PROBE_INPUT が無いので流さない")
        }
        HaniWordAutoEnglish.prepare()
        let deadline = Date().addingTimeInterval(20)
        while !HaniWordAutoEnglish.isReady && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        XCTAssertTrue(HaniWordAutoEnglish.isReady)
        let outputDirectory = URL(fileURLWithPath: outputPath, isDirectory: true)
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        self.directory = FileManager.default.temporaryDirectory.appendingPathComponent("haniword_kaomoji_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: self.directory) }
        let emojiCount = try self.writeEmojiUserDictionary()
        let inputs = try String(contentsOfFile: inputPath, encoding: .utf8).split(whereSeparator: \.isNewline)
            .compactMap { try? JSONDecoder().decode(Input.self, from: Data($0.utf8)) }
        print("HANIWORD_KAOMOJI_PROBE_START inputs=\(inputs.count) emoji=\(emojiCount) ai=\(Self.zenzWeight != nil)")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        var lines: [String] = []
        var variants: [(String, URL?)] = [("dict", nil)]
        if let zenz = Self.zenzWeight {
            variants.append(("ai", zenz))
        }
        for rule in [false, true] {
            HaniWordKaomoji.isEnabled = rule
            defer { HaniWordKaomoji.isEnabled = true }
            for (variant, zenz) in variants {
                var firstKaomoji = 0
                var liveKaomoji = 0
                for input in inputs {
                    let converter = KanaKanjiConverter.withDefaultDictionary()
                    converter.updateSuppressedReadings(HaniWordDomainDictionaries.suppressedReadings)
                    converter.updateValueOverrides(HaniWordDomainDictionaries.valueOverrides)
                    converter.updateDomainDictionaries(
                        directoryURL: HaniWordDomainDictionaries.directoryURL,
                        identifiers: HaniWordDomainDictionaries.allIdentifiers(off: [], dialects: [], internetSlang: false),
                        readingCorrectionIdentifiers: HaniWordDomainDictionaries.readingCorrectionIdentifiers(),
                        rareSpellingIdentifiers: HaniWordDomainDictionaries.rareSpellingIdentifiers()
                    )
                    HaniWordAutoEnglish.forgetContext()
                    var english = HaniWordAutoEnglish()
                    var composing = ComposingText()
                    var steps: [Step] = []
                    var settled: (reading: String, text: String)? = nil
                    let plain = self.options(zenz: nil)
                    for (n, c) in input.keys.enumerated() {
                        let key = String(c)
                        if !english.scriptInput(key, composingText: &composing, textBefore: composing.isEmpty ? "" : nil) {
                            english.willInput(key, inputStyle: .roman2kana, composingText: composing, textBefore: composing.isEmpty ? "" : nil)
                            composing.insertAtCursorPosition(HaniWordAutoEnglish.keySymbolForm(key), inputStyle: .roman2kana)
                            english.didInput(composingText: &composing)
                        }
                        // 打つあいだは辞書だけ (仮表示)
                        let draft = converter.requestCandidates(composing, options: plain)
                        let (list, clause) = self.arranged(draft.mainResults, clause: draft.firstClauseResults, english: english, input: composing, rule: rule)
                        let tail = HaniWordAutoEnglish.pendingRomanTail(of: composing)
                        let live: String
                        if !tail.isEmpty {
                            let reading = String(composing.convertTarget.dropLast(tail.count))
                            live = (settled?.reading == reading ? settled!.text : reading) + tail
                        } else {
                            live = HaniWordCandidates.firstExactReading(list, reading: composing.convertTarget)?.text ?? composing.convertTarget
                            settled = (composing.convertTarget, live)
                        }
                        steps.append(self.step(n + 1, input: composing, stage: "draft", list: list, clause: clause, live: live))
                        // 手が止まったら AI で清書 (6 字までの短い入力・打ちかけの子音があるときはしない)
                        if let zenz, tail.isEmpty, !HaniWordLiveStaging.isShort(composing.convertTarget) {
                            let refine = converter.requestCandidates(composing, options: self.options(zenz: zenz))
                            let (rlist, rclause) = self.arranged(refine.mainResults, clause: refine.firstClauseResults, english: english, input: composing, rule: rule)
                            let rlive = HaniWordCandidates.firstExactReading(rlist, reading: composing.convertTarget)?.text ?? composing.convertTarget
                            settled = (composing.convertTarget, rlive)
                            steps.append(self.step(n + 1, input: composing, stage: "refine", list: rlist, clause: rclause, live: rlive))
                        }
                    }
                    // 次候補 (空白) で打ち終える: 打ち終えの区切りで入れ直し、長い入力は AI の清書、短い入力は辞書の一覧の 2 番目に AI の変換
                    _ = english.finish(composingText: &composing)
                    let draft = converter.requestCandidates(composing, options: plain)
                    var (list, clause) = self.arranged(draft.mainResults, clause: draft.firstClauseResults, english: english, input: composing, rule: rule)
                    if let zenz {
                        let ai = converter.requestCandidates(composing, options: self.options(zenz: zenz))
                        if HaniWordLiveStaging.isShort(composing.convertTarget) {
                            let aiBest = HaniWordCandidates.firstExactReading(ai.mainResults, reading: composing.convertTarget) ?? ai.mainResults.first
                            list = HaniWordLiveStaging.mixAIBesideDictionary(list, ai: aiBest)
                            if rule {
                                list = HaniWordKaomoji.movingToEnd(list)
                            }
                        } else {
                            (list, clause) = self.arranged(ai.mainResults, clause: ai.firstClauseResults, english: english, input: composing, rule: rule)
                        }
                    }
                    let finishStep = self.step(0, input: composing, stage: "space", list: list, clause: clause, live: list.first?.text ?? "")
                    steps.append(finishStep)
                    firstKaomoji += steps.filter { $0.firstK == 0 }.count
                    liveKaomoji += steps.filter { live in HaniWordKaomoji.isKaomoji(live.live) || live.top.first(where: { $0.text == live.live })?.k == true }.count
                    let row = Row(id: input.id, variant: variant, rule: rule, steps: steps)
                    lines.append(String(decoding: try encoder.encode(row), as: UTF8.self))
                }
                print("HANIWORD_KAOMOJI_PROBE_SUMMARY variant=\(variant) rule=\(rule) first_kaomoji_steps=\(firstKaomoji) live_kaomoji_steps=\(liveKaomoji)")
            }
        }
        try (lines.joined(separator: "\n") + "\n").write(to: outputDirectory.appendingPathComponent("kaomoji_probe.jsonl"), atomically: true, encoding: .utf8)
    }

    private struct EnglishKanaInput: Decodable {
        let id: String
        let keys: String
        /// 英字の語 (打ち分けで英字のまま入れた形) と、そのすぐ後ろのかなの打った列
        let eng: String
        let kana: String
    }

    private struct EnglishKanaRow: Encodable {
        let id: String
        let variant: String
        /// whole: 打った列をそのまま (キーボードと同じ)。kana: かなだけ (左の文脈なし)。kana_left: かなだけで、AI に英字の語を左の文脈として渡す
        let mode: String
        let stage: String
        let target: String
        let top: [Item]
        let clause: [Item]
        let live: String
    }

    /// 英字の語のすぐ後ろのかなが、文の頭として変換されていないかの調べ。入力は HANIWORD_EK_PROBE_INPUT (JSONL: id・keys・eng・kana)
    func testEnglishKanaProbe() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let inputPath = environment["HANIWORD_EK_PROBE_INPUT"], FileManager.default.fileExists(atPath: inputPath),
              let outputPath = environment["HANIWORD_KAOMOJI_PROBE_OUTPUT"] else {
            throw XCTSkip("HANIWORD_EK_PROBE_INPUT が無いので流さない")
        }
        HaniWordAutoEnglish.prepare()
        let deadline = Date().addingTimeInterval(20)
        while !HaniWordAutoEnglish.isReady && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        let outputDirectory = URL(fileURLWithPath: outputPath, isDirectory: true)
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        self.directory = FileManager.default.temporaryDirectory.appendingPathComponent("haniword_ek_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: self.directory) }
        _ = try self.writeEmojiUserDictionary()
        let inputs = try String(contentsOfFile: inputPath, encoding: .utf8).split(whereSeparator: \.isNewline)
            .compactMap { try? JSONDecoder().decode(EnglishKanaInput.self, from: Data($0.utf8)) }
        print("HANIWORD_EK_PROBE_START inputs=\(inputs.count) ai=\(Self.zenzWeight != nil)")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        var lines: [String] = []
        var variants: [(String, URL?)] = [("dict", nil)]
        if let zenz = Self.zenzWeight {
            variants.append(("ai", zenz))
        }
        func newConverter() -> KanaKanjiConverter {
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
        for (variant, zenz) in variants {
            for input in inputs {
                // whole: キーボードと同じく 1 字ずつ打ち分けに通し、打ち終えた所の仮表示 (辞書だけ) と清書 (AI)、次候補 (空白) で打ち終えた所
                let converter = newConverter()
                HaniWordAutoEnglish.forgetContext()
                var english = HaniWordAutoEnglish()
                var composing = ComposingText()
                for c in input.keys {
                    let key = String(c)
                    if !english.scriptInput(key, composingText: &composing, textBefore: composing.isEmpty ? "" : nil) {
                        english.willInput(key, inputStyle: .roman2kana, composingText: composing, textBefore: composing.isEmpty ? "" : nil)
                        composing.insertAtCursorPosition(HaniWordAutoEnglish.keySymbolForm(key), inputStyle: .roman2kana)
                        english.didInput(composingText: &composing)
                    }
                    _ = converter.requestCandidates(composing, options: self.options(zenz: nil))
                }
                let inputRow = input
                func record(_ mode: String, _ stage: String, _ input: ComposingText, _ result: ConversionResult) {
                    let (list, clause) = self.arranged(result.mainResults, clause: result.firstClauseResults, english: english, input: input, rule: true)
                    let live = HaniWordCandidates.firstExactReading(list, reading: input.convertTarget)?.text ?? input.convertTarget
                    let row = EnglishKanaRow(id: inputRow.id, variant: variant, mode: mode, stage: stage, target: input.convertTarget,
                                             top: list.prefix(6).map(self.item), clause: clause.prefix(3).map(self.item), live: live)
                    if let line = try? encoder.encode(row) {
                        lines.append(String(decoding: line, as: UTF8.self))
                    }
                }
                record("whole", "draft", composing, converter.requestCandidates(composing, options: self.options(zenz: nil)))
                if let zenz {
                    record("whole", "refine", composing, converter.requestCandidates(composing, options: self.options(zenz: zenz)))
                }
                _ = english.finish(composingText: &composing)
                record("whole", "space", composing, converter.requestCandidates(composing, options: self.options(zenz: zenz)))
                // kana: かなだけを文の頭として / kana_left: かなだけで、AI に英字の語を左の文脈として
                var kana = ComposingText()
                for c in input.kana {
                    kana.insertAtCursorPosition(String(c), inputStyle: .roman2kana)
                }
                let kanaConverter = newConverter()
                record("kana", "space", kana, kanaConverter.requestCandidates(kana, options: self.options(zenz: zenz)))
                if zenz != nil {
                    let leftConverter = newConverter()
                    record("kana_left", "space", kana, leftConverter.requestCandidates(kana, options: self.options(zenz: zenz, left: input.eng)))
                }
                // kana_leftpos: かなだけで、辞書の変換の頭を 名詞・一般 の右からつなぐ (確定済みの英字の後ろに打ち始めたとき。updateLeftContext)
                let posConverter = newConverter()
                posConverter.updateLeftContext(rcid: CIDData.一般名詞.cid)
                record("kana_leftpos", "space", kana, posConverter.requestCandidates(kana, options: self.options(zenz: zenz, left: input.eng)))
            }
        }
        try (lines.joined(separator: "\n") + "\n").write(to: outputDirectory.appendingPathComponent("ek_probe.jsonl"), atomically: true, encoding: .utf8)
        print("HANIWORD_EK_PROBE_SUMMARY rows=\(lines.count)")
    }

    private struct StagedRow: Encodable {
        let id: String
        /// pause_each: 打つたびに手が止まる (清書できる所では毎回清書)。no_pause: 清書しない
        let scenario: String
        let n: Int
        let target: String
        /// draft: 辞書だけの一覧の 1 番目 (読みが同じ最初)。kept_anchor / kept_rest: 清書した前のほうを残した仮表示 (つなぎで切れた・切れず後ろだけを文の頭から)。
        /// tail: 打ちかけの子音。refine: 清書。space: 次候補
        let path: String
        let live: String
        let front: String?
        let liveData: [Element]
    }

    /// キーボードの setResult の段取り (仮表示・清書・清書した前のほうを残す仮表示) を再現して、打つたびのライブ変換の字と作った道を書き出す
    func testStagedLiveProbe() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let inputPath = environment["HANIWORD_EK_PROBE_INPUT"], FileManager.default.fileExists(atPath: inputPath),
              let outputPath = environment["HANIWORD_KAOMOJI_PROBE_OUTPUT"], let zenz = Self.zenzWeight else {
            throw XCTSkip("HANIWORD_EK_PROBE_INPUT か AI の重みが無いので流さない")
        }
        HaniWordAutoEnglish.prepare()
        let deadline = Date().addingTimeInterval(20)
        while !HaniWordAutoEnglish.isReady && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        let outputDirectory = URL(fileURLWithPath: outputPath, isDirectory: true)
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        self.directory = FileManager.default.temporaryDirectory.appendingPathComponent("haniword_staged_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: self.directory) }
        _ = try self.writeEmojiUserDictionary()
        let inputs = try String(contentsOfFile: inputPath, encoding: .utf8).split(whereSeparator: \.isNewline)
            .compactMap { try? JSONDecoder().decode(EnglishKanaInput.self, from: Data($0.utf8)) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        var lines: [String] = []
        let plain = self.options(zenz: nil)
        let ai = self.options(zenz: zenz)
        func adjusted(_ candidate: Candidate) -> Candidate {
            // LiveConversionManager.adjustCandidate と同じ (最後の要素の読みが 1 字なら、その要素をひらがなに)
            guard let last = candidate.data.last, last.ruby.count < 2 else {
                return candidate
            }
            let hira = last.ruby.toHiragana()
            let element = DicdataElement(word: hira, ruby: last.ruby, lcid: last.lcid, rcid: last.rcid, mid: last.mid, value: last.value())
            return Candidate(text: candidate.data.dropLast().map(\.word).joined() + hira, value: candidate.value, composingCount: candidate.composingCount, lastMid: candidate.lastMid, data: Array(candidate.data.dropLast()) + [element])
        }
        for (scenario, latinNoun) in [("pause_each", false), ("no_pause", false), ("pause_each_c", true), ("no_pause_c", true)] {
            HaniWordProbeFlags.latinCharAsNoun = latinNoun
            defer { HaniWordProbeFlags.latinCharAsNoun = false }
            for input in inputs {
                let converter = KanaKanjiConverter.withDefaultDictionary()
                converter.updateSuppressedReadings(HaniWordDomainDictionaries.suppressedReadings)
                converter.updateValueOverrides(HaniWordDomainDictionaries.valueOverrides)
                converter.updateDomainDictionaries(
                    directoryURL: HaniWordDomainDictionaries.directoryURL,
                    identifiers: HaniWordDomainDictionaries.allIdentifiers(off: [], dialects: [], internetSlang: false),
                    readingCorrectionIdentifiers: HaniWordDomainDictionaries.readingCorrectionIdentifiers(),
                    rareSpellingIdentifiers: HaniWordDomainDictionaries.rareSpellingIdentifiers()
                )
                HaniWordAutoEnglish.forgetContext()
                var english = HaniWordAutoEnglish()
                var composing = ComposingText()
                var refinedFront: HaniWordLiveStaging.RefinedFront? = nil
                var settled: (reading: String, candidate: Candidate)? = nil
                func emit(_ n: Int, _ path: String, _ candidate: Candidate?, _ text: String) {
                    let row = StagedRow(id: input.id, scenario: scenario, n: n, target: composing.convertTarget, path: path, live: text, front: refinedFront?.text,
                                        liveData: (candidate?.data ?? []).map { Element(w: $0.word, r: $0.ruby, l: $0.lcid, rc: $0.rcid, m: $0.mid, v: Float($0.value()), md: Int($0.metadata.rawValue), k: false) })
                    if let line = try? encoder.encode(row) {
                        lines.append(String(decoding: line, as: UTF8.self))
                    }
                }
                for (index, c) in input.keys.enumerated() {
                    let key = String(c)
                    if !english.scriptInput(key, composingText: &composing, textBefore: composing.isEmpty ? "" : nil) {
                        english.willInput(key, inputStyle: .roman2kana, composingText: composing, textBefore: composing.isEmpty ? "" : nil)
                        composing.insertAtCursorPosition(HaniWordAutoEnglish.keySymbolForm(key), inputStyle: .roman2kana)
                        english.didInput(composingText: &composing)
                    }
                    let n = index + 1
                    // 仮表示 (辞書だけ)
                    let draft = converter.requestCandidates(composing, options: plain)
                    let (list, _) = self.arranged(draft.mainResults, clause: draft.firstClauseResults, english: english, input: composing, rule: true)
                    let tail = HaniWordAutoEnglish.pendingRomanTail(of: composing)
                    let reading = HaniWordCandidates.katakana(composing.convertTarget)
                    var kept: (Candidate, String)? = nil
                    if let front = refinedFront {
                        if !reading.hasPrefix(front.reading) {
                            refinedFront = nil
                        } else if reading.count > front.reading.count, tail.isEmpty {
                            var anchored = composing
                            anchored.prefixComplete(composingCount: .surfaceCount(front.reading.count - front.anchorReadingCount))
                            let anchoredResults = converter.requestCandidates(anchored, options: plain).mainResults
                            if let best = HaniWordCandidates.firstExactReading(anchoredResults, reading: anchored.convertTarget),
                               let rest = HaniWordLiveStaging.rest(of: best, anchorReadingCount: front.anchorReadingCount) {
                                kept = (HaniWordLiveStaging.composite(front: front, rest: rest, inputCount: composing.input.count), "kept_anchor")
                            } else {
                                var restInput = composing
                                restInput.prefixComplete(composingCount: .surfaceCount(front.reading.count))
                                // キーボードと同じく、後ろだけの変換は前のほうの最後の語の右からつなぐ
                                converter.updateLeftContext(rcid: front.data.last?.rcid)
                                let restResults = converter.requestCandidates(restInput, options: plain).mainResults
                                converter.updateLeftContext(rcid: nil)
                                if let restBest = HaniWordCandidates.firstExactReading(restResults, reading: restInput.convertTarget) {
                                    kept = (HaniWordLiveStaging.composite(front: front, rest: restBest.data, inputCount: composing.input.count), "kept_rest")
                                }
                            }
                        }
                    }
                    if let keptPair = kept {
                        let path = keptPair.1
                        let candidate = adjusted(keptPair.0)
                        settled = (composing.convertTarget, candidate)
                        emit(n, path, candidate, candidate.text)
                    } else if !tail.isEmpty {
                        let base = String(composing.convertTarget.dropLast(tail.count))
                        let text = (settled?.reading == base ? settled!.candidate.text : base) + tail
                        emit(n, "tail", nil, text)
                    } else if let first = HaniWordCandidates.firstExactReading(list, reading: composing.convertTarget) {
                        let candidate = adjusted(first)
                        settled = (composing.convertTarget, candidate)
                        emit(n, "draft", candidate, candidate.text)
                    } else {
                        emit(n, "draft", nil, composing.convertTarget)
                    }
                    // 手が止まって清書 (6 字までの短い入力・打ちかけの子音があるときはしない)
                    if scenario.hasPrefix("pause_each"), tail.isEmpty, !HaniWordLiveStaging.isShort(composing.convertTarget) {
                        let refine = converter.requestCandidates(composing, options: ai)
                        let (rlist, _) = self.arranged(refine.mainResults, clause: refine.firstClauseResults, english: english, input: composing, rule: true)
                        if let first = HaniWordCandidates.firstExactReading(rlist, reading: composing.convertTarget) {
                            let candidate = adjusted(first)
                            settled = (composing.convertTarget, candidate)
                            refinedFront = HaniWordLiveStaging.front(of: candidate)
                            emit(n, "refine", candidate, candidate.text)
                        }
                    }
                }
                _ = english.finish(composingText: &composing)
                let space = converter.requestCandidates(composing, options: ai)
                let (slist, _) = self.arranged(space.mainResults, clause: space.firstClauseResults, english: english, input: composing, rule: true)
                emit(0, "space", slist.first, slist.first?.text ?? "")
            }
        }
        try (lines.joined(separator: "\n") + "\n").write(to: outputDirectory.appendingPathComponent("staged_probe.jsonl"), atomically: true, encoding: .utf8)
        print("HANIWORD_EK_PROBE_SUMMARY staged_rows=\(lines.count)")
    }
}
