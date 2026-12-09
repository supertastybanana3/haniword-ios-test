//
//  HaniWordLearnCtxDumpTests.swift
//  HaniWord (作業の枝だけ): 学習が空のときの変換の 1 番の書き出し (型 5 の直しの前後・型 7 のつまみの切と入)。
//  暗号にして置いた組 (欄: 番号・種類・出どころ・左の表記・左の読み・正解・読み・ローマ字) を、学習の種類はキーボードの既定 (入力と出力)、
//  覚えた物が空の置き場で変換し、行ごとの id と一覧の先頭 5 つ (shown) を JSONL に書き出す (leftpos_dump と同じ形)。
//  - ローマ字の欄がある行: キーボードと同じ順に 1 字ずつ打ち (打つたびに変換)、場 dict (辞書だけ) と ai (AI の清書) を書く
//    形の名前に t7 を含めば、同じローマ字を一度に入れて 1 回だけ変換した一覧も場 once に書く
//  - ローマ字の欄が空の行: 読みを、場 dict は一度に入れて変換し、場 inc は短い頭から 1 字ずつ打ち足して (打つたびに変換) 最後の一覧を書く
//  入力は HANIWORD_LEFTPOS_INPUT、書き出す先は HANIWORD_LEFTPOS_OUTPUT、形は HANIWORD_LEFTPOS_MODE (カンマで並べると順に流す)。
//  形の名前: t7on を含めば型 7 の案 1 (文頭の下限 −3.5) を入れる (ほかは切)。_noai で終われば AI を流さない。記録には数だけを出す
//  learn_gold / learn_top を含めば学習ありの通し: 行の順に打ち、一覧 (dict) を書いてから、キーボードの確定と同じく学習の守りを通して覚える
//  (覚える候補は、一覧に正解と同じ字の候補があればそれ。無ければ learn_gold は覚えない、learn_top は 1 番目)。覚えた物は形の中で積もる
//  覚えた行は、覚えた直後に同じ並びを打ち直した一覧も場 relearn に書く (覚えなかった行は shown が空の行。行の順は dict と同じ)
//

import Foundation
import HaniWordDomains
@testable import HaniWordLearning
@testable import HaniWordEnglish
@testable import KanaKanjiConverterModule
@testable import KanaKanjiConverterModuleWithDefaultDictionary
import XCTest

final class HaniWordLearnCtxDumpTests: XCTestCase {
    private static var zenzWeight: URL? {
        ProcessInfo.processInfo.environment["HANIWORD_ZENZ_WEIGHT"].map { URL(fileURLWithPath: $0) }
            .flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
    }

    private var directory = FileManager.default.temporaryDirectory

    /// キーボードの getConvertRequestOptions と同じ (学習は入力と出力。覚えた物の置き場は空)
    private func options(zenz: URL?, left: String = "") -> ConvertRequestOptions {
        ConvertRequestOptions(
            N_best: 10, requireJapanesePrediction: .autoMix, requireEnglishPrediction: .autoMix, keyboardLanguage: .ja_JP,
            englishCandidateInRoman2KanaInput: true, fullWidthRomanCandidate: true, halfWidthKanaCandidate: true,
            learningType: .inputAndOutput, maxMemoryCount: 65536, memoryDirectoryURL: self.directory, sharedContainerURL: self.directory,
            textReplacer: .withDefaultEmojiDictionary(),
            specialCandidateProviders: [.calendar, .commaSeparatedNumber, .emailAddress, .timeExpression, .unicode, .version, .typography],
            zenzaiMode: zenz.map { .on(weight: $0, inferenceLimit: 3, personalizationMode: nil, versionDependentMode: .v3(.init(leftSideContext: left, maxLeftSideContextLength: 20))) } ?? .off,
            metadata: .init(versionString: "HaniWord learnctx dump")
        )
    }

