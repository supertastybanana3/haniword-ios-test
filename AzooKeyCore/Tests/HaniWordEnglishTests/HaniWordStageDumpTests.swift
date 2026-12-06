//
//  HaniWordStageDumpTests.swift
//  HaniWord: 候補の並びの書き出し (調べ、作業の枝だけ)。正しい文にたどり着くまでの操作の数を数える道具の入力。
//  キーボードと同じ設定 (分野辞書・いつも読む追加辞書・値の上書き・読みの抑え・分野の予測の絞り、絵文字・特別な候補、AI は small で最大 3 回) で、
//  読みをローマ字で 1 字ずつ打ち (英字の打ち分けつき)、キーボードの setResult と同じ順の並べ直しをかけ、文ごとに
//  全文の候補・頭の文節の候補・頭を確定したあとの残りの候補 (左の文脈つき) を JSONL に書く (形は候補の並びの書き出しと同じ。shown の 4 つ目に出どころの印)。
//  入力は HANIWORD_STAGEDUMP_INPUT (JSONL: id・g・text・reading)、書き出す先は HANIWORD_STAGEDUMP_OUTPUT、変換の組は HANIWORD_STAGEDUMP_VARIANT (dict・ai)。
//  記録には数だけを出す (文の中身は出さない)
//

import Foundation
import HaniWordDomains
@testable import HaniWordEnglish
import KanaKanjiConverterModuleWithDefaultDictionary
import XCTest

@MainActor
final class HaniWordStageDumpTests: XCTestCase {
    private struct Input: Decodable {
        let id: String
        let g: String?
        let text: String
        let reading: String
    }

    private struct Item: Encodable {
        let text: String
        let reading: String
        let segs: [[String]]?
        let exact: Bool?
    }

    private struct Level: Encodable {
        var full: [Item] = []
        var head: [Item] = []
        /// 候補欄に並ぶ順の全部: [表記, 読み, 種類 (f・h・o), 出どころの印]
        var shown: [[String]] = []
        var rest: [String: Level] = [:]
    }

    private struct Row: Encodable {
        let id: String
        let g: String
        let text: String
        let reading: String
        let variant: String
        let input: String
        let english: Bool
        let full: [Item]
        let head: [Item]
        let shown: [[String]]
        let rest: [String: Level]
    }

    private static var zenzWeight: URL? {
        ProcessInfo.processInfo.environment["HANIWORD_ZENZ_WEIGHT"].map { URL(fileURLWithPath: $0) }
            .flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
    }

    private var directory = FileManager.default.temporaryDirectory
    private var replacer: TextReplacer = .empty
    private var okuriganaMemo: [String: DicdataElement?] = [:]
    private var collocMemo: [String: DicdataElement?] = [:]
    private var collocTable = HaniWordCollocTable()
    private var conversions = 0
    /// 同音語の全文 (HaniWordHomophoneList) の線。nil なら足さない (今の main と同じ)
    private var homophoneMargin: Float?
    /// 案 Z (替える所を 自立語＋付属語 のまとまりに)。印は hm＋線の頭の字 (hmx・hmz・hmzp)
    private var homophoneSpans = false
    private var homophoneTag = "hmx"
    /// x を先に、何も出なかったときだけ z (線の名前 xz5)
    private var homophoneFallback = false
    /// 同音語の全文を足すのにかかった時間 (ミリ秒、一覧ごと)
    private var homophoneMilliseconds: [Double] = []

