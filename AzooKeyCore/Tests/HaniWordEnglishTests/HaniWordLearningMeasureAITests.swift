//
//  HaniWordLearningMeasureAITests.swift
//  HaniWord: 学習の効きすぎの根の直し (HaniWordLearningLift) の前後を、比べの組で数える (AI あり。iPad のシミュレーターで、
//  キーボードと同じく長い入力は手が止まったあとの AI の変換、6 字までは辞書の変換の 1 番目を見る)。
//  LocalPackages/HaniWordLearningMeasureLinux の辞書だけの試験と同じ数え方。組は HANIWORD_LEARN_PLAN、AI の重みは HANIWORD_ZENZ_WEIGHT
//  組は 1 行 1 項目の JSONL (Windows 版の t69 の plan と同じ形: id・kind・learn [[読み, 字], ...]・tests [{role, reading, keep, avoid, want}]。
//  strength (weak・normal・strong) と times は書かなくてもよい)。HANIWORD_LEARN_PLAN で渡し、無ければ飛ばす。
//  項目ごとに学習を空にし、learn の並びを 1 つの候補として覚えさせ (キーボードと同じく学習の守りを通す)、tests の文を変換する。
//  数え方は Windows 版の score69.py と同じ: 悪 (bad) = 学習が空のときより keep が減って avoid が増えた文、良 = 覚えたあとの 1 番目に want がある文、
//  一覧の 2 番目まで = 一覧の頭 2 つのどれかに want がある文。
//  前 (今の点) と、持ち上げの上限 Lmax × 1 回目の持ち上げ L1 の格子 (18 組) を、1 回覚えた・3 回覚えた・弱め (ライブ変換の自動の確定) 1 回で数える。
//  記録には数だけを出し、文ごとの変換は HANIWORD_LEARN_OUT の置き場に書く
//

import Foundation
import HaniWordDomains
import HaniWordEnglish
import HaniWordLearning
import KanaKanjiConverterModuleWithDefaultDictionary
import XCTest

@MainActor
final class HaniWordLearningMeasureAITests: XCTestCase {
    private struct Test: Decodable {
        let role: String
        let reading: String
        let keep: String?
        let avoid: String?
        let want: String?
    }

    private struct Item: Decodable {
        let id: String
        let kind: String
        let learn: [[String]]
        let tests: [Test]
    }

    private struct Config {
        let name: String
        let enabled: Bool
        let maxLift: Float
        let firstLift: Float
    }

    /// 1 つの数え (kind・role ごとに [数, 1 番目で当たり (悪は悪くした数), 一覧の 2 番目まで])
    private typealias Tally = [String: [String: [Int]]]

    private var directory = FileManager.default.temporaryDirectory
    private var segmentCache: [String: [DicdataElement]] = [:]
    private var unfoundSegments = 0

    private static var zenzWeight: URL? {
        ProcessInfo.processInfo.environment["HANIWORD_ZENZ_WEIGHT"].map { URL(fileURLWithPath: $0) }
            .flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
    }

    private func options(learning: Bool, zenz: URL? = nil) -> ConvertRequestOptions {
        ConvertRequestOptions(
            N_best: 10,
            requireJapanesePrediction: .autoMix,
            requireEnglishPrediction: .autoMix,
            keyboardLanguage: .ja_JP,
            englishCandidateInRoman2KanaInput: true,
            fullWidthRomanCandidate: true,
            halfWidthKanaCandidate: true,
            learningType: learning ? .inputAndOutput : .nothing,
            maxMemoryCount: 65536,
            memoryDirectoryURL: self.directory,
            sharedContainerURL: self.directory,
            textReplacer: .empty,
            specialCandidateProviders: [],
            zenzaiMode: zenz.map { .on(weight: $0, inferenceLimit: 3, personalizationMode: nil, versionDependentMode: .v3(.init(leftSideContext: "", maxLeftSideContextLength: 20))) } ?? .off,
            metadata: .init(versionString: "HaniWord learning measure")
        )
    }

