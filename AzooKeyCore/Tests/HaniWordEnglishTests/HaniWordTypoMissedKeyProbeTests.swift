//
//  HaniWordTypoMissedKeyProbeTests.swift
//  HaniWord (作業の枝だけ): 1 打抜けの直の調べ。決まりは probe_data/typo_missed_key_rule.txt (数える前に置いた物)。
//  形 now・1・1b・2a・2b・3 ごとに、A (1 打抜け、end・mid)・B (置き換え・入れ替え)・C (打っている途中の直・打ち終えた正しい列への直) を数える
//

import Foundation
@testable import HaniWordEnglish
import KanaKanjiConverterModuleWithDefaultDictionary
import XCTest

final class HaniWordTypoMissedKeyProbeTests: XCTestCase {
    private enum Mode: String, CaseIterable {
        case now, spaceOnly = "1", trailing = "1b", margin12 = "2a", margin18 = "2b", stop = "3", pauseTail = "P", pauseTailNoInsert = "Q"
    }

    override func setUp() async throws {
        HaniWordAutoEnglish.prepare()
        let deadline = Date().addingTimeInterval(20)
        while !HaniWordAutoEnglish.isReady && Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        HaniWordAutoEnglish.forgetContext()
    }

    private func typed(_ keys: String) -> (HaniWordAutoEnglish, ComposingText) {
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

    private static let options: ConvertRequestOptions = {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("haniword_typo_missed_probe", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var options = ConvertRequestOptions(
            N_best: 10, requireJapanesePrediction: .autoMix, requireEnglishPrediction: .autoMix, keyboardLanguage: .ja_JP,
            englishCandidateInRoman2KanaInput: true, fullWidthRomanCandidate: true, halfWidthKanaCandidate: true,
            learningType: .nothing, maxMemoryCount: 0, memoryDirectoryURL: directory, sharedContainerURL: directory,
            textReplacer: .empty, specialCandidateProviders: [], zenzaiMode: .off, metadata: .init(versionString: "HaniWord probe")
        )
        options.typoCorrectionMode = .disabled
        return options
    }()

    /// キーボードと同じ手順の「直」(形 mode、空白で打ち終えたときか手が止まったときか)
    private func choice(_ keys: String, mode: Mode, atSpace: Bool, converter: KanaKanjiConverter) -> String? {
        let (english, composing) = self.typed(keys)
        let typed = english.typed
        guard typed.count >= 2, typed.count <= 32 else {
            return nil
        }
        let input = composing.input
        let insertable: [Bool]? = input.count == typed.count ? input.map { element in
            guard case let .character(c) = element.piece else {
                return false
            }
            return !(element.inputStyle == .direct && c.isASCII && c.isLetter)
        } : nil
        var insertion = insertable != nil || !english.englishActive
        if mode == .stop || ((mode == .spaceOnly || mode == .pauseTailNoInsert) && !atSpace) {
            insertion = false
        }
        var alternatives = HaniWordTypo.alternatives(typed: typed, touches: [], model: .standard(landscape: false), insertion: insertion,
                                                     insertable: insertable, punctuation: true)
        if input.count == typed.count {
            let elements: [(character: Character?, directLatin: Bool)] = input.map { element in
                guard case let .character(c) = element.piece else {
                    return (nil, false)
                }
                return (c, element.inputStyle == .direct && c.isASCII && c.isLetter)
            }
            alternatives = HaniWordTypo.excludingProtected(alternatives, original: typed,
                                                           protected: HaniWordTypo.knownLatinMask(elements, known: HaniWordAutoEnglish.isKnownLatinWord))
        }
        // 1b: 最後の読めない子音 (打ちかけ) の所を替える・そこに足す替え方を作らない
        let tail = HaniWordAutoEnglish.pendingRomanTail(of: composing)
        let tailStart = typed.count - tail.count
        let skipTail = mode == .trailing || ((mode == .pauseTail || mode == .pauseTailNoInsert) && !atSpace)
        if skipTail, !tail.isEmpty {
            alternatives = alternatives.filter { $0.index < tailStart }
        }
        HaniWordTypo.probeInsertionMargin = mode == .margin12 ? 12 : (mode == .margin18 ? 18 : nil)
        defer { HaniWordTypo.probeInsertionMargin = nil }
        let composer: ((String) -> ComposingText)? = english.englishActive ? { keys in
            HaniWordAutoEnglish.composingThroughPlan(keys, englishActive: true) ?? HaniWordTypo.composing(keys)
        } : nil
        let convert: (String) -> Candidate? = { keys in
            let composing = composer?(keys) ?? HaniWordTypo.composing(keys)
            let results = converter.requestCandidates(composing, options: Self.options).mainResults
            converter.stopComposition()
            return HaniWordCandidates.firstExactReading(results, reading: composing.convertTarget) ?? results.first
        }
        var chosen = alternatives.isEmpty && !insertion ? nil
            : HaniWordTypo.choose(original: typed, alternatives: alternatives, readableMargin: HaniWordTypo.insertionMargin, composer: composer, convert: convert)
        if chosen == nil, insertion {
            chosen = HaniWordTypo.choosePair(original: typed, insertable: insertable, composer: composer, convert: convert)
            if skipTail, let pair = chosen, !tail.isEmpty, pair.alternative.index >= tailStart {
                chosen = nil
            }
        }
        return chosen?.candidate.text
    }

    private func intendedText(_ keys: String, converter: KanaKanjiConverter) -> String {
        let (_, composing) = self.typed(keys)
        let results = converter.requestCandidates(composing, options: Self.options).mainResults
        converter.stopComposition()
        return HaniWordCandidates.firstExactReading(results, reading: composing.convertTarget)?.text ?? composing.convertTarget
    }

    func testMissedKeyModes() {
        let converter = KanaKanjiConverter.withDefaultDictionary()
        let englishIntended = ["slackdeyomitai", "notionnikakitai", "zoomdehanasitai", "figmawotukaitai", "excelwosiraberu", "githubnikousinsuru",
                               "teamsnisasou", "kindledeyomukoto", "chromedehirakitai", "outlookdeokurimasu", "trevlinnikakitai", "plumbodetukuru"]
        let kanaIntended = ["hondeyomitai", "notonikakitai", "denwadehanasitai", "douguwotukaitai", "jisyowosiraberu", "kaisyanikousinsuru",
                            "tomodatinisasou", "zassidesirukoto", "madowohirakitai", "tegamideokurimasu", "nikkinikakitai", "nendodetukuru"]
        let names = ["zentrixwomiru", "velbrikdetukuru", "quarnelnikaku", "trevlinnikaku", "plumbodeyomu", "notionnikaku"]
        let vowels: Set<Character> = ["a", "i", "u", "e", "o"]
        // A: 母音を 1 つ抜いて読めなくした列 (end: 最後の母音を抜いた・mid: 途中)
        var missed: [(keys: String, goal: String, end: Bool)] = []
        for intended in englishIntended + kanaIntended {
            let goal = self.intendedText(intended, converter: converter)
            let characters = Array(intended)
            let lastVowel = characters.lastIndex(where: { vowels.contains($0) }) ?? -1
            for index in characters.indices where vowels.contains(characters[index]) && index > 0 && !vowels.contains(characters[index - 1]) {
                var typo = characters
                typo.remove(at: index)
                let keys = String(typo)
                guard HaniWordTypo.leftoverLatinCount(keys) > HaniWordTypo.leftoverLatinCount(intended) else {
                    continue
                }
                missed.append((keys, goal, index == lastVowel))
            }
        }
        // B: 置き換え (隣のキー)・入れ替え
        let rows = ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
        var neighbors: [Character: [Character]] = [:]
        for (r, row) in rows.enumerated() {
            let chars = Array(row)
            for (i, c) in chars.enumerated() {
                var list: [Character] = []
                if i > 0 { list.append(chars[i - 1]) }
                if i + 1 < chars.count { list.append(chars[i + 1]) }
                for other in [r - 1, r + 1] where other >= 0 && other < rows.count {
                    let o = Array(rows[other])
                    for j in [i - 1, i, i + 1] where j >= 0 && j < o.count { list.append(o[j]) }
                }
                neighbors[c] = list
            }
        }
        var subswap: [(keys: String, goal: String)] = []
        for intended in englishIntended.prefix(10) + kanaIntended.prefix(10) {
            let goal = self.intendedText(intended, converter: converter)
            let characters = Array(intended)
            var typos: [String] = []
            for index in characters.indices where vowels.contains(characters[index]) && index % 2 == 1 {
                for n in (neighbors[characters[index]] ?? []).prefix(2) where !vowels.contains(n) {
                    var t = characters
                    t[index] = n
                    typos.append(String(t))
                }
            }
            for index in 0 ..< characters.count - 1 where !vowels.contains(characters[index]) && vowels.contains(characters[index + 1]) && index % 3 == 0 {
                var t = characters
                t.swapAt(index, index + 1)
                typos.append(String(t))
            }
            for keys in typos where HaniWordTypo.leftoverLatinCount(keys) > HaniWordTypo.leftoverLatinCount(intended) {
                subswap.append((keys, goal))
            }
        }
        print("HANIWORD_TYPO_MISSED sets A=\(missed.count) (end=\(missed.filter(\.end).count)) B=\(subswap.count) C_inputs=\(englishIntended.count + kanaIntended.count + names.count)")
        for mode in [Mode.now, .pauseTail, .pauseTailNoInsert] {
            var a: [String: Int] = [:]
            var aPause: [String: Int] = [:]
            for item in missed {
                let chosen = self.choice(item.keys, mode: mode, atSpace: true, converter: converter)
                let key = (item.end ? "end_" : "mid_") + (chosen == item.goal ? "fixed" : (chosen == nil ? "none" : "wrong"))
                a[key, default: 0] += 1
                // 参考: 手が止まったとき
                let paused = self.choice(item.keys, mode: mode, atSpace: false, converter: converter)
                aPause[paused == item.goal ? "fixed" : (paused == nil ? "none" : "wrong"), default: 0] += 1
            }
            var b: [String: Int] = [:]
            for item in subswap {
                let chosen = self.choice(item.keys, mode: mode, atSpace: true, converter: converter)
                b[chosen == item.goal ? "fixed" : (chosen == nil ? "none" : "wrong"), default: 0] += 1
            }
            var cPause = 0, cPauseTail = 0, cFinal = 0
            var cExamples: [String] = []
            for clean in englishIntended + kanaIntended + names {
                let characters = Array(clean)
                for length in 2 ..< characters.count {
                    let prefix = String(characters.prefix(length))
                    if let chosen = self.choice(prefix, mode: mode, atSpace: false, converter: converter) {
                        cPause += 1
                        let (_, composing) = self.typed(prefix)
                        if !HaniWordAutoEnglish.pendingRomanTail(of: composing).isEmpty {
                            cPauseTail += 1
                        }
                        if cExamples.count < 8 {
                            cExamples.append("\(prefix)->\(chosen)")
                        }
                    }
                }
                if let chosen = self.choice(clean, mode: mode, atSpace: true, converter: converter) {
                    cFinal += 1
                    cExamples.append("FINAL \(clean)->\(chosen)")
                }
            }
            let aFixed = (a["end_fixed"] ?? 0) + (a["mid_fixed"] ?? 0)
            let aWrong = (a["end_wrong"] ?? 0) + (a["mid_wrong"] ?? 0)
            print("HANIWORD_TYPO_MISSED mode=\(mode.rawValue) A_fixed=\(aFixed) A_wrong=\(aWrong) A=\(a.sorted { $0.key < $1.key }) A_pause=\(aPause.sorted { $0.key < $1.key }) B=\(b.sorted { $0.key < $1.key }) C_pause=\(cPause) C_pause_tail=\(cPauseTail) C_final=\(cFinal)")
            print("HANIWORD_TYPO_MISSED mode=\(mode.rawValue) C_examples=\(cExamples)")
        }
    }
}