    /// キーボードの getConvertRequestOptions と同じ (既定の設定、学習は使わない)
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
            textReplacer: self.replacer,
            specialCandidateProviders: [.calendar, .commaSeparatedNumber, .emailAddress, .timeExpression, .unicode, .version, .typography],
            zenzaiMode: zenz.map { .on(weight: $0, inferenceLimit: 3, personalizationMode: nil, versionDependentMode: .v3(.init(leftSideContext: left, maxLeftSideContextLength: 20))) } ?? .off,
            metadata: .init(versionString: "HaniWord stage dump")
        )
    }

    private static func hiragana(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.map { scalar in
            (0x30A1...0x30F6).contains(scalar.value) ? Unicode.Scalar(scalar.value - 0x60) ?? scalar : scalar
        }))
    }

    /// 変換器の文節の境目の決まり (DicdataStore.isClause と同じ)
    private static func isClause(_ former: Int, _ latter: Int) -> Bool {
        let types = DicdataStore.wordTypes
        guard types.indices.contains(former), types.indices.contains(latter) else {
            return true
        }
        let latterType = types[latter]
        if latterType == 3 {
            return false
        }
        let formerType = types[former]
        if formerType == 3 {
            return false
        }
        if latterType == 0 || latterType == 1 {
            return formerType != 0
        }
        return false
    }

    private static func segs(_ candidate: Candidate) -> [[String]]? {
        guard !candidate.data.isEmpty, candidate.data.map(\.word).joined() == candidate.text else {
            return nil
        }
        var out: [[String]] = []
        var previous: DicdataElement?
        for datum in candidate.data {
            if let previous, !out.isEmpty, !Self.isClause(previous.rcid, datum.lcid) {
                out[out.count - 1][0] += datum.word
                out[out.count - 1][1] += Self.hiragana(datum.ruby)
            } else {
                out.append([datum.word, Self.hiragana(datum.ruby)])
            }
            previous = datum
        }
        return out
    }

    /// 読み (ひらがな) をローマ字の打鍵に (候補の並びの書き出しと同じ。っ は次の字の頭の英字を重ね、ゃゅょ は前の字とまとめる。打てない字があれば nil)
    private static func romaji(_ reading: String) -> String? {
        let base: [Character: String] = [
            "あ": "a", "い": "i", "う": "u", "え": "e", "お": "o",
            "か": "ka", "き": "ki", "く": "ku", "け": "ke", "こ": "ko",
            "さ": "sa", "し": "si", "す": "su", "せ": "se", "そ": "so",
            "た": "ta", "ち": "ti", "つ": "tu", "て": "te", "と": "to",
            "な": "na", "に": "ni", "ぬ": "nu", "ね": "ne", "の": "no",
            "は": "ha", "ひ": "hi", "ふ": "hu", "へ": "he", "ほ": "ho",
            "ま": "ma", "み": "mi", "む": "mu", "め": "me", "も": "mo",
            "や": "ya", "ゆ": "yu", "よ": "yo",
            "ら": "ra", "り": "ri", "る": "ru", "れ": "re", "ろ": "ro",
            "わ": "wa", "を": "wo", "ん": "nn",
            "が": "ga", "ぎ": "gi", "ぐ": "gu", "げ": "ge", "ご": "go",
            "ざ": "za", "じ": "zi", "ず": "zu", "ぜ": "ze", "ぞ": "zo",
            "だ": "da", "ぢ": "di", "づ": "du", "で": "de", "ど": "do",
            "ば": "ba", "び": "bi", "ぶ": "bu", "べ": "be", "ぼ": "bo",
            "ぱ": "pa", "ぴ": "pi", "ぷ": "pu", "ぺ": "pe", "ぽ": "po",
            "ぁ": "xa", "ぃ": "xi", "ぅ": "xu", "ぇ": "xe", "ぉ": "xo",
            "ゃ": "xya", "ゅ": "xyu", "ょ": "xyo", "っ": "xtu", "ゎ": "xwa", "ゔ": "vu", "ー": "ー",
        ]
        let small: [Character: String] = ["ゃ": "ya", "ゅ": "yu", "ょ": "yo"]
        let chars = Array(reading)
        var units: [String] = []
        var index = 0
        while index < chars.count {
            guard var unit = base[chars[index]] else {
                return nil
            }
            if index + 1 < chars.count, let tail = small[chars[index + 1]], unit.count == 2, unit.hasSuffix("i") {
                unit = String(unit.dropLast()) + tail
                index += 1
            }
            units.append(unit)
            index += 1
        }
        var out = ""
        for (i, unit) in units.enumerated() {
            if unit == "xtu", i + 1 < units.count, let first = units[i + 1].first, "kstnhmyrwgzdbpfjcv".contains(first), first != "n" {
                out.append(first)
            } else {
                out += unit
            }
        }
        return out
    }

    /// キーボードの InputManager.input と同じ順に打つ (英字の打ち分けつき)。読みが合わなければ読みをそのまま
    private static func typed(_ reading: String) -> (HaniWordAutoEnglish, ComposingText, String) {
        if let keys = Self.romaji(reading) {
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
            // 打った読みが読みと合わなければ (打てない並び)、読みをそのまま (候補の並びの書き出しと同じ)
            if composing.convertTarget == reading {
                return (english, composing, "roman")
            }
        }
        var composing = ComposingText()
        composing.insertAtCursorPosition(reading, inputStyle: .direct)
        return (HaniWordAutoEnglish(), composing, "direct")
    }

    private func okuriganaLookup(_ converter: KanaKanjiConverter, ruby: String, word: String, lcid: Int, rcid: Int) -> DicdataElement? {
        let key = "\(ruby)\t\(word)\t\(lcid)\t\(rcid)"
        if let hit = self.okuriganaMemo[key] {
            return hit
        }
        var composing = ComposingText()
        composing.insertAtCursorPosition(Self.hiragana(ruby), inputStyle: .direct)
        self.conversions += 1
        let found = converter.requestCandidates(composing, options: self.options(zenz: nil, left: "")).mainResults
            .first { $0.data.count == 1 && $0.data[0].ruby == ruby && $0.data[0].word == word && $0.data[0].lcid == lcid && $0.data[0].rcid == rcid }?.data.first
        if self.okuriganaMemo.count >= 256 {
            self.okuriganaMemo.removeAll()
        }
        self.okuriganaMemo[key] = found
        return found
    }

    /// キーボードの collocChosen と同じ (外の文脈は確定した頭だけ。右の字は無い)。語は今の入力の格子を替えない口 (dictionaryWordCandidates) で N_best 50 で引く
    private func collocChosen(_ converter: KanaKanjiConverter, _ input: ComposingText, results: [Candidate], dictionaryOnly: Bool, left: String) -> Candidate? {
        guard let first = results.first, HaniWordCandidates.reading(of: first) == HaniWordCandidates.katakana(input.convertTarget), !self.collocTable.isEmpty else {
            return nil
        }
        let outer = HaniWordColloc.outerContexts(left: left, right: "", useLeft: true, useRight: true)
        return HaniWordColloc.chosen(first, table: self.collocTable, dictionaryOnly: dictionaryOnly, outer: outer) { ruby, word in
            let key = "\(ruby)\t\(word)"
            if let hit = self.collocMemo[key] {
                return hit
            }
            var composing = ComposingText()
            composing.insertAtCursorPosition(Self.hiragana(ruby), inputStyle: .direct)
            self.conversions += 1
            let found = converter.dictionaryWordCandidates(composing, options: self.options(zenz: nil, left: "", nBest: 50)).first { $0.word == word && $0.ruby == ruby }
            if self.collocMemo.count >= 512 {
                self.collocMemo.removeAll()
            }
            self.collocMemo[key] = found
            return found
        }
    }

    /// キーボードの placingCaseAlternate と同じ (語だけの候補を、同音語の全文 (印 hm の候補) のすぐ後ろに)
    private static func placingCaseAlternate(_ candidates: [Candidate], english: HaniWordAutoEnglish, keepSecond: Bool, tags: [String: String]) -> [Candidate] {
        guard let head = candidates.first, !english.caseAlternates.isEmpty,
              let data = HaniWordCaseAlternate.wordOnly(data: head.data, text: head.text, alternates: english.caseAlternates) else {
            return candidates
        }
        let alternate = Candidate(text: data.map(\.word).joined(), value: head.value, composingCount: .surfaceCount(data.map(\.ruby).joined().count),
                                  lastMid: data.last?.mid ?? head.lastMid, data: data)
        let homophones = Set(tags.filter { $0.value.hasPrefix("hm") }.keys)
        return HaniWordCaseAlternate.placing(candidates, alternate: alternate, homophones: homophones, keepSecond: keepSecond, text: \.text)
    }

    /// キーボードの setResult の並べ直し (16c3076 の順。学習の語の繰り上げ・語の途中の差し込みは、学習なし・差し込みなしなので除く)。
    /// 出どころの印: colloc (組の表で選び直した 1 番)・en (英字の段で足した候補)・mis (もしかして)
    private func arranged(_ raw: [Candidate], converter: KanaKanjiConverter, english: HaniWordAutoEnglish, input: ComposingText, left: String,
                          useAI: Bool, options: ConvertRequestOptions, tags: inout [String: String]) -> [Candidate] {
        let reading = input.convertTarget
        var list = raw
        if LiveConversionManager.prefersExactReading && HaniWordAutoEnglish.pendingRomanTail(of: input).isEmpty {
            HaniWordCandidates.preferExactReading(&list, reading: reading)
        }
        if let fixed = self.collocChosen(converter, input, results: list, dictionaryOnly: !useAI, left: left) {
            list.insert(fixed, at: 0)
            tags[fixed.text] = tags[fixed.text] ?? "colloc"
        }
        let beforeEnglish = Set(list.map(\.text))
        HaniWordAutoEnglish.ensureLiteralCandidate(&list, composingText: input)
        english.insertKanaAlternatives(&list, composingText: input)
        for candidate in list where !beforeEnglish.contains(candidate.text) {
            tags[candidate.text] = tags[candidate.text] ?? "en"
        }
        list = HaniWordCandidates.placingPredictionsAfterHeads(list, reading: reading)
        // 同音語の全文: キーボードは AI ありの一覧だけ (appliesToDictionaryOnly が false)。書き出しでは、辞書だけの組は辞書だけの一覧にかけた形を測る
        if let margin = self.homophoneMargin, useAI || ProcessInfo.processInfo.environment["HANIWORD_STAGEDUMP_VARIANT"] != "ai" {
            let started = Date()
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
            if self.homophoneFallback {
                // 語だけの形 (x) を先に、何も出なかったときだけまとまりの形 (z)。印は x の分が hmx…、z の分が hmz…
                let result = HaniWordHomophoneList.insertingWithFallback(list, reading: reading, margin: margin, alternatives: lookup,
                                                                         pathValue: { converter.pathValue($0) })
                self.homophoneMilliseconds.append(Date().timeIntervalSince(started) * 1000)
                list = result.candidates
                for (text, tag) in result.added {
                    tags[text] = (result.usedSpans ? "hmz" : "hmx") + tag.dropFirst(2)
                }
            } else {
                let spans = self.homophoneSpans
                let result = HaniWordHomophoneList.inserting(list, reading: reading, margin: margin, spans: spans, alternatives: { lookup($0, spans) },
                                                             pathValue: { converter.pathValue($0) })
                self.homophoneMilliseconds.append(Date().timeIntervalSince(started) * 1000)
                list = result.candidates
                // 印: Windows と同じ形にそろえた形 (2 語で覆う・かなだけの元の語は替えない・一覧の後ろから移す) は hmx、2 語は y、移した物は p を足す
                for (text, tag) in result.added {
                    tags[text] = self.homophoneTag + tag.dropFirst(2)
                }
            }
        }
        HaniWordEmojiCandidates.promote(&list, reading: reading)
        list = HaniWordOkurigana.reordering(list, reading: HaniWordCandidates.katakana(reading)) { ruby, word, lcid, rcid in
            self.okuriganaLookup(converter, ruby: ruby, word: word, lcid: lcid, rcid: rcid)
        }
        if HaniWordMisreadings.matches(reading: reading) {
            let ruby = HaniWordCandidates.katakana(reading)
            let count = ComposingCount.inputCount(input.input.count)
            let beforeMisreading = Set(list.map(\.text))
            list = HaniWordMisreadings.inserting(list, reading: reading, text: \.text) { form in
                let data = DicdataElement(word: form, ruby: ruby, cid: CIDData.固有名詞.cid, mid: MIDData.一般.mid, value: -20)
                return Candidate(text: form, value: -20, composingCount: count, lastMid: MIDData.一般.mid, data: [data])
            }
            for candidate in list where !beforeMisreading.contains(candidate.text) {
                tags[candidate.text] = tags[candidate.text] ?? "mis"
            }
        }
        list = Self.placingCaseAlternate(list, english: english, keepSecond: false, tags: tags)
        list = HaniWordKaomoji.movingToEnd(list)
        list = HaniWordCandidates.movingHalfwidthKanaToEnd(list, reading: reading)
        return list
    }

    /// 候補欄の一覧。打つあいだは辞書だけ。ai なら、空白を押したとき (長い入力は AI で作り直した一覧、6 字までは辞書の一覧の 2 番に AI の 1 番)。
    /// 返す options は最後に変換したときのもの
    private func shownList(_ converter: KanaKanjiConverter, _ input: ComposingText, english: HaniWordAutoEnglish, left: String, ai: URL?, tags: inout [String: String]) -> ([Candidate], ConvertRequestOptions) {
        let reading = input.convertTarget
        let plain = self.options(zenz: nil, left: left)
        self.conversions += 1
        let draft = self.arranged(converter.requestCandidates(input, options: plain).mainResults, converter: converter, english: english,
                                  input: input, left: left, useAI: false, options: plain, tags: &tags)
        guard let ai else {
            return (draft, plain)
        }
        let refine = self.options(zenz: ai, left: left)
        self.conversions += 1
        let aiList = converter.requestCandidates(input, options: refine).mainResults
        if !HaniWordLiveStaging.isShort(reading) {
            var aiTags: [String: String] = [:]
            let list = self.arranged(aiList, converter: converter, english: english, input: input, left: left, useAI: true, options: refine, tags: &aiTags)
            tags = aiTags
            return (list, refine)
        }
        let aiBest = HaniWordCandidates.firstExactReading(aiList, reading: reading) ?? aiList.first
        let mixedAI = HaniWordLiveStaging.mixAIBesideDictionary(draft, ai: aiBest)
        let aiSecond = mixedAI.count > 1 && aiBest.map { mixedAI[1].text == $0.text && mixedAI[0].text != $0.text } == true
        if aiSecond, let aiBest {
            tags[aiBest.text] = "ai"
        }
        return (HaniWordKaomoji.movingToEnd(Self.placingCaseAlternate(mixedAI, english: english, keepSecond: aiSecond, tags: tags)), refine)
    }

    /// 出どころの印 (並べ直しの段の印のほか、変換器が足す読み全体のかな: kana (ひらがな・カタカナ)・hwkana (半角))
    private static func tag(_ candidate: Candidate, kind: String, input: ComposingText, tags: [String: String]) -> String {
        if let tag = tags[candidate.text] {
            return tag
        }
        guard kind == "f", candidate.data.count == 1, candidate.data[0].lcid == CIDData.固有名詞.cid else {
            return ""
        }
        if candidate.text.unicodeScalars.contains(where: { (0xFF66...0xFF9F).contains($0.value) }) {
            return "hwkana"
        }
        let target = input.convertTarget
        return candidate.text == HaniWordCandidates.katakana(target) || candidate.text == Self.hiragana(target) ? "kana" : ""
    }

    private func level(_ converter: KanaKanjiConverter, _ input: ComposingText, english: HaniWordAutoEnglish, left: String, gold: String, goldReading: String, ai: URL?, depth: Int) -> Level {
        let reading = input.convertTarget
        let target = HaniWordCandidates.katakana(reading)
        var tags: [String: String] = [:]
        let (list, lastOptions) = self.shownList(converter, input, english: english, left: left, ai: ai, tags: &tags)
        var out = Level()
        var heads: [Candidate] = []
        for candidate in list {
            let ruby = HaniWordCandidates.reading(of: candidate)
            let kind = ruby == target ? "f" : (!ruby.isEmpty && ruby.count < target.count && target.hasPrefix(ruby) ? "h" : "o")
            let item = Item(text: candidate.text, reading: Self.hiragana(ruby), segs: Self.segs(candidate), exact: kind == "h" ? nil : kind == "f")
            out.shown.append([candidate.text, Self.hiragana(ruby), kind, Self.tag(candidate, kind: kind, input: input, tags: tags)])
            if kind == "h" {
                out.head.append(item)
                heads.append(candidate)
            } else {
                out.full.append(item)
            }
        }
        guard depth < 6 else {
            return out
        }
        for head in heads {
            let headReading = Self.hiragana(HaniWordCandidates.reading(of: head))
            guard out.rest[headReading] == nil, out.rest.count < 3, gold.hasPrefix(head.text), head.text.count < gold.count,
                  goldReading.hasPrefix(headReading), headReading.count < goldReading.count else {
                continue
            }
            self.conversions += 1
            _ = converter.requestCandidates(input, options: lastOptions)
            var next = input
            next.prefixComplete(composingCount: head.composingCount)
            guard !next.isEmpty, next.convertTarget == String(goldReading.dropFirst(headReading.count)) else {
                continue
            }
            converter.setCompletedData(head)
            var nextEnglish = english
            nextEnglish.didComplete(text: head.text, remaining: next, byUser: true, selectedCandidate: true)
            out.rest[headReading] = self.level(converter, next, english: nextEnglish, left: left + head.text, gold: String(gold.dropFirst(head.text.count)),
                                               goldReading: String(goldReading.dropFirst(headReading.count)), ai: ai, depth: depth + 1)
        }
        return out
    }

    func testDumpStageLists() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let inputPath = environment["HANIWORD_STAGEDUMP_INPUT"], FileManager.default.fileExists(atPath: inputPath),
              let outputPath = environment["HANIWORD_STAGEDUMP_OUTPUT"] else {
            throw XCTSkip("no input")
        }
        let variant = environment["HANIWORD_STAGEDUMP_VARIANT"] ?? "dict"
        // 線: x2・x3・x5 (Windows と同じ形にそろえた形)、z2・z3・z5 (案 Z)、zp3 (案 Z に品詞の大きな分けをそろえる決まりを足した形。この版からは x・z も品詞をそろえる)。
        // 字を除いた数が線、字は印に
        let label = environment["HANIWORD_STAGEDUMP_HM"] ?? ""
        let letters = String(label.prefix { $0.isLetter })
        self.homophoneMargin = Float(label.dropFirst(letters.count))
        self.homophoneSpans = letters.hasPrefix("z")
        self.homophoneFallback = letters.hasPrefix("xz")
        self.homophoneTag = "hm" + (letters.isEmpty ? "x" : letters)
        let zenz: URL? = variant == "ai" ? Self.zenzWeight : nil
        if variant == "ai" && zenz == nil {
            XCTFail("no zenz weight")
            return
        }
        HaniWordAutoEnglish.prepare()
        let deadline = Date().addingTimeInterval(20)
        while !HaniWordAutoEnglish.isReady && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        if let url = HaniWordColloc.tableURL, let data = try? Data(contentsOf: url, options: [.alwaysMapped]) {
            self.collocTable = HaniWordCollocTable(data: data)
        }
        let outputDirectory = URL(fileURLWithPath: outputPath, isDirectory: true)
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        self.directory = FileManager.default.temporaryDirectory.appendingPathComponent("haniword_stagedump_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: self.directory) }
        self.replacer = .withDefaultEmojiDictionary()

        let decoder = JSONDecoder()
        let inputs = try String(contentsOfFile: inputPath, encoding: .utf8).split(whereSeparator: \.isNewline)
            .compactMap { try? decoder.decode(Input.self, from: Data($0.utf8)) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        print("HANIWORD_STAGEDUMP_START inputs=\(inputs.count) variant=\(variant) hm=\(self.homophoneMargin.map { String($0) } ?? "off") spans=\(self.homophoneSpans) fallback=\(self.homophoneFallback) colloc=\(!self.collocTable.isEmpty) english_ready=\(HaniWordAutoEnglish.isReady)")
        let started = Date()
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
        // 1 文ごとに書き足す (途中で落ちても続きから流せるように)。流している文の番号を印に書き、印が残っていたら (前の流しがその文で落ちた) 落ちた印の行を書いて飛ばす
        let file = outputDirectory.appendingPathComponent("dump_\(variant).jsonl", isDirectory: false)
        let mark = outputDirectory.appendingPathComponent("running_\(variant).txt", isDirectory: false)
        let timesFile = outputDirectory.appendingPathComponent("hm_ms_\(variant).txt", isDirectory: false)
        if !FileManager.default.fileExists(atPath: file.path) {
            FileManager.default.createFile(atPath: file.path, contents: nil)
        }
        if !FileManager.default.fileExists(atPath: timesFile.path) {
            FileManager.default.createFile(atPath: timesFile.path, contents: nil)
        }
        var done = Set((try? String(contentsOf: file, encoding: .utf8))?.split(whereSeparator: \.isNewline).compactMap { line -> String? in
            (try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])?["id"] as? String
        } ?? [])
        let output = try FileHandle(forWritingTo: file)
        defer { try? output.close() }
        try output.seekToEnd()
        let timesOutput = try FileHandle(forWritingTo: timesFile)
        defer { try? timesOutput.close() }
        try timesOutput.seekToEnd()
        if let crashed = try? String(contentsOf: mark, encoding: .utf8), !crashed.isEmpty, !done.contains(crashed) {
            let index = inputs.firstIndex { $0.id == crashed } ?? -1
            print("HANIWORD_STAGEDUMP_CRASHED row=\(index)")
            try output.write(contentsOf: Data((String(decoding: try JSONSerialization.data(withJSONObject: ["id": crashed, "variant": variant, "crashed": true], options: [.sortedKeys]), as: UTF8.self) + "\n").utf8))
            done.insert(crashed)
        }
        var rows = 0
        var romanCount = 0
        var englishCount = 0
        var restTotal = 0
        for (index, input) in inputs.enumerated() where !done.contains(input.id) {
            try input.id.write(to: mark, atomically: true, encoding: .utf8)
            if index % 25 == 0 {
                print("HANIWORD_STAGEDUMP_ROW row=\(index)")
            }
            self.homophoneMilliseconds = []
            HaniWordAutoEnglish.forgetContext()
            converter.stopComposition()
            let (english, composing, style) = Self.typed(input.reading)
            romanCount += style == "roman" ? 1 : 0
            englishCount += english.englishActive ? 1 : 0
            let top = self.level(converter, composing, english: english, left: "", gold: input.text, goldReading: input.reading, ai: zenz, depth: 0)
            restTotal += top.rest.count
            let row = Row(id: input.id, g: input.g ?? "", text: input.text, reading: input.reading, variant: variant, input: style,
                          english: english.englishActive, full: top.full, head: top.head, shown: top.shown, rest: top.rest)
            try output.write(contentsOf: Data((String(decoding: try encoder.encode(row), as: UTF8.self) + "\n").utf8))
            if !self.homophoneMilliseconds.isEmpty {
                try timesOutput.write(contentsOf: Data((self.homophoneMilliseconds.map { String(format: "%.3f", $0) }.joined(separator: "\n") + "\n").utf8))
            }
            rows += 1
        }
        try "".write(to: mark, atomically: true, encoding: .utf8)
        converter.stopComposition()
        let times = ((try? String(contentsOf: timesFile, encoding: .utf8)) ?? "").split(whereSeparator: \.isNewline).compactMap { Double($0) }.sorted()
        if !times.isEmpty {
            let at = { (q: Double) in times[min(times.count - 1, Int(Double(times.count - 1) * q))] }
            print(String(format: "HANIWORD_STAGEDUMP_TIME hm_lists=%d median_ms=%.2f p90_ms=%.2f p99_ms=%.2f max_ms=%.2f", times.count, at(0.5), at(0.9), at(0.99), times.last ?? 0))
        }
        try "done".write(to: outputDirectory.appendingPathComponent("done_\(variant).txt"), atomically: true, encoding: .utf8)
        print("HANIWORD_STAGEDUMP_SUMMARY variant=\(variant) rows=\(rows) roman=\(romanCount) english=\(englishCount) top_rest=\(restTotal) conversions=\(self.conversions) seconds=\(Int(Date().timeIntervalSince(started)))")
    }
}
