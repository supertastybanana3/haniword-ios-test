//
//  HaniWordInsertionJoinTests.swift
//  HaniWord: かなで書いた語の途中に短い読みを差し込んだときの、辞書だけの変換 (HaniWordInsertionJoin)
//

import Foundation
@testable import HaniWordEnglish
import KanaKanjiConverterModuleWithDefaultDictionary
import XCTest

final class HaniWordInsertionJoinTests: XCTestCase {
    func testTrailingKanaRunAndRight() {
        XCTAssertEqual(HaniWordInsertionJoin.trailingKanaRun("雪がふわ")?.text, "がふわ")
        XCTAssertEqual(HaniWordInsertionJoin.trailingKanaRun("雪がふわ")?.script, .hiragana)
        XCTAssertEqual(HaniWordInsertionJoin.trailingKanaRun("このトランポ")?.text, "トランポ")
        XCTAssertEqual(HaniWordInsertionJoin.trailingKanaRun("このトランポ")?.script, .katakana)
        XCTAssertEqual(HaniWordInsertionJoin.trailingKanaRun("ボーー")?.text, "ボーー")
        XCTAssertEqual(HaniWordInsertionJoin.trailingKanaRun("かきくけこさしすせそ")?.text, "くけこさしすせそ")
        XCTAssertNil(HaniWordInsertionJoin.trailingKanaRun(""))
        XCTAssertNil(HaniWordInsertionJoin.trailingKanaRun("庭"))
        XCTAssertNil(HaniWordInsertionJoin.trailingKanaRun("庭。"))
        XCTAssertEqual(HaniWordInsertionJoin.trimmedRight("がまう\nつぎ"), "がまう")
        XCTAssertEqual(HaniWordInsertionJoin.trimmedRight(String(repeating: "あ", count: 30)).count, 20)
    }

    /// 決まりの道 (変換は作り物): 左のかなが別の字になる・左のまま続く・助詞とつながる・右が漢字など
    func testRulesWithStubConversion() {
        let table: [String: HaniWordInsertionJoin.Converted] = [
            "にわはゆき": .init(text: "庭は雪", lastRightID: 1851),
            "にわはゆ": .init(text: "庭は湯", lastRightID: 1851),
            "くもがふわふわ": .init(text: "くもがふわふわ", lastRightID: 1281),
            "ねこをたく": .init(text: "猫を炊く", lastRightID: 700),
            "ねこを": .init(text: "猫を", lastRightID: 200),
            "とおくのうみ": .init(text: "とおくの海", lastRightID: 1851),
            "ちいさなむら": .init(text: "小さな村", lastRightID: 1851),
            "ちいさな": .init(text: "小さな", lastRightID: 1315),
        ]
        let convert: (String) -> HaniWordInsertionJoin.Converted? = { table[$0] }
        // 語の途中 (左のかなが別の字になる): 読みはかなのまま
        XCTAssertEqual(HaniWordInsertionJoin.insertedKana(reading: "き", left: "にわはゆ", right: "がまう", convert: convert), "き")
        // 左のかなのまま続く: 後ろのかな
        XCTAssertEqual(HaniWordInsertionJoin.insertedKana(reading: "わ", left: "くもがふわふ", right: "", convert: convert), "わ")
        // 左のまま始まって後ろが漢字: 今までどおり
        XCTAssertNil(HaniWordInsertionJoin.insertedKana(reading: "うみ", left: "とおくの", right: "へ", convert: convert))
        // 左のかなだけの変換の終わりが連体詞: 今までどおり
        XCTAssertNil(HaniWordInsertionJoin.insertedKana(reading: "むら", left: "ちいさな", right: "をみた", convert: convert))
        // 助詞と読みがつながる: 今までどおり
        XCTAssertNil(HaniWordInsertionJoin.insertedKana(reading: "たく", left: "ねこを", right: "", convert: convert))
        // カタカナの語の途中で右もカタカナ: 変換せずにカタカナ
        XCTAssertEqual(HaniWordInsertionJoin.insertedKana(reading: "り", left: "このトランポ", right: "ンで", convert: { _ in XCTFail(); return nil }), "リ")
        // 右が漢字・左のかなが 1 字・読みが長い・左がかなでない: 今までどおり
        XCTAssertNil(HaniWordInsertionJoin.insertedKana(reading: "き", left: "にわはゆ", right: "色", convert: convert))
        XCTAssertNil(HaniWordInsertionJoin.insertedKana(reading: "ふる", left: "雪が", right: "", convert: convert))
        XCTAssertNil(HaniWordInsertionJoin.insertedKana(reading: "きがまう", left: "にわはゆ", right: "", convert: convert))
        XCTAssertNil(HaniWordInsertionJoin.insertedKana(reading: "き", left: "庭", right: "", convert: convert))
        XCTAssertNil(HaniWordInsertionJoin.insertedKana(reading: "ki", left: "にわはゆ", right: "", convert: convert))
    }