    private static func katakana(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.map { s in
            (0x3041...0x3096).contains(s.value) ? Unicode.Scalar(s.value + 0x60) ?? s : s
        }))
    }

    /// キーボードと同じく、打った読みとちょうど同じ読みの候補を 1 番目に
    private static func preferExact(_ list: [Candidate], reading: String) -> [Candidate] {
        let target = Self.katakana(reading)
        guard let first = list.first, first.data.map(\.ruby).joined() != target,
              let index = list.firstIndex(where: { $0.data.map(\.ruby).joined() == target }) else {
            return list
        }
        var list = list
        let exact = list.remove(at: index)
        list.insert(exact, at: 0)
        return list
    }

    private func convert(_ converter: KanaKanjiConverter, _ reading: String) -> (top: String, list: [String]) {
        var composing = ComposingText()
        composing.insertAtCursorPosition(reading, inputStyle: .direct)
        // キーボードと同じく、打つあいだは辞書だけ、手が止まったら長い入力は AI で変換し直す (6 字までは辞書のまま)
        var list = converter.requestCandidates(composing, options: self.options(learning: true)).mainResults
        if let zenz = Self.zenzWeight, !HaniWordLiveStaging.isShort(reading) {
            list = converter.requestCandidates(composing, options: self.options(learning: true, zenz: zenz)).mainResults
        }
        list = Self.preferExact(list, reading: reading)
        converter.stopComposition()
        return (list.first?.text ?? "", list.prefix(2).map(\.text))
    }

    /// 覚えさせる 1 つの区切り (読み・字) の要素。辞書だけで読みを変換し、字がちょうど合う 1 語の候補、無ければ字が合う候補の語の並び
    private func segment(_ converter: KanaKanjiConverter, reading: String, word: String) -> [DicdataElement] {
        let key = reading + "\t" + word
        if let hit = self.segmentCache[key] {
            return hit
        }
        var composing = ComposingText()
        composing.insertAtCursorPosition(reading, inputStyle: .direct)
        // 学習の設定は変換の options から変換器に渡るので、覚えさせる前の変換も学習ありの options で
        let list = converter.requestCandidates(composing, options: self.options(learning: true)).mainResults
        converter.stopComposition()
        let found = list.first { $0.text == word && $0.data.count == 1 }?.data
            ?? list.first { $0.text == word && $0.data.map(\.ruby).joined() == Self.katakana(reading) }?.data
        let result: [DicdataElement]
        if let found {
            result = found
        } else {
            self.unfoundSegments += 1
            result = [DicdataElement(word: word, ruby: Self.katakana(reading), cid: CIDData.固有名詞.cid, mid: MIDData.一般.mid, value: -20)]
        }
        self.segmentCache[key] = result
        return result
    }

    /// learn の並びを 1 つの候補にして覚えさせる (キーボードの確定と同じく学習の守りを通す)
    private func learn(_ converter: KanaKanjiConverter, _ item: Item, strength: HaniWordLearningLift.Strength, times: Int) {
        let data = item.learn.flatMap { self.segment(converter, reading: $0[0], word: $0[1]) }
        let text = data.map(\.word).joined()
        let candidate = Candidate(text: text, value: data.map { $0.value() }.reduce(0, +), composingCount: .inputCount(data.map(\.ruby).joined().count),
                                  lastMid: data.last?.mid ?? MIDData.一般.mid, data: data)
        guard HaniWordLearningGuard.admit(candidate) else {
            return
        }
        for _ in 0 ..< times {
            converter.updateLearningData(candidate, strength: strength)
            converter.stopComposition()
        }
    }

    private static func count(_ text: String, _ part: String) -> Int {
        guard !part.isEmpty else {
            return 0
        }
        return text.components(separatedBy: part).count - 1
    }

    private func run(_ converter: KanaKanjiConverter, items: [Item], base: [String: (top: String, list: [String])],
                     strength: HaniWordLearningLift.Strength, times: Int, out: inout [String]) -> Tally {
        var tally: Tally = [:]
        for item in items {
            converter.resetMemory()
            converter.stopComposition()
            self.learn(converter, item, strength: strength, times: times)
            var outputs: [[String]] = []
            for test in item.tests {
                let after = self.convert(converter, test.reading)
                let before = base[test.reading] ?? ("", [])
                var cell = tally[item.kind, default: [:]][test.role, default: [0, 0, 0]]
                cell[0] += 1
                if test.role == "bad" {
                    let keep = test.keep ?? "", avoid = test.avoid ?? ""
                    if Self.count(after.top, keep) < Self.count(before.top, keep) && Self.count(after.top, avoid) > Self.count(before.top, avoid) {
                        cell[1] += 1
                    }
                } else if let want = test.want {
                    cell[1] += after.top.contains(want) ? 1 : 0
                    cell[2] += after.list.contains { $0.contains(want) } ? 1 : 0
                }
                tally[item.kind, default: [:]][test.role] = cell
                outputs.append([test.reading, after.top] + after.list)
            }
            if let line = try? JSONSerialization.data(withJSONObject: ["id": item.id, "outputs": outputs]) {
                out.append(String(decoding: line, as: UTF8.self))
            }
        }
        return tally
    }

    private static func summary(_ tally: Tally) -> (bad: Int, badTotal: Int, goodSame: Int, goodSameTotal: Int, top2: Int, top2Total: Int) {
        var r = (bad: 0, badTotal: 0, goodSame: 0, goodSameTotal: 0, top2: 0, top2Total: 0)
        for (_, roles) in tally {
            for (role, cell) in roles {
                if role == "bad" {
                    r.bad += cell[1]
                    r.badTotal += cell[0]
                } else {
                    if role == "good_same" {
                        r.goodSame += cell[1]
                        r.goodSameTotal += cell[0]
                    }
                    r.top2 += cell[2]
                    r.top2Total += cell[0]
                }
            }
        }
        return r
    }

    func testMeasureLearningLiftWithAI() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let planPath = environment["HANIWORD_LEARN_PLAN"], FileManager.default.fileExists(atPath: planPath),
              let outPath = environment["HANIWORD_LEARN_OUT"] else {
            throw XCTSkip("HANIWORD_LEARN_PLAN が無いので数えない")
        }
        let outDirectory = URL(fileURLWithPath: outPath, isDirectory: true)
        try FileManager.default.createDirectory(at: outDirectory, withIntermediateDirectories: true)
        self.directory = FileManager.default.temporaryDirectory.appendingPathComponent("haniword_learn_measure_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: self.directory) }

        let decoder = JSONDecoder()
        let items = try String(contentsOfFile: planPath, encoding: .utf8).split(whereSeparator: \.isNewline)
            .compactMap { try? decoder.decode(Item.self, from: Data($0.utf8)) }
        let only = environment["HANIWORD_LEARN_ONLY"].map { Set($0.split(separator: ",").map(String.init)) }

        // 学習の守り (L2) の表を読み終えるまで待つ
        HaniWordLearningGuard.install()
        let waitStart = Date()
        while !HaniWordLearningGuard.isReady && Date().timeIntervalSince(waitStart) < 120 {
            Thread.sleep(forTimeInterval: 0.05)
        }
        _ = HaniWordLearningGuard.consumeTablesJustLoaded()

        let converter = KanaKanjiConverter.withDefaultDictionary()
        converter.updateSuppressedReadings(HaniWordDomainDictionaries.suppressedReadings)
        converter.updateValueOverrides(HaniWordDomainDictionaries.valueOverrides)
        converter.updateDomainDictionaries(
            directoryURL: HaniWordDomainDictionaries.directoryURL,
            identifiers: HaniWordDomainDictionaries.allIdentifiers(off: [], dialects: [], internetSlang: false),
            readingCorrectionIdentifiers: HaniWordDomainDictionaries.readingCorrectionIdentifiers(),
            rareSpellingIdentifiers: HaniWordDomainDictionaries.rareSpellingIdentifiers()
        )
        print("HANIWORD_LEARN_MEASURE_START items=\(items.count) tests=\(items.map(\.tests.count).reduce(0, +)) guard_ready=\(HaniWordLearningGuard.isReady) ai=\(Self.zenzWeight != nil)")

        // 学習が空のときの変換
        converter.resetMemory()
        var base: [String: (top: String, list: [String])] = [:]
        for test in items.flatMap(\.tests) where base[test.reading] == nil {
            base[test.reading] = self.convert(converter, test.reading)
        }
        var baseLines: [String] = []
        for (reading, value) in base.sorted(by: { $0.key < $1.key }) {
            if let line = try? JSONSerialization.data(withJSONObject: ["reading": reading, "top": value.top, "list": value.list]) {
                baseLines.append(String(decoding: line, as: UTF8.self))
            }
        }
        try (baseLines.joined(separator: "\n") + "\n").write(to: outDirectory.appendingPathComponent("base.jsonl"), atomically: true, encoding: .utf8)

        // 辞書だけの数えで先に決めた決まりで選んだ組 (Lmax4・L1 4) と、作者の型 (あい → AI) が辞書だけで直った小さい持ち上げ (L1 0.25) と、今の式
        var configs = [Config(name: "old", enabled: false, maxLift: 0, firstLift: 0),
                       Config(name: "Lmax4.0_L1full", enabled: true, maxLift: 4, firstLift: 4),
                       Config(name: "Lmax0.5_L1half", enabled: true, maxLift: 0.5, firstLift: 0.25)]
        if let only {
            configs = configs.filter { only.contains($0.name) }
        }
        // 1 回覚えた数は L1 だけで決まるので、同じ L1 の組は 1 回だけ数える
        var onceByFirstLift: [String: Tally] = [:]
        var table: [String] = ["組\t回\t悪\t悪の文\t同じ並びで1番目\t同じ並び\t一覧の2番目まで\t良の文\t秒"]
        let weakItems = items.filter { ["selfloop", "short", "self_particle", "self_ai", "self_kanji"].contains($0.kind) }
        for config in configs {
            HaniWordLearningLift.enabled = config.enabled
            HaniWordLearningLift.maxLift = config.maxLift
            HaniWordLearningLift.firstLift = config.firstLift
            HaniWordLearningLift.selectionsToMax = 4
            let passes: [(String, HaniWordLearningLift.Strength, Int, [Item])] = [
                ("n1", HaniWordLearningLift.Strength.normal, 1, items),
            ]
            _ = weakItems
            for (pass, strength, times, passItems) in passes {
                let started = Date()
                let onceKey = config.enabled ? String(format: "%.4f", Double(config.firstLift)) : "old"
                var out: [String] = []
                let tally: Tally
                if pass == "n1", let cached = onceByFirstLift[onceKey] {
                    tally = cached
                } else {
                    tally = self.run(converter, items: passItems, base: base, strength: strength, times: times, out: &out)
                    if pass == "n1" {
                        onceByFirstLift[onceKey] = tally
                    }
                    try (out.joined(separator: "\n") + "\n").write(to: outDirectory.appendingPathComponent("\(config.name)_\(pass).jsonl"), atomically: true, encoding: .utf8)
                }
                let s = Self.summary(tally)
                let seconds = Int(Date().timeIntervalSince(started))
                table.append("\(config.name)\t\(pass)\t\(s.bad)\t\(s.badTotal)\t\(s.goodSame)\t\(s.goodSameTotal)\t\(s.top2)\t\(s.top2Total)\t\(seconds)")
                print("HANIWORD_LEARN_MEASURE config=\(config.name) pass=\(pass) bad=\(s.bad)/\(s.badTotal) good_same=\(s.goodSame)/\(s.goodSameTotal) top2=\(s.top2)/\(s.top2Total) seconds=\(seconds)")
                // 種類ごとの数 (種類・役・数・当たり・一覧の 2 番目まで)
                for (kind, roles) in tally.sorted(by: { $0.key < $1.key }) {
                    for (role, cell) in roles.sorted(by: { $0.key < $1.key }) {
                        table.append("\(config.name)\t\(pass)\t#\(kind)\t\(role)\t\(cell[0])\t\(cell[1])\t\(cell[2])\t\t")
                    }
                }
            }
        }
        HaniWordLearningLift.enabled = true
        try (table.joined(separator: "\n") + "\n").write(to: outDirectory.appendingPathComponent("table.tsv"), atomically: true, encoding: .utf8)
        print("HANIWORD_LEARN_MEASURE_DONE configs=\(configs.count) unfound_segments=\(self.unfoundSegments)")
    }
}
