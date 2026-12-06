//
//  HaniWordCaseAlternateTests.swift
//  HaniWord: 英字の語の大文字小文字のもう一方の形を、語だけの候補にして同音語の全文のすぐ後ろに出す決まり (HaniWordCaseAlternate)。
//  語は自作 (Trevlin、Windows 版の試験と同じ) と、和文につながったときだけ大文字にする表の語。iPad のシミュレーターと Linux の両方で流す
//

@testable import HaniWordEnglish
import KanaKanjiConverterModuleWithDefaultDictionary
import XCTest

final class HaniWordCaseAlternateTests: XCTestCase {
    private let alternates = [HaniWordAutoEnglish.CaseAlternate(shown: "Trevlin", other: "trevlin")]

    private func element(_ word: String, _ ruby: String) -> DicdataElement {
        DicdataElement(word: word, ruby: ruby, cid: CIDData.一般名詞.cid, mid: MIDData.一般.mid, value: -10)
    }

    func testWordOnlyIsTheWordOrTheHeadThroughTheWord() {
        let words = { (data: [DicdataElement]) in
            HaniWordCaseAlternate.wordOnly(data: data, text: data.map(\.word).joined(), alternates: self.alternates)?.map(\.word)
        }
        // 語が入力の頭なら語だけ (後ろの和文は入れない)
        XCTAssertEqual(words([self.element("Trevlin", "Trevlin"), self.element("で", "デ"), self.element("書く", "カク")]), ["trevlin"])
        // 途中の語なら頭から語まで (語より前は 1 番の表記のまま)
        XCTAssertEqual(words([self.element("新しい", "アタラシイ"), self.element("Trevlin", "Trevlin"), self.element("の", "ノ")]), ["新しい", "trevlin"])
        // 変換器は英字を 1 字ずつの要素にする: 続いた要素をつないで語を探し、字ごとに替える
        let letters = "Trevlin".map { self.element(String($0), String($0)) } + [self.element("で", "デ")]
        XCTAssertEqual(words(letters), ["t", "r", "e", "v", "l", "i", "n"])
        XCTAssertNil(words("Trevlins".map { self.element(String($0), String($0)) }))
        // 数字のすぐ後ろの語は、数字と分かれた要素でも替える
        let digits = [HaniWordAutoEnglish.CaseAlternate(shown: "3Trevlin", other: "3trevlin")]
        let split = [self.element("3", "3"), self.element("Trevlin", "Trevlin"), self.element("で", "デ")]
        XCTAssertEqual(HaniWordCaseAlternate.wordOnly(data: split, text: "3Trevlinで", alternates: digits)?.map(\.word), ["3", "trevlin"])
        // 語の一部 (Trevlins) や、入れた形の語が無い候補・表記が語の並びのとおりでない候補には作らない
        XCTAssertNil(words([self.element("Trevlins", "Trevlins"), self.element("で", "デ")]))
        XCTAssertNil(words([self.element("とれぶりん", "トレブリン"), self.element("で", "デ")]))
        XCTAssertNil(HaniWordCaseAlternate.wordOnly(data: [self.element("Trevlin", "Trevlin")], text: "TREVLIN", alternates: self.alternates))
    }

    func testPlacingAfterHomophoneSentences() {
        let place = { (list: [String], homophones: Set<String>, keep: Bool) in
            HaniWordCaseAlternate.placing(list, alternate: "trevlin", homophones: homophones, keepSecond: keep, text: { $0 })
        }
        // 同音語の全文が無ければ 2 番目、AI・「直」を 2 番目に置いたなら 3 番目
        XCTAssertEqual(place(["Trevlinで書く", "Trevlinで", "x", "trevlin"], [], false), ["Trevlinで書く", "trevlin", "Trevlinで", "x"])
        XCTAssertEqual(place(["Trevlinで書く", "AI", "x", "trevlin"], [], true), ["Trevlinで書く", "AI", "trevlin", "x"])
        // 同音語の全文 (2・3 番) のすぐ後ろ。間にほかの決まりの候補が入っても、最後の同音語の全文の後ろ
        XCTAssertEqual(place(["Trevlinで書く", "Trevlinで描く", "Trevlinで掻く", "x"], ["Trevlinで描く", "Trevlinで掻く"], false),
                       ["Trevlinで書く", "Trevlinで描く", "Trevlinで掻く", "trevlin", "x"])
        XCTAssertEqual(place(["Trevlinで書く", "学", "Trevlinで描く", "x"], ["Trevlinで描く"], true), ["Trevlinで書く", "学", "Trevlinで描く", "trevlin", "x"])
        // そこより前にもうあれば動かさない。1 番目は替えない。一覧が短ければ後ろ
        XCTAssertEqual(place(["Trevlinで書く", "trevlin", "x"], ["x"], false), ["Trevlinで書く", "trevlin", "x"])
        XCTAssertEqual(place(["Trevlin"], [], true), ["Trevlin", "trevlin"])
    }