    func testPromoteMovesKanaFirstAndDoesNotLearn() {
        let reading = "き"
        let kanji = Candidate(text: "木", value: -5, composingCount: .inputCount(2), lastMid: MIDData.一般.mid,
                              data: [DicdataElement(word: "木", ruby: "キ", cid: CIDData.一般名詞.cid, mid: MIDData.一般.mid, value: -5)])
        let kana = Candidate(text: "き", value: -14.5, composingCount: .inputCount(2), lastMid: MIDData.一般.mid,
                             data: [DicdataElement(word: "き", ruby: "キ", cid: CIDData.固有名詞.cid, mid: MIDData.一般.mid, value: -14.5)])
        var results = [kanji, kana]
        HaniWordInsertionJoin.promote(&results, kana: "き", reading: reading, inputCount: 2)
        XCTAssertEqual(results.map(\.text), ["き", "木"])
        XCTAssertFalse(results[0].isLearningTarget)
        var missing = [kanji]
        HaniWordInsertionJoin.promote(&missing, kana: "キ", reading: reading, inputCount: 2)
        XCTAssertEqual(missing.map(\.text), ["キ", "木"])
        XCTAssertEqual(HaniWordCandidates.reading(of: missing[0]), "キ")
    }

    private static func options() -> ConvertRequestOptions {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("haniword_insertion_tests", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return ConvertRequestOptions(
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
            metadata: .init(versionString: "HaniWord tests")
        )
    }

    /// 既定の辞書で変換する (キーボードの辞書だけの変換と同じ形)
    /// first は今のキーボードの 1 番目 (読み全体に合う最初の候補)、best は決まりが引く辞書の変換の 1 番目
    private static func converter() -> (first: (String) -> Candidate?, best: (String) -> Candidate?, join: (String, String, String) -> String?) {
        let converter = KanaKanjiConverter.withDefaultDictionary()
        let options = Self.options()
        let results: (String) -> [Candidate] = { reading in
            var composing = ComposingText()
            composing.insertAtCursorPosition(reading, inputStyle: .direct)
            let results = converter.requestCandidates(composing, options: options).mainResults
            converter.stopComposition()
            return results
        }
        let first: (String) -> Candidate? = { HaniWordCandidates.firstExactReading(results($0), reading: $0) }
        let best: (String) -> Candidate? = { HaniWordInsertionJoin.dictionaryBest(results($0), reading: $0) }
        let join: (String, String, String) -> String? = { reading, left, right in
            HaniWordInsertionJoin.insertedKana(reading: reading, left: left, right: right) { text in
                best(text).flatMap { c in c.data.last.map { HaniWordInsertionJoin.Converted(text: c.text, lastRightID: $0.rcid) } }
            }
        }
        return (first, best, join)
    }

    /// 既定の辞書で: 語の途中はかな、助詞のあとの語・助詞とつながる形は今までどおり
    func testWithDefaultDictionary() {
        let (_, best, join) = Self.converter()
        // 調べ: 左のかなだけ・つなげた列の 1 番目の語の並びと品詞の番号 (落ちたときの文に入れる)
        func dump(_ readings: [String]) -> String {
            readings.map { reading in
                let c = best(reading)
                return "\(reading)=\(c?.text ?? "-")[\(c.map { $0.data.map { "\($0.word)/\($0.lcid)/\($0.rcid)" }.joined(separator: " ") } ?? "-")]"
            }.joined(separator: " ")
        }
        XCTAssertEqual(join("き", "にわはゆ", "がまう"), "き")
        XCTAssertEqual(join("り", "このトランポ", "ンで"), "リ")
        XCTAssertEqual(join("わ", "くもがふわふ", ""), "わ")
        XCTAssertNil(join("たく", "ねこを", ""), dump(["ねこを", "ねこをたく"]))
        XCTAssertNil(join("うみ", "とおくの", "へ"), dump(["とおくの", "とおくのうみ"]))
        XCTAssertNil(join("むら", "ちいさな", "をみた"), dump(["ちいさな", "ちいさなむら"]))
    }

    /// 調べ: 作った組で、辞書だけの変換の 1 番目が替わる数。inside は語の途中 (かなが正しい)、afterParticle は助詞などのあとの語 (漢字が正しい)。
    /// 記録は HANIWORD_INSJOIN の行 (例の中身は出さない)
    func testCountsOnMadeCases() {
        let (first, _, join) = Self.converter()
        var insideFixed = 0, insideAlready = 0, insideMissed = 0
        for (left, reading, right) in Self.inside {
            let base = first(reading)?.text
            let joined = join(reading, left, right)
            if base == reading {
                insideAlready += 1
            } else if joined == reading {
                insideFixed += 1
            } else {
                insideMissed += 1
            }
        }
        var particleKept = 0, particleBroken = 0
        var brokenIndices: [Int] = []
        for (n, (left, reading, right)) in Self.afterParticle.enumerated() {
            if let joined = join(reading, left, right), joined != first(reading)?.text {
                particleBroken += 1
                brokenIndices.append(n)
            } else {
                particleKept += 1
            }
        }
        print("HANIWORD_INSJOIN brokenIndices=\(brokenIndices)")
        print("HANIWORD_INSJOIN inside=\(Self.inside.count) fixed=\(insideFixed) already=\(insideAlready) missed=\(insideMissed) afterParticle=\(Self.afterParticle.count) kept=\(particleKept) broken=\(particleBroken)")
        XCTAssertEqual(particleBroken, 0)
        XCTAssertGreaterThan(insideFixed, 0)
    }

    static let inside: [(String, String, String)] = [
        ("こねこがもこ", "も", "こで"),
        ("かぜでぷ", "る", "ぷるで"),
        ("かぜでぷ", "るぷ", "るで"),
        ("かぜでぷる", "ぷ", "ると"),
        ("みんなでぬ", "る", "ぬると"),
        ("みんなでぬ", "るぬ", "ると"),
        ("みんなでぬる", "ぬ", "るで"),
        ("けさはぺ", "た", "ぺたで"),
        ("けさはぺ", "たぺ", "たで"),
        ("けさはぺた", "ぺ", "たと"),
        ("こねこがぴ", "よ", "ぴよと"),
        ("こねこがぴ", "よぴ", "よと"),
        ("こねこがぴよ", "ぴ", "よで"),
        ("かぜでぽ", "こ", "ぽこで"),
        ("かぜでぽ", "こぽ", "こで"),
        ("かぜでぽこ", "ぽ", "こと"),
        ("みんなでち", "く", "ちくと"),
        ("みんなでち", "くち", "くと"),
        ("みんなでちく", "ち", "くで"),
        ("ぜんぶざ", "く", "ざくと"),
        ("ぜんぶざ", "くざ", "くと"),
        ("ぜんぶざく", "ざ", "くで"),
        ("けさはと", "ろ", "とろで"),
        ("けさはと", "ろと", "ろで"),
        ("けさはとろ", "と", "ろと"),
        ("こねこがね", "ば", "ねばと"),
        ("こねこがね", "ばね", "ばと"),
        ("こねこがねば", "ね", "ばで"),
        ("かぜでぺ", "こ", "ぺこで"),
        ("かぜでぺ", "こぺ", "こで"),
        ("かぜでぺこ", "ぺ", "こと"),
        ("みんなでぽ", "ろ", "ぽろと"),
        ("みんなでぽ", "ろぽ", "ろと"),
        ("みんなでぽろ", "ぽ", "ろで"),
        ("あさからぶ", "か", "ぶかで"),
        ("あさからぶ", "かぶ", "かで"),
        ("あさからぶか", "ぶ", "かと"),
        ("ぜんぶく", "ね", "くねと"),
        ("ぜんぶく", "ねく", "ねと"),
        ("ぜんぶくね", "く", "ねで"),
        ("けさはゆ", "ら", "ゆらで"),
        ("けさはゆ", "らゆ", "らで"),
        ("けさはゆら", "ゆ", "らと"),
        ("こねこがふ", "に", "ゃふにゃと"),
        ("こねこがふ", "にゃ", "ふにゃと"),
        ("こねこがふ", "にゃふ", "にゃと"),
        ("こねこがふに", "ゃ", "ふにゃで"),
        ("こねこがふに", "ゃふ", "にゃで"),
        ("こねこがふに", "ゃふに", "ゃで"),
        ("こねこがふにゃ", "ふ", "にゃと"),
        ("こねこがふにゃ", "ふに", "ゃと"),
        ("こねこがふにゃふ", "に", "ゃで"),
        ("かぜでむ", "に", "むにで"),
        ("かぜでむ", "にむ", "にで"),
        ("かぜでむに", "む", "にと"),
        ("みんなでふ", "わ", "ふわと"),
        ("みんなでふ", "わふ", "わと"),
        ("みんなでふわ", "ふ", "わで"),
        ("ぜんぶぴ", "か", "ぴかと"),
        ("ぜんぶぴ", "かぴ", "かと"),
        ("ぜんぶぴか", "ぴ", "かで"),
        ("こねこがの", "ん", "びりと"),
        ("こねこがの", "んび", "りと"),
        ("こねこがのん", "び", "りで"),
        ("かぜです", "っ", "かりで"),
        ("かぜです", "っか", "りで"),
        ("かぜですっ", "か", "りと"),
        ("みんなでま", "る", "でと"),
        ("けさはち", "ょ", "うどで"),
        ("けさはち", "ょう", "どで"),
        ("けさはちょ", "う", "どと"),
        ("みんなでた", "っ", "ぷりと"),
        ("みんなでた", "っぷ", "りと"),
        ("みんなでたっ", "ぷ", "りで"),
        ("けさはぎ", "り", "ぎりで"),
        ("けさはぎ", "りぎ", "りで"),
        ("けさはぎり", "ぎ", "りと"),
        ("あさからう", "っ", "かりで"),
        ("あさからう", "っか", "りで"),
        ("あさからうっ", "か", "りと"),
        ("ぜんぶぼ", "ん", "やりと"),
        ("ぜんぶぼ", "んや", "りと"),
        ("ぜんぶぼん", "や", "りで"),
        ("けさはす", "や", "すやで"),
        ("けさはす", "やす", "やで"),
        ("けさはすや", "す", "やと"),
        ("かぜでど", "き", "どきで"),
        ("かぜでど", "きど", "きで"),
        ("かぜでどき", "ど", "きと"),
        ("みんなでわ", "く", "わくと"),
        ("みんなでわ", "くわ", "くと"),
        ("みんなでわく", "わ", "くで"),
        ("けさはぽ", "か", "ぽかで"),
        ("けさはぽ", "かぽ", "かで"),
        ("けさはぽか", "ぽ", "かと"),
        ("かぜでも", "ぐ", "もぐで"),
        ("かぜでも", "ぐも", "ぐで"),
        ("かぜでもぐ", "も", "ぐと"),
    ]
    static let afterParticle: [(String, String, String)] = [
        ("まどのそとに", "たけ", "にいく"),
        ("あるいて", "くき", "までいく"),
        ("とおくの", "むら", "へ"),
        ("ちいさな", "むら", "をみた"),
        ("まどのそとに", "いけ", "にいく"),
        ("あるいて", "たき", "にいく"),
        ("とおくの", "かわ", "とか"),
        ("とおくの", "うみ", "へ"),
        ("ちいさな", "うみ", "をみた"),
        ("ちいさな", "そら", "とか"),
        ("あるいて", "いえ", "にいく"),
        ("ちいさな", "てら", "をみた"),
        ("ちいさな", "はし", "とか"),
        ("まどのそとに", "ほん", "にいく"),
        ("あるいて", "かさ", "にいく"),
        ("ちいさな", "にわ", "をみた"),
        ("ちいさな", "つくえ", "とか"),
        ("あるいて", "みち", "までいく"),
    ]
}
