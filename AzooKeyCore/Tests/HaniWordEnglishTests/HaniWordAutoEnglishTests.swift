//
//  HaniWordAutoEnglishTests.swift
//  HaniWord: 英字の打ち分けの入口 (HaniWordAutoEnglish) を、キーボードの拡張と同じ流れ (1 字ずつ willInput → 入れる → didInput) で確かめる。
//  表は Bundle.module の Tables を読む (キーボードの拡張と同じ)。変換器の候補も、実機と同じ既定の辞書で見る。
//

import Foundation
@testable import HaniWordEnglish
import KanaKanjiConverterModuleWithDefaultDictionary
import XCTest

@MainActor final class HaniWordAutoEnglishTests: XCTestCase {
    override func setUp() async throws {
        HaniWordAutoEnglish.prepare()
        let deadline = Date().addingTimeInterval(20)
        while !HaniWordAutoEnglish.isReady && Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(HaniWordAutoEnglish.isReady, "表を読めなかった (Bundle.module の Tables)")
    }

    /// キーボードの拡張の InputManager.input と同じ順に 1 字ずつ打つ (入力中の字には記号の形、打ったキーの列にはキーの字。
    /// 数字は数字の面 (そのまま入れる) で打つなら direct)
    private func type(_ keys: String, english: inout HaniWordAutoEnglish, composing: inout ComposingText, digitsDirect: Bool = false) {
        for c in keys {
            let key = String(c)
            let style: InputStyle = digitsDirect && !c.isLetter ? .direct : .roman2kana
            english.willInput(key, inputStyle: style, composingText: composing, textBefore: composing.isEmpty ? "" : nil)
            composing.insertAtCursorPosition(HaniWordAutoEnglish.keySymbolForm(key), inputStyle: style)
            english.didInput(composingText: &composing)
        }
    }

    private func typed(_ keys: String, finish: Bool = false, digitsDirect: Bool = false) -> ComposingText {
        var english = HaniWordAutoEnglish()
        var composing = ComposingText()
        self.type(keys, english: &english, composing: &composing, digitsDirect: digitsDirect)
        if finish {
            _ = english.finish(composingText: &composing)
        }
        return composing
    }

    func testEnglishWordsStayLatin() {
        XCTAssertEqual(self.typed("ipadwotsukau").convertTarget, "iPadをつかう")
        XCTAssertEqual(self.typed("pythondekaku").convertTarget, "Pythonでかく")
        XCTAssertEqual(self.typed("githubnikousinsuru").convertTarget, "GitHubにこうしんする")
        XCTAssertEqual(self.typed("youtubewomiru").convertTarget, "YouTubeをみる")
        // the は てぇ でなく英字 (Windows 版の UNCOMMON_SMALL_KANA。区切りのコスト 4)
        XCTAssertEqual(self.typed("the").convertTarget, "the")
        XCTAssertEqual(self.typed("the", finish: true).convertTarget, "the")
        XCTAssertEqual(self.typed("two").convertTarget, "two")
        XCTAssertEqual(self.typed("who").convertTarget, "who")
        XCTAssertTrue(self.typed("thebook").convertTarget.hasPrefix("the"), self.typed("thebook").convertTarget)
    }

    func testJapaneseStaysKana() {
        XCTAssertEqual(self.typed("sushiwotabeta").convertTarget, "すしをたべた")
        XCTAssertEqual(self.typed("konnnichiha").convertTarget, "こんにちは")
        XCTAssertEqual(self.typed("nihongo").convertTarget, "にほんご")
    }

    func testFinishingOnNextCandidate() {
        // 打っている途中は とだy (ローマ字の打ちかけ)、次候補で打ち終えると today
        XCTAssertEqual(self.typed("kyouhatoday").convertTarget, "きょうはとだy")
        XCTAssertEqual(self.typed("kyouhatoday", finish: true).convertTarget, "きょうはtoday")
    }