    func testPlanDecodesCaseAlternates() {
        let plan = HaniWordAutoEnglish.decode("english=1\nDTrevlin\nRde\nCTrevlin\ttrevlin")
        XCTAssertEqual(plan?.pieces, [.direct("Trevlin"), .roman("de")])
        XCTAssertEqual(plan?.caseAlternates, self.alternates)
        // もう一方の形の行が無ければ空
        XCTAssertEqual(HaniWordAutoEnglish.decode("english=1\nDabc")?.caseAlternates, [])
    }
}

/// 和文につながったときだけ大文字にする表の語 (~ の行)。Rust の表を読むので、表の読み込みを待つ
final class HaniWordCaseAlternateTableTests: XCTestCase {
    override func setUp() async throws {
        HaniWordAutoEnglish.prepare()
        let deadline = Date().addingTimeInterval(20)
        while !HaniWordAutoEnglish.isReady && Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(HaniWordAutoEnglish.isReady, "表を読めなかった (Bundle.module の Tables)")
        HaniWordAutoEnglish.forgetContext()
    }

    func testJapaneseContextWordsAreCapitalizedOnlyWhenGlued() {
        // 和文にすき間なくつながると大文字、もう一方の形は打ったままの小文字
        for (keys, shown) in [("fablede", "Fable"), ("opusno", "Opus"), ("sonnetga", "Sonnet")] {
            let plan = HaniWordAutoEnglish.plan(keys, englishActive: false)
            XCTAssertEqual(plan?.pieces.first, .direct(shown), keys)
            XCTAssertEqual(plan?.caseAlternates, [.init(shown: shown, other: shown.lowercased())], keys)
        }
        // 英語の句の中は小文字のまま、もう一方の形が大文字
        let phrase = HaniWordAutoEnglish.plan("sonnet is", englishActive: true)
        print("HANIWORD_CASE_PHRASE \(String(describing: phrase?.pieces)) \(String(describing: phrase?.caseAlternates))")
        XCTAssertEqual(phrase?.pieces.first, .direct("sonnet"))
        XCTAssertEqual(phrase?.caseAlternates.first, .init(shown: "sonnet", other: "Sonnet"))
    }

    /// 数字のすぐ後ろと、数字＋半角の空白 1 つのすぐ後ろの語には、和文につながるときだけ直す表の形を当てずに打ったまま。大文字で打った語はそのまま
    func testNoJapaneseContextCaseAfterNumber() throws {
        for (keys, target) in [("3pixelnogazou", "3pixelのがぞう"), ("3 pixel", "3 pixel"), ("Pixeldetotta", "Pixelでとった"),
                               ("3zoomde", "3zoomで"), ("3 zoomde", "3 zoomで"), ("zoomde", "Zoomで")] {
            let composing = try XCTUnwrap(HaniWordAutoEnglish.composingThroughPlan(keys, englishActive: false), keys)
            XCTAssertEqual(composing.convertTarget, target, keys)
        }
        // 単位の形は空白なしのときだけ
        XCTAssertEqual(HaniWordAutoEnglish.composingThroughPlan("3gbno", englishActive: false)?.convertTarget, "3GBの")
        XCTAssertEqual(HaniWordAutoEnglish.composingThroughPlan("3 gbno", englishActive: false)?.convertTarget, "3 gbの")
    }

    /// 変換器 (実機と同じ既定の辞書、zenz なし) の 1 番で、入れた英字の語が 1 つの要素になり、語だけの候補が語の分の読みだけを覆う
    func testConverterHeadGivesTheWordOnlyCandidate() throws {
        let keys = "sonnetdekaku"
        let composing = try XCTUnwrap(HaniWordAutoEnglish.composingThroughPlan(keys, englishActive: false))
        let alternates = try XCTUnwrap(HaniWordAutoEnglish.plan(keys, englishActive: false)?.caseAlternates)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("haniword_case_alternate_tests", isDirectory: true)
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
        let head = try XCTUnwrap(KanaKanjiConverter.withDefaultDictionary().requestCandidates(composing, options: options).mainResults.first)
        print("HANIWORD_CASE_WORD_ONLY \(keys) head=\(head.text) data=\(head.data.map(\.word))")
        XCTAssertTrue(head.text.hasPrefix("Sonnet"), head.text)
        let data = HaniWordCaseAlternate.wordOnly(data: head.data, text: head.text, alternates: alternates)
        XCTAssertEqual(data?.map(\.word).joined(), "sonnet")
        XCTAssertEqual(data?.map(\.ruby).joined().count, "sonnet".count)
    }
}