    private func makeConverter() -> KanaKanjiConverter {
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

    /// キーボードの setResult と同じ並べ直し (打った読みの候補を 1 番目に・枝の直しの並べ直し)
    private func arranged(_ list: [Candidate], composing: ComposingText) -> [Candidate] {
        var list = list
        if HaniWordAutoEnglish.pendingRomanTail(of: composing).isEmpty {
            HaniWordCandidates.preferExactReading(&list, reading: composing.convertTarget)
            list = HaniWordLearnCtxDumpKnobs.arrange(list, reading: composing.convertTarget)
        }
        return list
    }

    func testDumpLearnCtx() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let inputPath = environment["HANIWORD_LEFTPOS_INPUT"], FileManager.default.fileExists(atPath: inputPath),
              let outputPath = environment["HANIWORD_LEFTPOS_OUTPUT"] else {
            throw XCTSkip("HANIWORD_LEFTPOS_INPUT が無いので流さない")
        }
        let modeNames = (environment["HANIWORD_LEFTPOS_MODE"] ?? "ai").split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        HaniWordAutoEnglish.prepare()
        let deadline = Date().addingTimeInterval(20)
        while !HaniWordAutoEnglish.isReady && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        let outputDirectory = URL(fileURLWithPath: outputPath, isDirectory: true)
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let rows = try String(contentsOfFile: inputPath, encoding: .utf8).split(whereSeparator: \.isNewline)
            .filter { !$0.hasPrefix("#") }
            .map { $0.split(separator: "\t", omittingEmptySubsequences: false).map(String.init) }
            .filter { $0.count >= 8 }
        let encoder = JSONEncoder()
        for modeName in modeNames {
            HaniWordLearnCtxDumpKnobs.apply(t7on: modeName.contains("t7on"))
            let skipAI = modeName.hasSuffix("_noai") || modeName == "noai"
            let learnPolicy: String? = modeName.contains("learn_gold") ? "gold" : modeName.contains("learn_top") ? "top" : nil
            if learnPolicy != nil {
                // キーボードと同じ学習の守り (表を読み終えるまで待つ)
                HaniWordLearningGuard.install()
                let guardStart = Date()
                let guardDeadline = guardStart.addingTimeInterval(900)
                while !HaniWordLearningGuard.isReady && Date() < guardDeadline {
                    Thread.sleep(forTimeInterval: 0.05)
                }
                _ = HaniWordLearningGuard.consumeTablesJustLoaded()
                print("HANIWORD_LEFTPOS_DUMP_START learn=\(learnPolicy ?? "-") guardReady=\(HaniWordLearningGuard.isReady) waited=\(Int(Date().timeIntervalSince(guardStart)))s")
                // 守りの表を読み終える前は確定を覚えない (キーボードと同じ) ので、読めないまま流すと学習の通しにならない。その形は流さない
                guard HaniWordLearningGuard.isReady else {
                    XCTFail("学習の守りの表を読み終えなかった (\(modeName))")
                    continue
                }
            }
            print("HANIWORD_LEFTPOS_DUMP_START rows=\(rows.count) mode=\(modeName) ai=\(Self.zenzWeight != nil && !skipAI) knobs=\(HaniWordLearnCtxDumpKnobs.describe())")
            // 覚えた物の置き場は形ごとに新しく空のもの
            self.directory = FileManager.default.temporaryDirectory.appendingPathComponent("haniword_learnctx_\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: self.directory) }
            let converter = self.makeConverter()
            // 場ごとの書き出し (1 行ずつ足す。途中で止まっても書けた所までは残る)
            var handles: [String: FileHandle] = [:]
            func write(_ scene: String, _ line: String) {
                if handles[scene] == nil {
                    let url = outputDirectory.appendingPathComponent("leftpos_\(modeName)_\(scene).jsonl")
                    FileManager.default.createFile(atPath: url.path, contents: nil)
                    handles[scene] = try? FileHandle(forWritingTo: url)
                }
                handles[scene]?.write(Data((line + "\n").utf8))
            }
            defer { handles.values.forEach { try? $0.close() } }
            // 種類 probe の行は、一覧の頭 40 まで (all) も書く (語が一覧に出るかの確かめ)
            let allFor = Set(rows.filter { $0[1] == "probe" }.map { $0[0] })
            func line(_ id: String, _ list: [Candidate], _ composing: ComposingText) -> String {
                let data = list.first?.data.map { "\($0.word)|\($0.ruby)|\($0.lcid)|\($0.metadata.rawValue)" } ?? []
                let object: [String: AnyEncodable] = ["id": AnyEncodable(id), "shown": AnyEncodable(list.prefix(5).map(\.text)), "data": AnyEncodable(data),
                                                      "target": AnyEncodable(composing.convertTarget),
                                                      "styles": AnyEncodable(String(composing.input.map { $0.inputStyle == .direct ? "d" : "r" })),
                                                      "values": AnyEncodable(list.prefix(5).map { Double($0.value) }),
                                                      "all": AnyEncodable(allFor.contains(id) ? list.prefix(40).map(\.text) : [])]
                return (try? encoder.encode(object)).map { String(decoding: $0, as: UTF8.self) } ?? ""
            }
            var counts: [String: Int] = [:]
            let plain = self.options(zenz: nil)
            for row in rows {
                let (id, kind, gold, reading, keys) = (row[0], row[1], row[5], row[6], row[7])
                converter.stopComposition()
                HaniWordAutoEnglish.forgetContext()
                converter.haniwordAtSentenceStart = true
                if keys.isEmpty {
                    // 一度に入れた読み
                    var whole = ComposingText()
                    whole.insertAtCursorPosition(reading, inputStyle: .direct)
                    let wholeList = self.arranged(converter.requestCandidates(whole, options: plain).mainResults, composing: whole)
                    write("dict", line(id, wholeList, whole))
                    converter.stopComposition()
                    // 短い頭から 1 字ずつ打ち足した読み
                    var growing = ComposingText()
                    for c in reading {
                        growing.insertAtCursorPosition(String(c), inputStyle: .direct)
                        _ = converter.requestCandidates(growing, options: plain)
                    }
                    let growingList = self.arranged(converter.requestCandidates(growing, options: plain).mainResults, composing: growing)
                    write("inc", line(id, growingList, growing))
                    converter.stopComposition()
                    counts["\(kind)_n", default: 0] += 1
                    if wholeList.first?.text == gold { counts["\(kind)_dict", default: 0] += 1 }
                    if growingList.first?.text == gold { counts["\(kind)_inc", default: 0] += 1 }
                    if wholeList.first?.text != growingList.first?.text { counts["\(kind)_incdiff", default: 0] += 1 }
                    continue
                }
                // 左の文脈 (欄 4・5)。キーボードの setResult と同じく、文や句の始まりでなければ短い入力の文頭の下限を当てない
                let (left, leftReading) = (row[3], row[4])
                converter.haniwordAtSentenceStart = HaniWordLeftPos.endsSentence(left)
                converter.updateLeftContext(rcid: nil)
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
                var dictList = self.arranged(converter.requestCandidates(composing, options: plain).mainResults, composing: composing)
                if !left.isEmpty {
                    // キーボードの requestCandidatesFromLeftWord と同じ: 文頭からの結果と、左の語の品詞からつないだ結果を見分けで選ぶ
                    var leftComposing = ComposingText()
                    leftComposing.insertAtCursorPosition(leftReading, inputStyle: .direct)
                    let committedRcid = leftReading.isEmpty ? nil : converter.requestCandidates(leftComposing, options: plain).mainResults.first { $0.text == left }?.data.last?.rcid
                    converter.stopComposition()
                    let start = HaniWordLeftPos.startRcid(leftText: left, committed: committedRcid.map { (text: left, rcid: $0) }) { key in
                        var tail = ComposingText()
                        tail.insertAtCursorPosition(key, inputStyle: .direct)
                        let rcid = converter.requestCandidates(tail, options: plain).mainResults.first { $0.text == key }?.data.last?.rcid
                        converter.stopComposition()
                        return rcid
                    }
                    let bos = converter.requestCandidates(composing, options: plain).mainResults
                    if let start, let bosFirst = HaniWordCandidates.firstExactReading(bos, reading: composing.convertTarget)?.data.first {
                        converter.updateLeftContext(rcid: start)
                        let converted = converter.requestCandidates(composing, options: plain).mainResults
                        if let first = HaniWordCandidates.firstExactReading(converted, reading: composing.convertTarget)?.data.first,
                           HaniWordLeftPos.gate(leftFirst: (first.lcid, first.ruby, first.value()), starterConnection: converter.connectionValue(CIDData.BOS.cid, first.lcid), bosFirst: {
                               (bosFirst.lcid, bosFirst.ruby, bosFirst.value())
                           }) {
                            dictList = self.arranged(converted, composing: composing)
                            counts["\(kind)_leftused", default: 0] += 1
                        } else {
                            dictList = self.arranged(bos, composing: composing)
                        }
                        converter.updateLeftContext(rcid: nil)
                    } else {
                        dictList = self.arranged(bos, composing: composing)
                    }
                }
                write("dict", line(id, dictList, composing))
                if modeName.contains("kb") {
                    // キーボードの setResult の後ろの段を順に当て、段ごとの一覧を書く (kb1 = 辞書に無い語の救い、kb2 = 英字のままの候補と英字の所のかな・カタカナ、
                    // kb3 = かなで打った所を英字に替えた候補を 1 番目にしない・半角カナを後ろへ)。どの段で 1 番が替わるかを見る
                    var kb = dictList
                    if HaniWordUnknownRescue.isEnabled, let first = kb.first, HaniWordCandidates.reading(of: first) == HaniWordCandidates.katakana(composing.convertTarget) {
                        let isPrefix = { (prefixReading: String) -> Bool in
                            var c = ComposingText()
                            c.insertAtCursorPosition(prefixReading.toHiragana(), inputStyle: .direct)
                            return converter.dictionaryWordCandidates(c, options: plain).contains {
                                $0.ruby == prefixReading && $0.lcid == $0.rcid && HaniWordUnknownRescue.prefixCids.contains($0.lcid)
                            }
                        }
                        if let rescued = HaniWordUnknownRescue.rescue(first.data, leftRcid: nil, plain: .katakana, connection: { converter.connectionValue($0, $1) }, isPrefixReading: isPrefix) {
                            kb.removeAll { $0.text == rescued.text }
                            kb.insert(Candidate(text: rescued.text, value: first.value, composingCount: first.composingCount, lastMid: first.lastMid, data: rescued.data), at: 0)
                            counts["\(kind)_rescued", default: 0] += 1
                        }
                    }
                    write("kb1", line(id, kb, composing))
                    HaniWordAutoEnglish.ensureLiteralCandidate(&kb, composingText: composing)
                    english.insertKanaAlternatives(&kb, composingText: composing)
                    write("kb2", line(id, kb, composing))
                    kb = HaniWordKanaLatin.keepingRewritesOutOfFirst(kb, composing: composing)
                    kb = HaniWordCandidates.movingHalfwidthKanaToEnd(kb, reading: composing.convertTarget)
                    write("kb3", line(id, kb, composing))
                }
                if modeName.contains("t7") {
                    // 型 7 の形では、同じローマ字を一度に入れて 1 回だけ変換した一覧も書く (場 once。英字の打ち分けは通さない)
                    converter.stopComposition()
                    var once = ComposingText()
                    once.insertAtCursorPosition(keys.map { HaniWordAutoEnglish.keySymbolForm(String($0)) }.joined(), inputStyle: .roman2kana)
                    let onceList = self.arranged(converter.requestCandidates(once, options: plain).mainResults, composing: once)
                    write("once", line(id, onceList, once))
                    if onceList.first?.text != dictList.first?.text { counts["\(kind)_oncediff", default: 0] += 1 }
                    converter.stopComposition()
                }
                counts["\(kind)_n", default: 0] += 1
                if dictList.first?.text == gold { counts["\(kind)_dict", default: 0] += 1 }
                if let learnPolicy {
                    // キーボードの complete と同じ: 守りを通れば覚える (ふつうの強さ)、通らなければ覚えない形で渡す
                    if let pick = dictList.first(where: { $0.text == gold }) ?? (learnPolicy == "top" ? dictList.first : nil) {
                        if HaniWordLearningGuard.admit(pick) {
                            converter.updateLearningData(pick, strength: .normal)
                            counts["learned", default: 0] += 1
                        } else {
                            converter.updateLearningData(HaniWordLearningGuard.notLearned(pick))
                            counts["not_admitted", default: 0] += 1
                        }
                        if pick.text == gold { counts["picked_gold", default: 0] += 1 }
                        // 覚えた直後に同じ並びを打ち直した一覧 (場 relearn。覚えた要素が格子に入って効いているかを、1 番の語の並びの学習の印で見る)
                        converter.stopComposition()
                        HaniWordAutoEnglish.forgetContext()
                        var again = HaniWordAutoEnglish()
                        var retyped = ComposingText()
                        for c in keys {
                            let key = String(c)
                            if !again.scriptInput(key, composingText: &retyped, textBefore: retyped.isEmpty ? "" : nil) {
                                again.willInput(key, inputStyle: .roman2kana, composingText: retyped, textBefore: retyped.isEmpty ? "" : nil)
                                retyped.insertAtCursorPosition(HaniWordAutoEnglish.keySymbolForm(key), inputStyle: .roman2kana)
                                again.didInput(composingText: &retyped)
                            }
                            _ = converter.requestCandidates(retyped, options: plain)
                        }
                        let relearned = self.arranged(converter.requestCandidates(retyped, options: plain).mainResults, composing: retyped)
                        write("relearn", line(id, relearned, retyped))
                        if relearned.first?.text == pick.text { counts["relearn_same", default: 0] += 1 }
                        if relearned.first?.data.contains(where: { $0.metadata.contains(.isLearned) }) == true { counts["relearn_marked", default: 0] += 1 }
                    } else {
                        write("relearn", line(id, [], composing))
                    }
                    converter.stopComposition()
                    continue
                }
                if !skipAI, let zenz = Self.zenzWeight {
                    // AI の清書は、キーボードと同じく英字の語のすぐ後ろだけ 名詞・一般 からつなぐ。AI には左の文脈の字も渡す
                    converter.updateLeftContext(rcid: HaniWordCandidates.leftContextRcid(leftText: left))
                    let ai = self.arranged(converter.requestCandidates(composing, options: self.options(zenz: zenz, left: left)).mainResults, composing: composing)
                    converter.updateLeftContext(rcid: nil)
                    if modeName.contains("kb") {
                        // AI の一覧にも、キーボードと同じ後ろの段 (救いは辞書だけなので当てない)
                        var aikb = ai
                        HaniWordAutoEnglish.ensureLiteralCandidate(&aikb, composingText: composing)
                        english.insertKanaAlternatives(&aikb, composingText: composing)
                        aikb = HaniWordKanaLatin.keepingRewritesOutOfFirst(aikb, composing: composing, fallback: dictList)
                        aikb = HaniWordCandidates.movingHalfwidthKanaToEnd(aikb, reading: composing.convertTarget)
                        write("aikb", line(id, aikb, composing))
                    }
                    write("ai", line(id, ai, composing))
                    if ai.first?.text == gold { counts["\(kind)_ai", default: 0] += 1 }
                }
                converter.stopComposition()
            }
            // 記録には数だけ (種類ごとの行の数と正解の数)
            print("HANIWORD_LEFTPOS_DUMP_SUMMARY mode=\(modeName) \(counts.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))")
        }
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
