//
//  HaniWordAITypeEvalTests.swift
//  HaniWord: 本体の辞書の「英字の語に、字の読みでも英語の発音でもないかなの読み」(AI/アイ の型) の値を下げたときに、
//  直る文・悪くなる文の数を数える (辞書だけ。値を下げる表は HANIWORD_AITYPE_OVERRIDES、文の組は HANIWORD_AITYPE_SET)。
//  作らずに数えるだけ (キーボードには入れない)。記録には数だけを出し、文ごとの変換は HANIWORD_AITYPE_OUT に書く
//

import Foundation
import HaniWordDomains
import KanaKanjiConverterModuleWithDefaultDictionary
import XCTest

final class HaniWordAITypeEvalTests: XCTestCase {
    struct Sentence: Decodable {
        let id: String
        let set: String
        let reading: String
        let answer: String
        let context: String?
    }

    static func katakana(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.map { s in
            (0x3041...0x3096).contains(s.value) ? Unicode.Scalar(s.value + 0x60) ?? s : s
        }))
    }

    /// 値を下げる表 (読み〈カタカナ〉<TAB>表記<TAB>今の値<TAB>下げた値) を、変換器の値の上書きの形 (読み\t表記 → 値) に
    static func overrides(_ path: String) throws -> [String: Double] {
        var table: [String: Double] = [:]
        for line in try String(contentsOfFile: path, encoding: .utf8).split(whereSeparator: \.isNewline) where !line.hasPrefix("#") {
            let p = line.split(separator: "\t").map(String.init)
            if p.count >= 4, let value = Double(p[3]) {
                table[p[0] + "\t" + p[1]] = value
            }
        }
        return table
    }

    private func options(directory: URL) -> ConvertRequestOptions {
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
            memoryDirectoryURL: directory,
            sharedContainerURL: directory,
            textReplacer: .empty,
            specialCandidateProviders: [],
            zenzaiMode: .off,
            metadata: .init(versionString: "HaniWord AI-type eval")
        )
    }

    private static func top(_ list: [Candidate], reading: String) -> String {
        let target = Self.katakana(reading)
        if let first = list.first, first.data.map(\.ruby).joined() != target,
           let exact = list.first(where: { $0.data.map(\.ruby).joined() == target }) {
            return exact.text
        }
        return list.first?.text ?? ""
    }

    func testAITypeLowering() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let setPath = environment["HANIWORD_AITYPE_SET"], let overridePath = environment["HANIWORD_AITYPE_OVERRIDES"],
              let outPath = environment["HANIWORD_AITYPE_OUT"], FileManager.default.fileExists(atPath: setPath) else {
            throw XCTSkip("HANIWORD_AITYPE_SET が無いので数えない")
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("haniword_aitype_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let outDirectory = URL(fileURLWithPath: outPath, isDirectory: true)
        try FileManager.default.createDirectory(at: outDirectory, withIntermediateDirectories: true)
        let decoder = JSONDecoder()
        let sentences = try String(contentsOfFile: setPath, encoding: .utf8).split(whereSeparator: \.isNewline)
            .compactMap { try? decoder.decode(Sentence.self, from: Data($0.utf8)) }
        let lowered = try Self.overrides(overridePath)
        let converter = KanaKanjiConverter.withDefaultDictionary()
        converter.updateSuppressedReadings(HaniWordDomainDictionaries.suppressedReadings)
        converter.updateDomainDictionaries(
            directoryURL: HaniWordDomainDictionaries.directoryURL,
            identifiers: HaniWordDomainDictionaries.allIdentifiers(off: [], dialects: [], internetSlang: false),
            readingCorrectionIdentifiers: HaniWordDomainDictionaries.readingCorrectionIdentifiers(),
            rareSpellingIdentifiers: HaniWordDomainDictionaries.rareSpellingIdentifiers()
        )
        let options = self.options(directory: directory)
        func run(_ overrides: [String: Double]) -> [String] {
            converter.updateValueOverrides(overrides)
            return sentences.map { sentence in
                var composing = ComposingText()
                composing.insertAtCursorPosition(sentence.reading, inputStyle: .direct)
                let result = converter.requestCandidates(composing, options: options).mainResults
                converter.stopComposition()
                return Self.top(result, reading: sentence.reading)
            }
        }
        let base = run(HaniWordDomainDictionaries.valueOverrides)
        let new = run(HaniWordDomainDictionaries.valueOverrides.merging(lowered) { _, b in b })
        // 揺れの大きさ: 下げずにもう 1 回流して、1 回目と替わった文の数 (前の問い合わせで辞書だけの変換が揺れることがある)
        let again = run(HaniWordDomainDictionaries.valueOverrides)
        for set in Array(Set(sentences.map(\.set))).sorted() {
            let n = sentences.indices.filter { sentences[$0].set == set && base[$0] != again[$0] }.count
            print("HANIWORD_AITYPE_NOISE variant=dict set=\(set) changed_without_lowering=\(n)")
        }
        print("HANIWORD_AITYPE_START variant=dict sentences=\(sentences.count) lowered=\(lowered.count)")
        var lines: [String] = []
        for set in Array(Set(sentences.map(\.set))).sorted() {
            var b = 0, n = 0, fixed = 0, broken = 0, changed = 0
            for (i, sentence) in sentences.enumerated() where sentence.set == set {
                let okBase = base[i] == sentence.answer, okNew = new[i] == sentence.answer
                b += okBase ? 1 : 0
                n += okNew ? 1 : 0
                fixed += !okBase && okNew ? 1 : 0
                broken += okBase && !okNew ? 1 : 0
                changed += base[i] != new[i] ? 1 : 0
            }
            print("HANIWORD_AITYPE variant=dict set=\(set) total=\(sentences.filter { $0.set == set }.count) base=\(b) new=\(n) fixed=\(fixed) broken=\(broken) changed=\(changed)")
        }
        // 替わった文ごとに、読みが文の読みの中にある下げた行を 1 つずつだけ下げて、同じ替わり方になる行を探す (どの行の下げで替わったか)
        let rows = lowered.keys.sorted()
        for (i, sentence) in sentences.enumerated() where base[i] != new[i] {
            let reading = Self.katakana(sentence.reading)
            var causes: [String] = []
            for key in rows {
                let ruby = String(key.split(separator: "\t").first ?? "")
                guard !ruby.isEmpty, reading.contains(ruby), let value = lowered[key] else {
                    continue
                }
                converter.updateValueOverrides(HaniWordDomainDictionaries.valueOverrides.merging([key: value]) { _, b in b })
                var composing = ComposingText()
                composing.insertAtCursorPosition(sentence.reading, inputStyle: .direct)
                let one = Self.top(converter.requestCandidates(composing, options: options).mainResults, reading: sentence.reading)
                converter.stopComposition()
                if one == new[i] {
                    causes.append(key.replacingOccurrences(of: "\t", with: "/"))
                }
            }
            // 記録に出すのは文の番号と辞書の行 (読み/表記) だけ
            print("HANIWORD_AITYPE_CAUSE id=\(sentence.id) ok_before=\(base[i] == sentence.answer) ok_after=\(new[i] == sentence.answer) rows=\(causes.joined(separator: ","))")
        }
        for (i, sentence) in sentences.enumerated() {
            if let data = try? JSONSerialization.data(withJSONObject: ["id": sentence.id, "set": sentence.set, "base": base[i], "new": new[i], "answer": sentence.answer]) {
                lines.append(String(decoding: data, as: UTF8.self))
            }
        }
        try (lines.joined(separator: "\n") + "\n").write(to: outDirectory.appendingPathComponent("aitype_dict.jsonl"), atomically: true, encoding: .utf8)
    }
}
