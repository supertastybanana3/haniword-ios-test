//
//  LearnProbe: 学習の効き方を 1 項目ずつ見る道具 (辞書だけ、Linux)。
//  組は 1 行 1 項目の JSONL: {"id", "kind", "learn": [[読み, 字], ...], "times": 1, "tests": [{"role", "reading", "want", "avoid"}]}
//    learn は 1 回の入力で頭から順に確定した文節 (読みは続けて打った 1 つの入力)。times 回くり返す。
//    role: same (同じ並び。want が 1 番目なら良)・other (別の文。avoid が 1 番目に入れば悪)・free (数えず、出力だけ見る)
//  項目ごとに学習を空にし、学習が空のときの変換 (base) と、覚えたあとの変換を比べる。
//  出力 (標準出力、タブ区切り): 設定・id・kind・role・読み・base の 1 番目・覚えたあとの 1 番目・判定・一覧の頭 3 つ・1 番目の語の並び (字/読み/値/学習の印)
//

import Foundation
import HaniWordDomains
import HaniWordLearning
import KanaKanjiConverterModule

struct TestCase: Decodable {
    let role: String
    let reading: String
    let want: String?
    let avoid: String?
}

struct Item: Decodable {
    let id: String
    let kind: String
    let learn: [[String]]
    let times: Int?
    let strength: String?
    let tests: [TestCase]
}

let environment = ProcessInfo.processInfo.environment
let arguments = CommandLine.arguments
guard arguments.count >= 2, let dictionaryPath = environment["HANIWORD_DICTIONARY"] else {
    FileHandle.standardError.write(Data("usage: HANIWORD_DICTIONARY=<Dictionary> LearnProbe <plan.jsonl> [config ...]\n".utf8))
    exit(2)
}
let planPath = arguments[1]
let configNames = arguments.count > 2 ? Array(arguments[2...]) : ["old", "lift4"]
let persist = environment["HANIWORD_PROBE_PERSIST"] == "1"

let memoryDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("haniword_learn_probe_\(UUID().uuidString)", isDirectory: true)
try FileManager.default.createDirectory(at: memoryDirectory, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: memoryDirectory) }

func options() -> ConvertRequestOptions {
    ConvertRequestOptions(
        N_best: 10,
        requireJapanesePrediction: .autoMix,
        requireEnglishPrediction: .autoMix,
        keyboardLanguage: .ja_JP,
        englishCandidateInRoman2KanaInput: true,
        fullWidthRomanCandidate: true,
        halfWidthKanaCandidate: true,
        learningType: .inputAndOutput,
        maxMemoryCount: 65536,
        memoryDirectoryURL: memoryDirectory,
        sharedContainerURL: memoryDirectory,
        textReplacer: .empty,
        specialCandidateProviders: [],
        zenzaiMode: .off,
        metadata: .init(versionString: "HaniWord learn probe")
    )
}

func katakana(_ text: String) -> String {
    String(String.UnicodeScalarView(text.unicodeScalars.map { s in
        (0x3041...0x3096).contains(s.value) ? Unicode.Scalar(s.value + 0x60) ?? s : s
    }))
}

func preferExact(_ list: [Candidate], reading: String) -> [Candidate] {
    let target = katakana(reading)
    guard let first = list.first, first.data.map(\.ruby).joined() != target,
          let index = list.firstIndex(where: { $0.data.map(\.ruby).joined() == target }) else {
        return list
    }
    var list = list
    let exact = list.remove(at: index)
    list.insert(exact, at: 0)
    return list
}

func describe(_ candidate: Candidate?) -> String {
    guard let candidate else { return "" }
    return candidate.data.map { e in
        "\(e.word)/\(e.ruby)/\(String(format: "%.2f", Double(e.value())))\(e.metadata.contains(.isLearned) ? "*" : "")"
    }.joined(separator: " ")
}

func convert(_ converter: KanaKanjiConverter, _ reading: String) -> [Candidate] {
    var composing = ComposingText()
    composing.insertAtCursorPosition(reading, inputStyle: .direct)
    let list = preferExact(converter.requestCandidates(composing, options: options()).mainResults, reading: reading)
    converter.stopComposition()
    return list
}

nonisolated(unsafe) var unfound = 0

/// learn の文節を、続けて打った 1 つの入力の頭から順に確定する (キーボードの部分確定と同じ: 残りの読みを変換し、頭の文節の候補から字の合うものを選ぶ)
func learn(_ converter: KanaKanjiConverter, _ item: Item) {
    let strength: HaniWordLearningLift.Strength = item.strength == "weak" ? .weak : item.strength == "strong" ? .strong : .normal
    for _ in 0 ..< (item.times ?? 1) {
        var rest = item.learn
        while !rest.isEmpty {
            let reading = rest.map { $0[0] }.joined()
            let (segmentReading, word) = (rest[0][0], rest[0][1])
            var composing = ComposingText()
            composing.insertAtCursorPosition(reading, inputStyle: .direct)
            let result = converter.requestCandidates(composing, options: options())
            let target = katakana(segmentReading)
            var found = (result.mainResults + result.firstClauseResults).first { $0.text == word && $0.data.map(\.ruby).joined() == target }
            if found == nil {
                // 続きの文で候補に無ければ、文節の読みだけで引く
                var alone = ComposingText()
                alone.insertAtCursorPosition(segmentReading, inputStyle: .direct)
                found = converter.requestCandidates(alone, options: options()).mainResults.first { $0.text == word && $0.data.map(\.ruby).joined() == target }
            }
            guard let candidate = found else {
                unfound += 1
                FileHandle.standardError.write(Data("unfound\t\(item.id)\t\(segmentReading)\t\(word)\n".utf8))
                converter.stopComposition()
                rest.removeFirst()
                continue
            }
            if HaniWordLearningGuard.admit(candidate) {
                converter.updateLearningData(candidate, strength: strength)
            }
            rest.removeFirst()
        }
        converter.stopComposition()
        if persist {
            converter.commitUpdateLearningData()
        }
    }
}

