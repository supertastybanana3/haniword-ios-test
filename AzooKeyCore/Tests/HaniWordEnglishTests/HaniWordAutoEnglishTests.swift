//
//  HaniWordAutoEnglishTests.swift
//  HaniWord: 英字の打ち分けの入口 (HaniWordAutoEnglish) を、キーボードの拡張と同じ流れ (1 字ずつ willInput → 入れる → didInput) で確かめる。
//  表は Bundle.module の Tables を読む (キーボードの拡張と同じ)。変換器の候補も、実機と同じ既定の辞書で見る。
//

import Foundation
@testable import HaniWordEnglish
import KanaKanjiConverterModuleWithDefaultDictionary
import XCTest

// MainActor の物は使わない (Linux の XCTest は @MainActor の試験のクラスを見つけ出せず落ちる。HaniWordEnglish/linux で同じファイルを流す)
final class HaniWordAutoEnglishTests: XCTestCase {
    override func setUp() async throws {
        HaniWordAutoEnglish.prepare()
        let deadline = Date().addingTimeInterval(20)
        while !HaniWordAutoEnglish.isReady && Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(HaniWordAutoEnglish.isReady, "Tables が無い (Bundle.module)")
        // 前の試験の確定 (英語の文の続き・今の文に日本語があるか) を持ち越さない
        HaniWordAutoEnglish.forgetContext()
    }

