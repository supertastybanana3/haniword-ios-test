//
//  HaniWordTypoInsertProbeTests.swift
//  HaniWord (作業の枝だけ): 1 打抜けの直しで「1 字足さない所」を、英字に決まった字 (今) から表の英単語に決まった字 (案) に狭めたときの、
//  直した数と悪くした数を分けて数える。自作の組: 英字の語＋かな・かなだけの正しい列から母音を 1 つ抜いて読めなくした列 (直るべき) と、
//  英字の名前＋かなの正しい列 (直を出してはいけない)
//

import Foundation
@testable import HaniWordEnglish
import KanaKanjiConverterModuleWithDefaultDictionary
import XCTest

final class HaniWordTypoInsertProbeTests: XCTestCase {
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
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("haniword_typo_insert_probe", isDirectory: true)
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

    /// キーボードと同じ手順の「直」。narrow なら、1 字足さない所を表の英単語に決まった字だけに狭める (案)
    private func choice(_ keys: String, narrow: Bool, old: Bool = false, converter: KanaKanjiConverter) -> String? {
        let (english, composing) = self.typed(keys)
        let typed = english.typed
        let input = composing.input
        let elements: [(character: Character?, directLatin: Bool)] = input.map { element in
            guard case let .character(c) = element.piece else {
                return (nil, false)
            }
            return (c, element.inputStyle == .direct && c.isASCII && c.isLetter)
        }
        let protected = input.count == typed.count ? HaniWordTypo.knownLatinMask(elements, known: HaniWordAutoEnglish.isKnownLatinWord) : []
        let insertable: [Bool]? = input.count == typed.count
            ? (narrow ? protected.map { !$0 } : elements.map { !$0.directLatin })
            : nil
        let insertion = insertable != nil || !english.englishActive
        var alternatives = HaniWordTypo.alternatives(typed: typed, touches: [], model: .standard(landscape: false), insertion: insertion,
                                                     insertable: insertable, punctuation: true)
        if input.count == typed.count {
            alternatives = HaniWordTypo.excludingProtected(alternatives, original: typed, protected: protected)
        }
        let composer: ((String) -> ComposingText)? = english.englishActive && !old ? { keys in
            HaniWordAutoEnglish.composingThroughPlan(keys, englishActive: true) ?? HaniWordTypo.composing(keys)
        } : nil
        let convert: (String) -> Candidate? = { keys in
            let composing = composer?(keys) ?? HaniWordTypo.composing(keys)
            let results = converter.requestCandidates(composing, options: Self.options).mainResults
            converter.stopComposition()
            return HaniWordCandidates.firstExactReading(results, reading: composing.convertTarget) ?? results.first
        }
        var chosen = HaniWordTypo.choose(original: typed, alternatives: alternatives, readableMargin: HaniWordTypo.insertionMargin, composer: composer, convert: convert)
        if chosen == nil, insertion {
            chosen = HaniWordTypo.choosePair(original: typed, insertable: insertable, composer: composer, convert: convert)
        }
        return chosen?.candidate.text
    }

    /// 正しい列の変換の 1 番目 (読みがちょうど同じ)
    private func intendedText(_ keys: String, converter: KanaKanjiConverter) -> String {
        let (_, composing) = self.typed(keys)
        let results = converter.requestCandidates(composing, options: Self.options).mainResults
        converter.stopComposition()
        return HaniWordCandidates.firstExactReading(results, reading: composing.convertTarget)?.text ?? composing.convertTarget
    }

