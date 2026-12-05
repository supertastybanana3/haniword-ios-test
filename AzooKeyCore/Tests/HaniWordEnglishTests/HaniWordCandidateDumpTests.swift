//
//  HaniWordCandidateDumpTests.swift
//  HaniWord: 候補の並びの書き出し (正しい文にたどり着くまでの操作の数を数える道具の入力)。
//  キーボードと同じ設定 (分野辞書・いつも読む追加辞書・値の上書き・読みの抑え、絵文字・特別な候補、AI は small で最大 3 回) と、
//  キーボードの setResult と同じ並べ直し (打った読みの候補を 1 番目・絵文字・送り仮名の本則) で、文ごとに
//  全文の候補・頭の文節の候補・頭を確定したあとの残りの候補 (左の文脈つき) を JSONL に書く。
//  入力の文の組は環境変数 HANIWORD_DUMP_INPUT (JSONL: id・g・text・reading) で渡し、無ければ飛ばす。書き出す先は HANIWORD_DUMP_OUTPUT (置き場)。
//  記録には数だけを出す (文の中身は出さない)
//

import Foundation
import HaniWordDomains
import HaniWordEnglish
import KanaKanjiConverterModuleWithDefaultDictionary
import XCTest

@MainActor
final class HaniWordCandidateDumpTests: XCTestCase {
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
        /// 候補欄に並ぶ順の全部: [表記, 読み, 種類 (f 読み全体・h 読みの頭・o 読みが違う (予測・誤りの直し))]
        var shown: [[String]] = []
        /// 確定した頭の読み → 残りの読みの候補 (正しい文の頭に合う候補だけ)
        var rest: [String: Level] = [:]
    }

    private struct Row: Encodable {
        let id: String
        let g: String
        let text: String
        let reading: String
        let variant: String
        let input: String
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
    private var conversions = 0

    /// キーボードの getConvertRequestOptions と同じ (学習は使わない)
    private func options(zenz: URL?, left: String) -> ConvertRequestOptions {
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
            textReplacer: self.replacer,
            specialCandidateProviders: [.calendar, .commaSeparatedNumber, .emailAddress, .timeExpression, .unicode, .version, .typography],
            zenzaiMode: zenz.map { .on(weight: $0, inferenceLimit: 3, personalizationMode: nil, versionDependentMode: .v3(.init(leftSideContext: left, maxLeftSideContextLength: 20))) } ?? .off,
            metadata: .init(versionString: "HaniWord candidate dump")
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

    /// 文節ごとの [表記, 読み]。語の並びが表記にならない候補 (特別な候補など) は nil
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

    /// 読み (ひらがな) をローマ字の打鍵に (iPad で打つ形。っ は次の子音を重ね、ゃゅょ は前の字とまとめる。打てない字があれば nil)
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
            "ゃ": "xya", "ゅ": "xyu", "ょ": "xyo", "っ": "xtu", "ゎ": "xwa", "ゔ": "vu", "ー": "-",
        ]
        let small: [Character: String] = ["ゃ": "ya", "ゅ": "yu", "ょ": "yo"]
        let chars = Array(reading)
        var units: [String] = []
        var index = 0
        while index < chars.count {
            guard var unit = base[chars[index]] else {
                return nil
            }
            // き + ゃ → kya (i で終わる 2 字の音だけ)
            if index + 1 < chars.count, let tail = small[chars[index + 1]], unit.count == 2, unit.hasSuffix("i") {
                unit = String(unit.dropLast()) + tail
                index += 1
            }
            units.append(unit)
            index += 1
        }
        var out = ""
        for (i, unit) in units.enumerated() {
            // っ の次が子音なら重ねる
            if unit == "xtu", i + 1 < units.count, let first = units[i + 1].first, "kstnhmyrwgzdbpfjcv".contains(first), first != "n" {
                out.append(first)
            } else {
                out += unit
            }
        }
        return out
    }

    /// 打った形の入力 (ローマ字で 1 字ずつ。読みが合わなければ読みをそのまま)
    private static func composing(_ reading: String) -> (ComposingText, String) {
        if let keys = Self.romaji(reading) {
            var composing = ComposingText()
            for key in keys {
                composing.insertAtCursorPosition(String(key), inputStyle: .roman2kana)
            }
            if composing.convertTarget == reading {
                return (composing, "roman")
            }
        }
        var composing = ComposingText()
        composing.insertAtCursorPosition(reading, inputStyle: .direct)
        return (composing, "direct")
    }

    /// キーボードの okuriganaLookup と同じ (辞書だけで読みを引き直す。覚えを使う)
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

    /// キーボードの setResult の並べ直し (英字の打ち分けと学習の語の繰り上げは、かなの文・学習なしでは何もしないので除く)
    private func arranged(_ list: [Candidate], converter: KanaKanjiConverter, reading: String) -> [Candidate] {
        var list = list
        HaniWordCandidates.preferExactReading(&list, reading: reading)
        HaniWordEmojiCandidates.promote(&list, reading: reading)
        return HaniWordOkurigana.reordering(list, reading: HaniWordCandidates.katakana(reading)) { ruby, word, lcid, rcid in
            self.okuriganaLookup(converter, ruby: ruby, word: word, lcid: lcid, rcid: rcid)
        }
    }

    /// 候補欄に並ぶ一覧。打つあいだは辞書だけ (draft)。ai なら、手が止まったあと (長い入力は AI で変換し直した一覧、6 字までは辞書のまま)。
    /// 返す options は最後に変換したときのもの (頭を確定する前に変換器の状態を戻すのに使う)
    private func shownList(_ converter: KanaKanjiConverter, _ input: ComposingText, left: String, ai: URL?) -> ([Candidate], ConvertRequestOptions) {
        let reading = input.convertTarget
        let plain = self.options(zenz: nil, left: left)
        self.conversions += 1
        let draft = self.arranged(converter.requestCandidates(input, options: plain).mainResults, converter: converter, reading: reading)
        guard let ai, !HaniWordLiveStaging.isShort(reading) else {
            return (draft, plain)
        }
        let refine = self.options(zenz: ai, left: left)
        self.conversions += 1
        return (self.arranged(converter.requestCandidates(input, options: refine).mainResults, converter: converter, reading: reading), refine)
    }

    private func level(_ converter: KanaKanjiConverter, _ input: ComposingText, left: String, gold: String, goldReading: String, ai: URL?, depth: Int) -> Level {
        let reading = input.convertTarget
        let target = HaniWordCandidates.katakana(reading)
        let (list, lastOptions) = self.shownList(converter, input, left: left, ai: ai)
        var out = Level()
        var heads: [Candidate] = []
        for candidate in list {
            let ruby = HaniWordCandidates.reading(of: candidate)
            let kind = ruby == target ? "f" : (!ruby.isEmpty && ruby.count < target.count && target.hasPrefix(ruby) ? "h" : "o")
            let item = Item(text: candidate.text, reading: Self.hiragana(ruby), segs: Self.segs(candidate), exact: kind == "h" ? nil : kind == "f")
            out.shown.append([candidate.text, Self.hiragana(ruby), kind])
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
        // 正しい文の頭に合う頭の候補だけ、確定して残りを変換する (読みごとに 1 つ、3 つまで)
        for head in heads {
            let headReading = Self.hiragana(HaniWordCandidates.reading(of: head))
            guard out.rest[headReading] == nil, out.rest.count < 3, gold.hasPrefix(head.text), head.text.count < gold.count,
                  goldReading.hasPrefix(headReading), headReading.count < goldReading.count else {
                continue
            }
            // キーボードと同じく、確定の直前の変換のあとで頭を確定する (変換器は前の入力の格子から残りを作る)
            self.conversions += 1
            _ = converter.requestCandidates(input, options: lastOptions)
            var next = input
            next.prefixComplete(composingCount: head.composingCount)
            guard !next.isEmpty, next.convertTarget == String(goldReading.dropFirst(headReading.count)) else {
                continue
            }
            converter.setCompletedData(head)
            out.rest[headReading] = self.level(converter, next, left: left + head.text, gold: String(gold.dropFirst(head.text.count)),
                                               goldReading: String(goldReading.dropFirst(headReading.count)), ai: ai, depth: depth + 1)
        }
        return out
    }

    func testDumpCandidateLists() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let inputPath = environment["HANIWORD_DUMP_INPUT"], FileManager.default.fileExists(atPath: inputPath),
              let outputPath = environment["HANIWORD_DUMP_OUTPUT"] else {
            throw XCTSkip("HANIWORD_DUMP_INPUT が無いので書き出さない")
        }
        let outputDirectory = URL(fileURLWithPath: outputPath, isDirectory: true)
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        self.directory = FileManager.default.temporaryDirectory.appendingPathComponent("haniword_dump_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: self.directory) }
        // キーボードと同じく絵文字の表を引く (絵文字の候補を一覧の 3 番目に上げる並べ直しの元)
        self.replacer = .withDefaultEmojiDictionary()

        let decoder = JSONDecoder()
        let inputs = try String(contentsOfFile: inputPath, encoding: .utf8).split(whereSeparator: \.isNewline)
            .compactMap { try? decoder.decode(Input.self, from: Data($0.utf8)) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        var variants: [(String, URL?)] = [("dict", nil)]
        if let zenz = Self.zenzWeight {
            variants.append(("ai", zenz))
        }
        print("HANIWORD_DUMP_START inputs=\(inputs.count) ai=\(Self.zenzWeight != nil) domains=\(HaniWordDomainDictionaries.allIdentifiers(off: [], dialects: [], internetSlang: false).count)")
        for (variant, zenz) in variants {
            let started = Date()
            self.conversions = 0
            self.okuriganaMemo = [:]
            let converter = KanaKanjiConverter.withDefaultDictionary()
            converter.updateSuppressedReadings(HaniWordDomainDictionaries.suppressedReadings)
            converter.updateValueOverrides(HaniWordDomainDictionaries.valueOverrides)
            converter.updateDomainDictionaries(
                directoryURL: HaniWordDomainDictionaries.directoryURL,
                identifiers: HaniWordDomainDictionaries.allIdentifiers(off: [], dialects: [], internetSlang: false),
                readingCorrectionIdentifiers: HaniWordDomainDictionaries.readingCorrectionIdentifiers(),
                rareSpellingIdentifiers: HaniWordDomainDictionaries.rareSpellingIdentifiers()
            )
            var lines: [String] = []
            var shownTotal = 0
            var restTotal = 0
            var romanCount = 0
            for input in inputs {
                converter.stopComposition()
                let (composing, style) = Self.composing(input.reading)
                romanCount += style == "roman" ? 1 : 0
                let top = self.level(converter, composing, left: "", gold: input.text, goldReading: input.reading, ai: zenz, depth: 0)
                shownTotal += top.shown.count
                restTotal += top.rest.count
                let row = Row(id: input.id, g: input.g ?? "", text: input.text, reading: input.reading, variant: variant, input: style,
                              full: top.full, head: top.head, shown: top.shown, rest: top.rest)
                lines.append(String(decoding: try encoder.encode(row), as: UTF8.self))
            }
            converter.stopComposition()
            let file = outputDirectory.appendingPathComponent("dump_\(variant).jsonl", isDirectory: false)
            try (lines.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
            let seconds = Int(Date().timeIntervalSince(started))
            print("HANIWORD_DUMP_SUMMARY variant=\(variant) rows=\(lines.count) roman=\(romanCount) shown_avg=\(inputs.isEmpty ? 0 : shownTotal / inputs.count) top_rest=\(restTotal) conversions=\(self.conversions) seconds=\(seconds)")
        }
    }
}