    func testBackspaceRemovesOneLatinLetter() {
        var english = HaniWordAutoEnglish()
        var composing = ComposingText()
        self.type("ipadwo", english: &english, composing: &composing)
        XCTAssertEqual(composing.convertTarget, "iPadを")
        // を (ローマ字 1 音節) を消す
        XCTAssertTrue(english.deleteBackward(count: 1, composingText: &composing))
        XCTAssertEqual(composing.convertTarget, "iPad")
        // 英字を 1 字消す (ipa は英語でないので かな に戻る)
        XCTAssertTrue(english.deleteBackward(count: 1, composingText: &composing))
        XCTAssertEqual(composing.convertTarget, "いぱ")
        // 打ち足すと、また英字になる
        self.type("d", english: &english, composing: &composing)
        XCTAssertEqual(composing.convertTarget, "iPad")
    }

    /// 、。の打ち分け: iPad の「、」「。」キーは Windows 版の , . キーに当たる。答えは Windows 版の試験
    /// (auto_english.rs の comma_and_period_after_english_follow_the_sentence_language・slash_and_period_after_digits_and_latin_stay_half_width) の区切り
    func testCommaAndPeriodFollowWindows() {
        for (keys, expected) in [
            ("github、youtube。", "GitHub、YouTube。"),
            ("ashitahagithub、", "あしたはGitHub、"),
            ("github、youtubegaii。", "GitHub、YouTubeがいい。"),
            ("saitohagithub。youtubedesu。", "さいとはGitHub.YouTubeです。"),
            ("github、", "GitHub,"),
            ("sushi、", "すし、"),
            ("2。5", "2.5"),
            ("goukeiha100。", "ごうけいは100。"),
            ("siryou。pdfha", "しりょう。pdfは"),
            ("sorede。gohannwotaberu", "それで。ごはんをたべる"),
            ("1、000enn", "1,000えん"),
            ("1、2345", "1、2345"),
            ("su-pa-", "すーぱー"),
        ] {
            XCTAssertEqual(self.typed(keys.replacingOccurrences(of: "-", with: "ー")).convertTarget, expected, keys)
        }
        // 数字と記号の面 (そのまま入れる) の数字と「?。」キー
        XCTAssertEqual(self.typed("2。5", digitsDirect: true).convertTarget, "2.5")
        XCTAssertEqual(self.typed("1、2345", digitsDirect: true).convertTarget, "1、2345")
    }

    /// 記号の形: ! ? ~ は全角、ほかの設定で選べる記号は半角。、。ー「」〜 と英数字はそのまま
    func testKeySymbolForms() {
        XCTAssertEqual(HaniWordAutoEnglish.keySymbolForm("!"), "！")
        XCTAssertEqual(HaniWordAutoEnglish.keySymbolForm("?"), "？")
        XCTAssertEqual(HaniWordAutoEnglish.keySymbolForm("！"), "！")
        XCTAssertEqual(HaniWordAutoEnglish.keySymbolForm("("), "(")
        XCTAssertEqual(HaniWordAutoEnglish.keySymbolForm("（"), "(")
        XCTAssertEqual(HaniWordAutoEnglish.keySymbolForm("@"), "@")
        XCTAssertEqual(HaniWordAutoEnglish.keySymbolForm("^_^"), "^_^")
        XCTAssertEqual(HaniWordAutoEnglish.keySymbolForm("¥"), "¥")
        XCTAssertEqual(HaniWordAutoEnglish.keySymbolForm("\\"), "\\")
        for kept in ["、", "。", "ー", "「", "」", "〜", "a", "1", "/"] {
            XCTAssertEqual(HaniWordAutoEnglish.keySymbolForm(kept), kept)
        }
        XCTAssertEqual(self.typed("sugoi!").convertTarget, "すごい！")
        XCTAssertEqual(self.typed("(kakko)").convertTarget, "(かっこ)")
    }

    /// 2。 を次候補で選んでから数字を打ったら、確定せずに入力に戻す (Windows 版の number_continues_conversion)
    func testNumberContinuesAfterSelection() {
        XCTAssertTrue(HaniWordAutoEnglish.numberContinues(reading: "2。", charBefore: nil))
        XCTAssertTrue(HaniWordAutoEnglish.numberContinues(reading: "12、", charBefore: nil))
        XCTAssertTrue(HaniWordAutoEnglish.numberContinues(reading: "。", charBefore: "3"))
        XCTAssertFalse(HaniWordAutoEnglish.numberContinues(reading: "あ。", charBefore: nil))
        XCTAssertFalse(HaniWordAutoEnglish.numberContinues(reading: "2", charBefore: nil))
    }