    /// キーボードの拡張の InputManager.input と同じ順に 1 字ずつ打つ (入力中の字には記号の形、打ったキーの列にはキーの字。
    /// 数字は数字の面 (そのまま入れる) で打つなら direct)
    private func type(_ keys: String, english: inout HaniWordAutoEnglish, composing: inout ComposingText, digitsDirect: Bool = false) {
        for c in keys {
            let key = String(c)
            let style: InputStyle = digitsDirect && !c.isLetter ? .direct : .roman2kana
            // InputManager.input と同じく、先に ^ _ の上付き・下付きを試す
            if english.scriptInput(key, composingText: &composing, textBefore: composing.isEmpty ? "" : nil) {
                continue
            }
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

    /// 英字の語の大文字小文字のもう一方の形 (Windows 版 c6dcf49): 和文につながって表の形にした語は打ったままの小文字、単独で打った語は表の形。
    /// 候補の一覧の 2〜3 番に出す (キーボードの InputManager が HaniWordCaseAlternate で置く)
    func testCaseAlternatesForTableWords() {
        var glued = HaniWordAutoEnglish()
        var gluedComposing = ComposingText()
        self.type("zoomnosettei", english: &glued, composing: &gluedComposing)
        XCTAssertEqual(gluedComposing.convertTarget, "Zoomのせってい")
        XCTAssertEqual(glued.caseAlternates, [HaniWordAutoEnglish.CaseAlternate(shown: "Zoom", other: "zoom")])
        var alone = HaniWordAutoEnglish()
        var aloneComposing = ComposingText()
        self.type("zoom", english: &alone, composing: &aloneComposing)
        XCTAssertEqual(alone.caseAlternates, [HaniWordAutoEnglish.CaseAlternate(shown: "zoom", other: "Zoom")])
        // 社名・製品名などの表にだけある語 (gitlab) は小文字の形を足さない。文脈用の表にもある語 (github) は足す (Windows 版 f4daadc)
        var tableOnly = HaniWordAutoEnglish()
        var tableOnlyComposing = ComposingText()
        self.type("gitlabdekanri", english: &tableOnly, composing: &tableOnlyComposing)
        XCTAssertEqual(tableOnlyComposing.convertTarget, "GitLabでかんり")
        XCTAssertEqual(tableOnly.caseAlternates, [])
        var context = HaniWordAutoEnglish()
        var contextComposing = ComposingText()
        self.type("githubdekanri", english: &context, composing: &contextComposing)
        XCTAssertEqual(context.caseAlternates, [HaniWordAutoEnglish.CaseAlternate(shown: "GitHub", other: "github")])
        // 数字のすぐ後ろの単位は単位の表の形にし、もう一方の形は出さない (Windows 版 2d03ffa)
        var unit = HaniWordAutoEnglish()
        var unitComposing = ComposingText()
        self.type("7193pbno", english: &unit, composing: &unitComposing)
        XCTAssertEqual(unitComposing.convertTarget, "7193PBの")
        XCTAssertEqual(unit.caseAlternates, [])
        // 英字の語の無い入力は空
        var kana = HaniWordAutoEnglish()
        var kanaComposing = ComposingText()
        self.type("sakana", english: &kana, composing: &kanaComposing)
        XCTAssertEqual(kana.caseAlternates, [])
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

    /// ^ _ の上付き・下付き。答えは Windows 版の試験 (scripts.rs の scripts・emoticons_do_not_start_scripts・single_letter_subscripts)。
    /// file_name・my_var は、scripts.rs の試験は上付き・下付きの段だけを見ている (_ のあとを下付きにしない) ので、英字の打ち分けを通した
    /// Windows 版の答え (name・var はローマ字として読めるので かな) にした (HaniWordEnglish の examples/plan で確かめた)
    func testCaretScriptsFollowWindows() {
        var mismatches: [String] = []
        for (keys, expected) in [
            ("x^2", "x²"), ("10^23", "10²³"), ("10^-3", "10⁻³"), ("x^{n+1}", "xⁿ⁺¹"), ("H_2O", "H₂O"), ("SO_4^{2-}", "SO₄²⁻"),
            ("file_name", "file_なめ"), ("a_{ij}", "aᵢⱼ"), ("x^2y", "x²y"), ("A^T", "Aᵀ"), ("x^n", "xⁿ"), ("e^x", "eˣ"),
            ("x^2+y^2", "x²+y²"), ("e^{-x}", "e⁻ˣ"), ("a^b^c", "aᵇᶜ"), ("x_n", "xₙ"), ("S_n", "Sₙ"), ("_nC_r", "ₙCᵣ"),
            ("x_i+x_j", "xᵢ+xⱼ"), ("2x_k", "2xₖ"), ("x_b", "x_b"), ("x_y", "x_y"), ("my_var", "my_ゔぁr"), ("var1_n", "var1_n"), ("a_n", "aₙ"),
        ] {
            let got = self.typed(keys).convertTarget
            print("HANIWORD_SCRIPTS \(keys) -> \(got) (Windows: \(expected))")
            if got != expected {
                mismatches.append("\(keys): \(got) (Windows: \(expected))")
            }
        }
        XCTAssertTrue(mismatches.isEmpty, mismatches.joined(separator: "\n"))
    }

    /// 大文字で始めたときの打ち分け (12-03 の報告「大文字を入力するとその先小文字で打っても英字判定される」)。
    /// 答えは Windows 版の Rust (写し元は HaniWordEnglish/UPSTREAM.txt の commit。HaniWordEnglish の examples/plan) の答えそのもの。
    /// iPad の流れが Windows 版と同じ答えになることを確かめる (Watashi・Kよう は Windows 版でも同じ。直すかは Windows 版の決まりの話)。
    /// Anoktoume は 0.1.1 の写しでは Anokとうめ、0.1.2 の候補の写し (大文字 1 字 + 助詞 + 1 字の変数の直し) からは Aのkとうめ
    func testUppercaseStartMatchesWindows() {
        var mismatches: [String] = []
        for (keys, windows) in [
            ("Tokyoniiku", "Tokyoにいく"), ("Aniiku", "Aにいく"), ("Iphonewotsukau", "Iphoneをつかう"), ("Anoktoume", "Aのkとうめ"),
            ("Bgatadashii", "Bがただしい"), ("Xwomotomeru", "Xをもとめる"), ("Pythondekaku", "Pythonでかく"), ("Watashiha", "Watashiは"),
            ("Kyouhaiitenki", "Kyouはいいてんき"), ("Kekkaha", "Kekkaは"), ("Murigakaeru", "Muriがかえる"), ("Kurumidatta", "Kurumiだった"),
        ] {
            let got = self.typed(keys).convertTarget
            print("HANIWORD_UPPER \(keys) -> \(got) (Windows: \(windows))")
            if got != windows {
                mismatches.append("\(keys): \(got) (Windows: \(windows))")
            }
        }
        XCTAssertTrue(mismatches.isEmpty, mismatches.joined(separator: "\n"))
    }

    /// 2 字の略語のすぐ後ろに、ローマ字として読める並びが続く形 (Windows 版の 0.1.2 の候補の 2〜3 字の略語の決まり)。
    /// 0.1.1 の写しでは略語が小文字のまま (tvばんぐみ) か、後ろまで英字の並びに読まれていた
    func testShortAbbreviationThenKana() {
        XCTAssertEqual(self.typed("tvbangumi").convertTarget, "TVばんぐみ")
        XCTAssertEqual(self.typed("tvdemiru").convertTarget, "TVでみる")
    }

    /// 英字だけを空白で確定したあとの次の入力 (rare＋空白のあと earthwosaikutusuruk が並び全体で英字に見えた件の、iPad 側の分)。
    /// Enter・空白の確定は「利用者が英字を選んだ」にしない (Windows 版の latin_selected と同じ)。答えは、同じ 1 語の確定のあとの Windows 版の Rust の区切り。
    /// 2 語続けて確定したあとに並び全体が英字になるのは Windows 版でも同じで、打ち分けの側 (auto_english.rs) で直す
    func testAfterSpacedEnglishCommit() {
        var english = HaniWordAutoEnglish()
        var composing = ComposingText()
        self.type("rare", english: &english, composing: &composing)
        // 英字だけを空白で確定した (InputManager.commitEnglishWithSpaceIfNeeded → enter と同じ知らせ。候補は選んでいない)
        english.didComplete(text: "rare", remaining: ComposingText(), byUser: true, spaced: true)
        composing = ComposingText()
        var steps: [String] = []
        for c in "earthwosaikutusuruka" {
            if english.scriptInput(String(c), composingText: &composing, textBefore: composing.isEmpty ? "rare " : nil) {
                continue
            }
            english.willInput(String(c), inputStyle: .roman2kana, composingText: composing, textBefore: composing.isEmpty ? "rare " : nil)
            composing.insertAtCursorPosition(String(c), inputStyle: .roman2kana)
            english.didInput(composingText: &composing)
            steps.append(composing.convertTarget)
        }
        print("HANIWORD_AFTER_SPACE " + steps.joined(separator: " → "))
        XCTAssertTrue(steps.contains("earthをさいくつするk"), steps.joined(separator: " → "))
        XCTAssertFalse(steps.contains("earthwosaikutusuruk"), steps.joined(separator: " → "))
        HaniWordAutoEnglish.forgetContext()
    }

    /// ふつうの空白キー (次候補キーを使わない設定。iPad の版の既定) で英文を打つ流れ。英文の行を空白で区切って打ち、最後の語に「。」キーを付けて
    /// Enter で確定、改行、大文字で始まる語＋空白、打ちかけの子音で終わる語 (better) ＋空白。
    /// 前は空白キーがふつうの確定 (enter) だけで、打ち終えたときの区切りでの入れ直しも、英語の文の続きの知らせ (spaced) も無く、
    /// better は打っている間も確定も べってr だった (HANIWORD_SPACE_OLD の行)。直したあとは InputManager.commitWithSpaceKey と同じ順
    /// (finishForSpace → 英字だけなら英字のまま確定を spaced で知らせて半角の空白、ほかはふつうの確定と空白)
    func testPlainSpaceKeyFinishesEnglishWords() {
        struct Session {
            var english = HaniWordAutoEnglish()
            var composing = ComposingText()
            var document = ""
        }
        // InputManager.input と同じ順に 1 字ずつ (入力の始まりには、文書のキャレットの前の字を渡す)
        func typeKeys(_ keys: String, _ session: inout Session) -> [String] {
            var steps: [String] = []
            for c in keys {
                let key = String(c)
                let textBefore: String? = session.composing.isEmpty ? session.document : nil
                if !session.english.scriptInput(key, composingText: &session.composing, textBefore: textBefore) {
                    session.english.willInput(key, inputStyle: .roman2kana, composingText: session.composing, textBefore: textBefore)
                    session.composing.insertAtCursorPosition(HaniWordAutoEnglish.keySymbolForm(key), inputStyle: .roman2kana)
                    session.english.didInput(composingText: &session.composing)
                }
                steps.append(session.composing.convertTarget)
            }
            return steps
        }
        func commit(_ session: inout Session, spaced: Bool, trailingSpace: Bool) -> String {
            let text = session.composing.convertTarget
            session.english.didComplete(text: text, remaining: ComposingText(), byUser: true, spaced: spaced)
            session.document += text + (trailingSpace ? " " : "")
            session.composing = ComposingText()
            return text
        }
        // 直したあとの空白キー (InputManager.commitWithSpaceKey)
        func spaceKey(_ session: inout Session) -> String {
            if session.english.finishForSpace(composingText: &session.composing) {
                return commit(&session, spaced: true, trailingSpace: true)
            }
            return commit(&session, spaced: false, trailingSpace: true)
        }
        // 前の空白キー (ふつうの確定と空白だけ)
        func oldSpaceKey(_ session: inout Session) -> String {
            commit(&session, spaced: false, trailingSpace: true)
        }
        func run(_ space: (inout Session) -> String, label: String) -> (lastSteps: [String], committed: [String], document: String) {
            HaniWordAutoEnglish.forgetContext()
            var session = Session()
            var committed: [String] = []
            for word in ["will", "meet", "again"] {
                _ = typeKeys(word, &session)
                committed.append(space(&session))
            }
            _ = typeKeys("soon。", &session)
            committed.append(commit(&session, spaced: false, trailingSpace: false))
            session.document += "\n"
            _ = typeKeys("So", &session)
            committed.append(space(&session))
            let lastSteps = typeKeys("better", &session)
            committed.append(space(&session))
            print("HANIWORD_SPACE\(label) better: \(lastSteps.joined(separator: " → ")) | committed \(committed) | \(session.document.debugDescription)")
            HaniWordAutoEnglish.forgetContext()
            return (lastSteps, committed, session.document)
        }
        let old = run(oldSpaceKey, label: "_OLD")
        let fixed = run(spaceKey, label: "")
        XCTAssertEqual(fixed.committed, ["will", "meet", "again", "soon.", "So", "better"], "\(fixed) (前の流れ: \(old))")
        XCTAssertEqual(fixed.document, "will meet again soon.\nSo better ")
        // 英文の続き (英字を空白で確定した) なので、打っている間から英字
        XCTAssertEqual(fixed.lastSteps.last, "better", fixed.lastSteps.joined(separator: " → "))

        // 英語の文の続きでない (文書の頭) ときも、打っている間は べってr、空白キーで打ち終えて英字のまま確定する
        HaniWordAutoEnglish.forgetContext()
        var session = Session()
        let steps = typeKeys("better", &session)
        XCTAssertEqual(steps.last, "べってr", steps.joined(separator: " → "))
        XCTAssertEqual(spaceKey(&session), "better")
        XCTAssertEqual(session.document, "better ")
        // 日本語は英字にしない (ふつうの確定と空白)
        HaniWordAutoEnglish.forgetContext()
        session = Session()
        _ = typeKeys("sushi", &session)
        XCTAssertEqual(spaceKey(&session), "すし")
        HaniWordAutoEnglish.forgetContext()
    }

    /// 英字になった所の「かな」「カタカナ」の候補 (英字のままの候補の次)。ローマ字として最後まで読める綴りだけ
    func testKanaAlternativesForLatinParts() {
        for (keys, kana) in [("the", "てぇ"), ("two", "とぉ"), ("ipad", nil as String?)] {
            var english = HaniWordAutoEnglish()
            var composing = ComposingText()
            self.type(keys, english: &english, composing: &composing)
            var candidates: [Candidate] = []
            HaniWordAutoEnglish.ensureLiteralCandidate(&candidates, composingText: composing)
            english.insertKanaAlternatives(&candidates, composingText: composing)
            print("HANIWORD_KANA \(keys) [\(composing.convertTarget)] -> \(candidates.map(\.text))")
            if let kana {
                XCTAssertEqual(candidates.map(\.text), [composing.convertTarget, kana, HaniWordCandidates.katakana(kana)], keys)
            } else {
                XCTAssertEqual(candidates.map(\.text), [composing.convertTarget], keys)
            }
        }
    }

    /// 英字だけを打っているときの空白は確定して半角の空白 (Windows 版の english_only_at_boundary)
    func testEnglishOnlyAtBoundary() {
        func boundary(_ keys: String) -> Bool {
            var english = HaniWordAutoEnglish()
            var composing = ComposingText()
            self.type(keys, english: &english, composing: &composing)
            return english.englishOnlyAtBoundary(composingText: composing)
        }
        XCTAssertTrue(boundary("the"))
        XCTAssertTrue(boundary("python"))
        XCTAssertTrue(boundary("today"))
        XCTAssertFalse(boundary("kyouhatoday"))
        XCTAssertFalse(boundary("ipadwotsukau"))
        XCTAssertFalse(boundary("sushi"))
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

    /// n 1 つで終えた入力は、打ち終えると ん (Windows 版と同じ)。要素の数は打った列と同じまま
    func testTrailingNClosesOnFinish() {
        for (keys, reading) in [("sinbun", "しんぶん"), ("mikan", "みかん"), ("n", "ん"), ("remon", "れもん"), ("excelnobun", "Excelのぶん")] {
            let before = self.typed(keys)
            XCTAssertEqual(before.convertTarget.last, "n", keys)
            let after = self.typed(keys, finish: true)
            XCTAssertEqual(after.convertTarget, reading)
            XCTAssertEqual(after.input.count, keys.count, keys)
            XCTAssertTrue(after.isAtEndIndex, keys)
        }
        // ん まで打った入力・打ちかけの無い入力・ほかの打ちかけはそのまま
        for keys in ["sinbunn", "sinbunnmo", "sinbuns"] {
            var english = HaniWordAutoEnglish()
            var composing = ComposingText()
            self.type(keys, english: &english, composing: &composing)
            let before = composing
            XCTAssertFalse(HaniWordAutoEnglish.closeTrailingN(of: &composing), keys)
            XCTAssertEqual(composing, before, keys)
        }
        // 英単語の終わりの n は英字のまま
        for keys in ["python", "amazon", "kyouhapython"] {
            XCTAssertEqual(self.typed(keys, finish: true).convertTarget.last, "n", keys)
        }
        // 途中にカーソルがあるときは替えない
        var composing = self.typed("sinbun")
        _ = composing.moveCursorFromCursorPosition(count: -1)
        XCTAssertFalse(HaniWordAutoEnglish.closeTrailingN(of: &composing))
        // 1 段目の左のキーで選ぶ入力などでは n のまま
        var english = HaniWordAutoEnglish()
        composing = ComposingText()
        self.type("sinbun", english: &english, composing: &composing)
        _ = english.finish(composingText: &composing, closesTrailingN: false)
        XCTAssertEqual(composing.convertTarget, "しんぶn")
        // 続けて打った字は、入力中の字と打った列の対応を保ったまま入る
        XCTAssertTrue(english.finish(composingText: &composing))
        english.willInput("w", inputStyle: .roman2kana, composingText: composing, textBefore: nil)
        XCTAssertTrue(english.valid)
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