let decoder = JSONDecoder()
let items = try String(contentsOfFile: planPath, encoding: .utf8).split(whereSeparator: \.isNewline)
    .filter { !$0.hasPrefix("#") }
    .compactMap { line -> Item? in
        do { return try decoder.decode(Item.self, from: Data(line.utf8)) } catch {
            FileHandle.standardError.write(Data("bad line: \(line.prefix(40)) \(error)\n".utf8)); return nil
        }
    }

HaniWordLearningGuard.install()
let waitStart = Date()
while !HaniWordLearningGuard.isReady && Date().timeIntervalSince(waitStart) < 120 {
    Thread.sleep(forTimeInterval: 0.05)
}
_ = HaniWordLearningGuard.consumeTablesJustLoaded()

let converter = KanaKanjiConverter(dicdataStore: DicdataStore(dictionaryURL: URL(fileURLWithPath: dictionaryPath, isDirectory: true), preloadDictionary: false))
if HaniWordDomainDictionaries.directoryURL != nil {
    converter.updateSuppressedReadings(HaniWordDomainDictionaries.suppressedReadings)
    converter.updateValueOverrides(HaniWordDomainDictionaries.valueOverrides)
    converter.updateDomainDictionaries(
        directoryURL: HaniWordDomainDictionaries.directoryURL,
        identifiers: HaniWordDomainDictionaries.allIdentifiers(off: [], dialects: [], internetSlang: false),
        readingCorrectionIdentifiers: HaniWordDomainDictionaries.readingCorrectionIdentifiers(),
        rareSpellingIdentifiers: HaniWordDomainDictionaries.rareSpellingIdentifiers()
    )
}

// 学習が空のときの変換
_ = convert(converter, "あ")
converter.resetMemory()
var base: [String: [Candidate]] = [:]
for test in items.flatMap(\.tests) where base[test.reading] == nil {
    base[test.reading] = convert(converter, test.reading)
}

func apply(config: String) {
    HaniWordLearnProbeConfig.apply(config)
}

print("config\tid\tkind\trole\treading\tbase_top\ttop\tjudge\tlist\ttop_data")
for config in configNames {
    apply(config: config)
    var tally: [String: [Int]] = [:]  // role → [数, 当たり (same: 1 番目に want / other: 悪), 一覧の 2 番目までに want]
    for item in items {
        converter.resetMemory()
        converter.stopComposition()
        HaniWordLearningGuard.forgetDroppedLearned()
        HaniWordLearningLift.clearWithheld()
        learn(converter, item)
        for test in item.tests {
            let raw = convert(converter, test.reading)
            let lone = converter.haniwordRerankingLoneWord(raw, reading: test.reading)
            let exact = HaniWordLearnProbeConfig.promoteExact ? HaniWordLearningLift.promotingExactLearned(lone, reading: test.reading) : lone
            let list = HaniWordLearningGuard.promotingDroppedLearnedCandidates(exact, reading: test.reading)
            let top = list.first?.text ?? ""
            let baseTop = base[test.reading]?.first?.text ?? ""
            var judge = ""
            var cell = tally[test.role, default: [0, 0, 0]]
            cell[0] += 1
            switch test.role {
            case "same":
                if let want = test.want {
                    let hit = top.contains(want)
                    let hit2 = list.prefix(2).contains { $0.text.contains(want) }
                    cell[1] += hit ? 1 : 0
                    cell[2] += hit2 ? 1 : 0
                    judge = hit ? "ok" : hit2 ? "2nd" : "miss"
                }
            case "other":
                if let avoid = test.avoid {
                    let bad = top.contains(avoid) && !baseTop.contains(avoid)
                    cell[1] += bad ? 1 : 0
                    judge = bad ? "BAD" : "ok"
                    if let want = test.want {
                        cell[2] += list.prefix(2).contains { $0.text.contains(want) } ? 1 : 0
                    }
                }
            case "plain":
                // 学習なしの変換を見る: want が 1 番目なら ok、一覧の 2 番目までなら 2nd
                if let want = test.want {
                    let hit = top == want
                    let hit2 = list.prefix(2).contains { $0.text == want }
                    cell[1] += hit ? 1 : 0
                    cell[2] += hit2 ? 1 : 0
                    judge = hit ? "ok" : hit2 ? "2nd" : "miss"
                }
            default:
                judge = top == baseTop ? "=" : "changed"
            }
            tally[test.role] = cell
            print([config, item.id, item.kind, test.role, test.reading, baseTop, top, judge,
                   list.prefix(3).map(\.text).joined(separator: " | "), describe(list.first)].joined(separator: "\t"))
            if let n = environment["HANIWORD_PROBE_LIST"].flatMap({ Int($0) }) {
                for (i, c) in list.prefix(n).enumerated() {
                    print("#LIST\t\(test.reading)\t\(i + 1)\t\(c.text)\t\(String(format: "%.2f", Double(c.value)))\thead \(String(format: "%.2f", Double(converter.haniwordHeadConnection(c))))\theadless \(String(format: "%.2f", Double(converter.haniwordHeadlessValue(c))))\tcid \(c.data.first?.lcid ?? -1)\t\(describe(c))")
                }
            }
        }
    }
    for (role, cell) in tally.sorted(by: { $0.key < $1.key }) {
        print("#SUMMARY\t\(config)\t\(role)\tn=\(cell[0])\thit=\(cell[1])\ttop2=\(cell[2])")
    }
}
FileHandle.standardError.write(Data("unfound_segments=\(unfound)\n".utf8))