    /// 入力中の文字列の末尾の、まだかなになっていないローマ字 (ライブ変換で末尾にそのまま見せる字)
    func testPendingRomanTail() {
        XCTAssertEqual(HaniWordAutoEnglish.pendingRomanTail(of: self.typed("kak")), "k")
        XCTAssertEqual(HaniWordAutoEnglish.pendingRomanTail(of: self.typed("watash")), "sh")
        XCTAssertEqual(HaniWordAutoEnglish.pendingRomanTail(of: self.typed("ipadw")), "w")
        // 打ち分けでそのまま入れた英字 (iPad) は打ちかけではない
        XCTAssertEqual(HaniWordAutoEnglish.pendingRomanTail(of: self.typed("ipad")), "")
        XCTAssertEqual(HaniWordAutoEnglish.pendingRomanTail(of: self.typed("kana")), "")
        XCTAssertEqual(HaniWordAutoEnglish.pendingRomanTail(of: ComposingText()), "")
    }

    func testCursorMoveStopsDetection() {
        var english = HaniWordAutoEnglish()
        var composing = ComposingText()
        self.type("ipa", english: &english, composing: &composing)
        // ほかの操作 (カーソル移動) で入力中の文字列が変わったら、その入力の間は判定しない
        _ = composing.moveCursorFromCursorPosition(count: -1)
        self.type("d", english: &english, composing: &composing)
        XCTAssertFalse(english.valid)
        XCTAssertFalse(composing.convertTarget.contains("iPad"))
    }

    /// 変換器の候補 (実機と同じ既定の辞書、zenz なし)。Windows 版と同じく、英字は .direct で渡るので候補にも英字のまま入る
    func testConverterCandidates() {
        let converter = KanaKanjiConverter.withDefaultDictionary()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("haniword_english_tests", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let options = ConvertRequestOptions(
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
            metadata: .init(versionString: "HaniWord tests")
        )
        // the・two・who など: 入力中の字が英字なら、英字のままの候補が 1 番目 (ensureLiteralCandidate。キーボードの拡張の setResult と同じ)
        for keys in ["the", "thebook", "aboutthe", "two", "who", "theha"] {
            let composing = self.typed(keys)
            var results = converter.requestCandidates(composing, options: options).mainResults
            print("HANIWORD_CANDIDATES \(keys) [\(composing.convertTarget)] inputs=\(composing.input.map { "\($0.inputStyle == .direct ? "D" : "R")" }.joined()) -> \(results.prefix(5).map(\.text))")
            HaniWordAutoEnglish.ensureLiteralCandidate(&results, composingText: composing)
            print("HANIWORD_CANDIDATES_LITERAL \(keys) -> \(results.prefix(5).map(\.text))")
            XCTAssertTrue(results.contains { $0.text == composing.convertTarget }, keys)
            if composing.convertTarget.allSatisfy(\.isASCII) {
                XCTAssertEqual(results.first?.text, composing.convertTarget, keys)
            }
            var plain = ComposingText()
            plain.insertAtCursorPosition(keys, inputStyle: .roman2kana)
            let plainTexts = converter.requestCandidates(plain, options: options).mainResults.prefix(5).map(\.text)
            print("HANIWORD_CANDIDATES_PLAIN \(keys) [\(plain.convertTarget)] -> \(plainTexts)")
        }
        for (keys, expected) in [("ipadwotsukau", "iPadを使う"), ("pythondekaku", "Pythonで書く"), ("githubnikousinsuru", "GitHubに更新する")] {
            let composing = self.typed(keys)
            let results = converter.requestCandidates(composing, options: options)
            let texts = results.mainResults.prefix(5).map(\.text)
            print("HANIWORD_CANDIDATES \(keys) [\(composing.convertTarget)] -> \(texts)")
            XCTAssertTrue(texts.contains(expected), "\(keys): \(texts)")
            // 打ち分けなし (azooKey のまま) の候補も記録する
            var plain = ComposingText()
            plain.insertAtCursorPosition(keys, inputStyle: .roman2kana)
            let plainTexts = converter.requestCandidates(plain, options: options).mainResults.prefix(5).map(\.text)
            print("HANIWORD_CANDIDATES_PLAIN \(keys) [\(plain.convertTarget)] -> \(plainTexts)")
        }
    }
}