    func testNarrowInsertionMask() {
        let converter = KanaKanjiConverter.withDefaultDictionary()
        // 直るべき元の正しい列 (自作): 英字の語＋かな と、かなだけ
        let englishIntended = ["slackdeyomitai", "notionnikakitai", "zoomdehanasitai", "figmawotukaitai", "excelwosiraberu", "githubnikousinsuru",
                               "teamsnisasou", "kindledeyomukoto", "chromedehirakitai", "outlookdeokurimasu", "trevlinnikakitai", "plumbodetukuru"]
        let kanaIntended = ["hondeyomitai", "notonikakitai", "denwadehanasitai", "douguwotukaitai", "jisyowosiraberu", "kaisyanikousinsuru",
                            "tomodatinisasou", "zassidesirukoto", "madowohirakitai", "tegamideokurimasu", "nikkinikakitai", "nendodetukuru"]
        // 直を出してはいけない、英字の名前＋かな の正しい列 (表の語と表に無い自作の語)
        let cleanEnglish = ["notionnikaku", "slackdeyomu", "zoomdehanasu", "figmawotukau", "teamsniireru", "excelwokesu", "githubwomiru",
                            "pythondekaku", "kindledeyomu", "spotifydekiku", "youtubedemiru", "chromedehiraku", "outlookdeokuru", "trevlinnikaku",
                            "plumbodeyomu", "zentrixwomiru", "quarnelnikaku", "velbrikdetukuru"]
        for (label, narrow, old) in [("old", false, true), ("fix", false, false), ("narrow", true, false)] {
            var fixed = 0, wrong = 0, none = 0, total = 0
            var details: [String] = []
            for intended in englishIntended + kanaIntended {
                let goal = self.intendedText(intended, converter: converter)
                let characters = Array(intended)
                // かなの所の母音を 1 つ抜いて、読めない並びが残る列
                for index in characters.indices where "aiueo".contains(characters[index]) && index > 0 && !"aiueo".contains(characters[index - 1]) {
                    var typo = characters
                    typo.remove(at: index)
                    let typoKeys = String(typo)
                    guard HaniWordTypo.leftoverLatinCount(typoKeys) > HaniWordTypo.leftoverLatinCount(intended) else {
                        continue
                    }
                    total += 1
                    let chosen = self.choice(typoKeys, narrow: narrow, old: old, converter: converter)
                    if chosen == goal {
                        fixed += 1
                    } else if let chosen {
                        wrong += 1
                        details.append("\(typoKeys)->\(chosen)")
                    } else {
                        none += 1
                    }
                }
            }
            var harm = 0
            var harmDetails: [String] = []
            for clean in cleanEnglish {
                if let chosen = self.choice(clean, narrow: narrow, old: old, converter: converter) {
                    harm += 1
                    harmDetails.append("\(clean)->\(chosen)")
                }
            }
            print("HANIWORD_TYPO_NARROW mode=\(label) typos=\(total) fixed=\(fixed) wrong=\(wrong) none=\(none) clean=\(cleanEnglish.count) harm=\(harm)")
            print("HANIWORD_TYPO_NARROW mode=\(label) wrong_list=\(details.prefix(30))")
            print("HANIWORD_TYPO_NARROW mode=\(label) harm_list=\(harmDetails)")
        }
    }

    /// 置き換え (隣のキー) と入れ替えで読めなくした列で、前の形 (old) と英字の打ち分けに通す形 (fix) の直した数・誤った直・直なしを数える
    func testSubstitutionAndSwap() {
        let converter = KanaKanjiConverter.withDefaultDictionary()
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
        let englishIntended = ["slackdeyomitai", "notionnikakitai", "zoomdehanasitai", "figmawotukaitai", "excelwosiraberu", "githubnikousinsuru",
                               "teamsnisasou", "kindledeyomukoto", "chromedehirakitai", "outlookdeokurimasu"]
        let kanaIntended = ["hondeyomitai", "notonikakitai", "denwadehanasitai", "douguwotukaitai", "jisyowosiraberu", "kaisyanikousinsuru",
                            "tomodatinisasou", "zassidesirukoto", "madowohirakitai", "tegamideokurimasu"]
        for (label, old) in [("old", true), ("fix", false)] {
            for (group, intendedList) in [("english", englishIntended), ("kana", kanaIntended)] {
                var fixed = 0, wrong = 0, none = 0, total = 0
                var wrongList: [String] = []
                for intended in intendedList {
                    let goal = self.intendedText(intended, converter: converter)
                    let characters = Array(intended)
                    var typos: [String] = []
                    // 置き換え: 母音の 1 字を隣のキーに (2 つおきの所だけ、数を抑える)
                    for index in characters.indices where "aiueo".contains(characters[index]) && index % 2 == 1 {
                        for n in (neighbors[characters[index]] ?? []).prefix(2) where !"aiueo".contains(n) {
                            var t = characters
                            t[index] = n
                            typos.append(String(t))
                        }
                    }
                    // 入れ替え: 子音と母音の並びの入れ替え
                    for index in 0 ..< characters.count - 1 where !"aiueo".contains(characters[index]) && "aiueo".contains(characters[index + 1]) && index % 3 == 0 {
                        var t = characters
                        t.swapAt(index, index + 1)
                        typos.append(String(t))
                    }
                    for typoKeys in typos where HaniWordTypo.leftoverLatinCount(typoKeys) > HaniWordTypo.leftoverLatinCount(intended) {
                        total += 1
                        let chosen = self.choice(typoKeys, narrow: false, old: old, converter: converter)
                        if chosen == goal {
                            fixed += 1
                        } else if let chosen {
                            wrong += 1
                            wrongList.append("\(typoKeys)->\(chosen)")
                        } else {
                            none += 1
                        }
                    }
                }
                print("HANIWORD_TYPO_SUBSWAP mode=\(label) group=\(group) typos=\(total) fixed=\(fixed) wrong=\(wrong) none=\(none) wrong_list=\(wrongList.prefix(12))")
            }
        }
    }
}
