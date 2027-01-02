//
//  HaniWordLearningConversionTests.swift
//
//  HaniWord (azooKey-Windows の写し) の学習の直しを、本家 5a9c4f6 に写し替えたものの試験 (本体の辞書を使う)。例は自作
//

import Foundation
@testable import KanaKanjiConverterModuleWithDefaultDictionary
import XCTest

final class HaniWordLearningConversionTests: XCTestCase {
    private func options(memory: URL, prediction: ConvertRequestOptions.PredictionMode = .disabled) -> ConvertRequestOptions {
        ConvertRequestOptions(
            N_best: 10,
            requireJapanesePrediction: prediction,
            requireEnglishPrediction: .disabled,
            keyboardLanguage: .ja_JP,
            englishCandidateInRoman2KanaInput: true,
            fullWidthRomanCandidate: false,
            halfWidthKanaCandidate: false,
            learningType: .inputAndOutput,
            maxMemoryCount: 65536,
            shouldResetMemory: false,
            memoryDirectoryURL: memory,
            sharedContainerURL: memory,
            textReplacer: .empty,
            specialCandidateProviders: [],
            typoCorrectionMode: .disabled,
            metadata: nil
        )
    }

    private func composing(_ hiragana: String) -> ComposingText {
        var c = ComposingText()
        c.insertAtCursorPosition(hiragana, inputStyle: .direct)
        return c
    }

    private func temporaryDirectory(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [String: Bool] = [:]
        func note(_ key: String, _ value: Bool) { lock.lock(); items[key] = value; lock.unlock() }
        func value(_ key: String) -> Bool? { lock.lock(); defer { lock.unlock() }; return items[key] }
    }

    /// 別の入力の道の格子に足す語: 学習した語 (まだ書き込んでいない覚えも) を返す。学習を使わない設定では返さない
    func testStoredWordsForAlternateInput() throws {
        let dir = try self.temporaryDirectory("HaniWordStoredWords")
        defer { try? FileManager.default.removeItem(at: dir) }
        let converter = KanaKanjiConverter.withDefaultDictionary()
        _ = converter.requestCandidates(composing("かくう"), options: options(memory: dir))
        converter.stopComposition()
        XCTAssertFalse(converter.haniwordStoredWords(options: options(memory: dir)).learned.contains { $0.word == "架宇語" })
        let made = Candidate(
            text: "架宇語",
            value: -10,
            composingCount: .inputCount(4),
            lastMid: MIDData.一般.mid,
            data: [DicdataElement(word: "架宇語", ruby: "カウゴ", cid: CIDData.固有名詞.cid, mid: MIDData.一般.mid, value: -10)]
        )
        converter.updateLearningData(made)
        let stored = converter.haniwordStoredWords(options: options(memory: dir))
        XCTAssertTrue(stored.learned.contains { $0.word == "架宇語" && $0.ruby == "カウゴ" }, "\(stored.learned.map(\.word))")
        var off = options(memory: dir)
        off.learningType = .nothing
        XCTAssertTrue(converter.haniwordStoredWords(options: off).learned.isEmpty)
    }

    /// 学習の守り (DicdataStore.learnedElementGuard) が真を返した学習の要素は、格子に入らない (Windows 版の学習の効きすぎの L2)
    func testLearnedElementGuardKeepsRiskyLearnedElementsOut() throws {
        let dir = try self.temporaryDirectory("HaniWordLearnGuard")
        defer {
            try? FileManager.default.removeItem(at: dir)
            DicdataStore.learnedElementGuard = nil
        }
        let converter = KanaKanjiConverter.withDefaultDictionary()
        let reading = "かがく"
        let katakana = "カガク"
        let before = converter.requestCandidates(composing(reading), options: options(memory: dir))
        let top = try XCTUnwrap(before.mainResults.first?.text)
        // 1 番目でない、読み全体の 1 語の候補を学習する
        let target = try XCTUnwrap(before.mainResults.first { $0.text != top && $0.data.count == 1 && $0.data[0].ruby == katakana })
        converter.updateLearningData(target)
        converter.stopComposition()
        func learnedTargetAppears(_ result: ConversionResult) -> Bool {
            result.mainResults.contains { $0.data.contains { $0.metadata.contains(.isLearned) && $0.word == target.text } }
        }
        XCTAssertTrue(learnedTargetAppears(converter.requestCandidates(composing(reading), options: options(memory: dir))))

        // 守りが危ないとした学習の要素は使わない。2 つ目の引数は「本体の辞書に 1 語で載っているか」
        let calls = Calls()
        let targetText = target.text
        DicdataStore.learnedElementGuard = { element, inDictionary in
            calls.note("target", inDictionary(element.ruby, element.word))
            calls.note("madeUp", inDictionary(element.ruby, "存在しない語の字"))
            return element.word == targetText
        }
        converter.stopComposition()
        XCTAssertFalse(learnedTargetAppears(converter.requestCandidates(composing(reading), options: options(memory: dir))))
        XCTAssertEqual(calls.value("target"), true)
        XCTAssertEqual(calls.value("madeUp"), false)

        // 守りを外せば元どおり
        DicdataStore.learnedElementGuard = nil
        converter.stopComposition()
        XCTAssertTrue(learnedTargetAppears(converter.requestCandidates(composing(reading), options: options(memory: dir))))
    }

    /// 左の語に付く語 (接尾の名詞の「心」) で終わる確定のすぐあとに「感染」を確定すると、つないだ「心感染」も覚える。
    /// これは利用者が選んだ 1 語ではないので、同じ読みの「しんかんせん」を打ったときに、辞書の語「新幹線」を追い越さない
    func testLearnedElementStartingWithSuffixDoesNotOvertakeDictionaryWord() throws {
        let dir = try self.temporaryDirectory("HaniWordSuffixedElement")
        defer { try? FileManager.default.removeItem(at: dir) }
        HaniWordLearningLift.clearWithheld()
        let converter = KanaKanjiConverter.withDefaultDictionary()
        func candidate(_ words: [(word: String, ruby: String, cid: Int)]) -> Candidate {
            Candidate(
                text: words.map(\.word).joined(),
                value: -20,
                composingCount: .surfaceCount(words.map(\.ruby.count).reduce(0, +)),
                lastMid: MIDData.一般.mid,
                data: words.map { DicdataElement(word: $0.word, ruby: $0.ruby, cid: $0.cid, mid: MIDData.一般.mid, value: -10) }
            )
        }
        func results(_ reading: String, prediction: ConvertRequestOptions.PredictionMode = .disabled) -> [Candidate] {
            let results = converter.requestCandidates(composing(reading), options: options(memory: dir, prediction: prediction)).mainResults
            converter.stopComposition()
            return HaniWordLearningLift.promotingExactLearned(results, reading: reading)
        }
        XCTAssertEqual(results("しんかんせん").first?.text, "新幹線")
        converter.updateLearningData(candidate([("研究", "ケンキュウ", CIDData.一般名詞.cid), ("心", "シン", 1298)]))
        converter.updateLearningData(candidate([("感染", "カンセン", CIDData.一般名詞.cid)]))
        converter.stopComposition()

        let learned = converter.haniwordStoredWords(options: options(memory: dir)).learned
        XCTAssertTrue(learned.contains { $0.word == "心感染" && $0.ruby == "シンカンセン" }, "\(learned.map(\.word))")
        XCTAssertEqual(results("しんかんせん", prediction: .disabled).first?.text, "新幹線")
        XCTAssertEqual(results("しんかんせんが", prediction: .disabled).first?.text, "新幹線が")
        // 予測を混ぜると 1 番は続きの語 (新幹線の など) になりうるので、頭の字だけを見る
        for reading in ["しんかんせん", "しんかんせんが"] {
            XCTAssertEqual(results(reading, prediction: .autoMix).first?.text.hasPrefix("新幹線"), true, reading)
        }
        // 利用者が新しく作った語の印 (AI で優先する) も付けない。字は一覧に残す
        let elements = results("しんかんせん").flatMap(\.data).filter { $0.word == "心感染" }
        XCTAssertFalse(elements.isEmpty)
        XCTAssertTrue(elements.allSatisfy { !$0.metadata.contains(.isFromUserDictionary) })
    }

    /// 「咲いた」を覚えたあとに「さい」だけを打っても、後ろに た が要る「咲い」は 1 番目に来ない (何回覚えても)。「さいた」の一覧は今までどおり。
    /// 「掘った」は、覚えた「掘っ」が予測の候補として出て 1 番目に来ていた組
    func testLearnedStemDoesNotTakeTheShortReading() throws {
        for (reading, stem, word) in [("さいた", "さい", "咲いた"), ("ゆらいだ", "ゆらい", "揺らいだ"), ("ほった", "ほっ", "掘った")] {
            for times in [1, 5] {
                let dir = try self.temporaryDirectory("HaniWordDanglingStem")
                defer { try? FileManager.default.removeItem(at: dir) }
                HaniWordLearningLift.clearWithheld()
                let converter = KanaKanjiConverter.withDefaultDictionary()
                func list(_ reading: String) -> [String] {
                    let results = converter.requestCandidates(composing(reading), options: options(memory: dir)).mainResults
                    converter.stopComposition()
                    return HaniWordLearningLift.promotingExactLearned(results, reading: reading).map(\.text)
                }
                for _ in 0 ..< times {
                    let candidate = try XCTUnwrap(converter.requestCandidates(composing(reading), options: options(memory: dir)).mainResults.first { $0.text == word })
                    converter.updateLearningData(candidate)
                    converter.stopComposition()
                }
                XCTAssertNotEqual(list(stem).first, String(word.dropLast()), "\(word) \(times)")
                // 1 字ずつ打ち足したとき (前の格子を使い回す道) も同じ
                var typed = ComposingText()
                var results: [Candidate] = []
                for character in stem {
                    typed.insertAtCursorPosition(String(character), inputStyle: .direct)
                    results = converter.requestCandidates(typed, options: options(memory: dir)).mainResults
                }
                converter.stopComposition()
                XCTAssertNotEqual(HaniWordLearningLift.promotingExactLearned(results, reading: stem).first?.text, String(word.dropLast()), "\(word) \(times) 打ち足し")
                // 後ろに た が続く読みの一覧は、この扱いを切ったときと同じ
                let now = list(reading)
                HaniWordLearningLift.holdsBackDanglingForms = false
                HaniWordLearningLift.clearWithheld()
                let before = list(reading)
                HaniWordLearningLift.holdsBackDanglingForms = true
                XCTAssertEqual(now, before, "\(word) \(times)")
            }
        }
        HaniWordLearningLift.clearWithheld()
    }

    /// 覚えた語は、文の途中でも、1 字ずつ打ち足したときに効く (学習を保存する前も、保存したあとも、一度に入れたときと同じ)
    func testLearnedWordWorksInsideSentenceWhenTypedOneByOne() throws {
        for (reading, word, sentence, expected) in [("さいた", "咲いた", "にわにさいた", "庭に咲いた"), ("きれない", "切れない", "もうきれない", "もう切れない")] {
            for saves in [false, true] {
                let dir = try self.temporaryDirectory("HaniWordOneByOne")
                defer { try? FileManager.default.removeItem(at: dir) }
                HaniWordLearningLift.clearWithheld()
                let converter = KanaKanjiConverter.withDefaultDictionary()
                for _ in 0 ..< 3 {
                    let candidate = try XCTUnwrap(converter.requestCandidates(composing(reading), options: options(memory: dir)).mainResults.first { $0.text == word })
                    converter.updateLearningData(candidate)
                    converter.stopComposition()
                }
                if saves {
                    converter.commitUpdateLearningData()
                }
                let atOnce = converter.requestCandidates(composing(sentence), options: options(memory: dir)).mainResults.first?.text
                converter.stopComposition()
                var typed = ComposingText()
                var oneByOne: String?
                for character in sentence {
                    typed.insertAtCursorPosition(String(character), inputStyle: .direct)
                    oneByOne = converter.requestCandidates(typed, options: options(memory: dir)).mainResults.first?.text
                }
                converter.stopComposition()
                XCTAssertEqual(atOnce, expected, "saves \(saves)")
                XCTAssertEqual(oneByOne, expected, "saves \(saves)")
            }
        }
        HaniWordLearningLift.clearWithheld()
    }

    /// 1 回だけ覚えた、あまり使わない字は、保存する前でも後でも、別の文の 1 番目を取らない (保存する前だけ、予測の候補に、学習の点の上限を通らない道があった)。
    /// 同じ読みだけを打ち直したときは、保存する前は 1 番目に、保存したあとも 2 番目までに来る
    func testLearnedValueIsCappedBeforeSavingToo() throws {
        for (reading, word, sentence, expected) in [("まもろう", "護ろう", "もうまもろう", "もう守ろう"), ("であえ", "出逢え", "もうであえ", "もう出会え")] {
            let dir = try self.temporaryDirectory("HaniWordCapBeforeSaving")
            defer { try? FileManager.default.removeItem(at: dir) }
            HaniWordLearningLift.clearWithheld()
            let converter = KanaKanjiConverter.withDefaultDictionary()
            var lists: [[String]] = []
            func typeOneByOne(_ text: String) -> [Candidate] {
                var typed = ComposingText()
                var results: [Candidate] = []
                for character in text {
                    typed.insertAtCursorPosition(String(character), inputStyle: .direct)
                    results = converter.requestCandidates(typed, options: options(memory: dir, prediction: .autoMix)).mainResults
                }
                converter.stopComposition()
                return results
            }
            let candidate = try XCTUnwrap(converter.requestCandidates(composing(reading), options: options(memory: dir, prediction: .autoMix)).mainResults.first { $0.text == word }, word)
            converter.updateLearningData(candidate)
            converter.stopComposition()
            for saves in [false, true] {
                if saves {
                    converter.commitUpdateLearningData()
                }
                let results = typeOneByOne(sentence)
                XCTAssertEqual(results.first?.text, expected, "saves \(saves)")
                lists.append(results.prefix(3).map(\.text))
                let again = HaniWordLearningLift.promotingExactLearned(typeOneByOne(reading), reading: reading).map(\.text)
                XCTAssertTrue(again.prefix(saves ? 2 : 1).contains(word), "saves \(saves) \(again.prefix(3))")
            }
            XCTAssertEqual(lists[0], lists[1], word)
        }
        HaniWordLearningLift.clearWithheld()
    }

    /// それだけで文が終わる形 (〜たら・でしょ・〜けりゃ・命令形) で覚えた字は、同じ読みを打ち直すと今までどおり 1 番目に来る
    func testLearnedSentenceFinalFormsStayFirst() throws {
        // 3 つ目は、何回目から 1 番目に来るか (遺せ は 残せ と辞書の値が離れている)
        for (reading, word, first) in [("おったら", "織ったら", 1), ("はなでしょ", "鼻でしょ", 1), ("あつけりゃ", "厚けりゃ", 1), ("ふきだせ", "噴き出せ", 1), ("ひっかけ", "引っ掻け", 1), ("のこせ", "遺せ", 2)] {
            let dir = try self.temporaryDirectory("HaniWordSentenceFinal")
            defer { try? FileManager.default.removeItem(at: dir) }
            HaniWordLearningLift.clearWithheld()
            let converter = KanaKanjiConverter.withDefaultDictionary()
            // 続けて選んだとき (直前に確定した語も数える道) も同じ
            for times in 1 ... 3 {
                let candidate = try XCTUnwrap(converter.requestCandidates(composing(reading), options: options(memory: dir)).mainResults.first { $0.text == word }, word)
                converter.updateLearningData(candidate)
                converter.stopComposition()
                let results = converter.requestCandidates(composing(reading), options: options(memory: dir)).mainResults
                converter.stopComposition()
                if times >= first {
                    XCTAssertEqual(HaniWordLearningLift.promotingExactLearned(results, reading: reading).first?.text, word, "\(times)")
                }
            }
        }
        HaniWordLearningLift.clearWithheld()
    }

    /// 前の版の「装飾英字変換」で選んで覚えた飾り文字の語は、同じ英字を打っても出ない。ふつうの英字を覚えた分は今までどおり出る
    func testLearnedDecoratedLettersAreNotOffered() throws {
        let dir = try self.temporaryDirectory("HaniWordDecorated")
        defer {
            try? FileManager.default.removeItem(at: dir)
        }
        func learned(_ word: String, _ ruby: String) -> Candidate {
            Candidate(
                text: word,
                value: -10,
                composingCount: .inputCount(ruby.count),
                lastMid: MIDData.一般.mid,
                data: [DicdataElement(word: word, ruby: ruby, cid: CIDData.固有名詞.cid, mid: MIDData.一般.mid, value: -10)]
            )
        }
        let converter = KanaKanjiConverter.withDefaultDictionary()
        for (word, ruby) in [("𝐤𝐪𝐱", "kqx"), ("𝕜𝕢𝕩", "kqx"), ("ℝ", "R"), ("KQX", "kqx")] {
            converter.updateLearningData(learned(word, ruby))
        }
        converter.stopComposition()
        var text = ComposingText()
        text.insertAtCursorPosition("kqx", inputStyle: .direct)
        let found = converter.requestCandidates(text, options: options(memory: dir)).mainResults.map(\.text)
        XCTAssertTrue(found.contains("KQX"), "\(found)")
        XCTAssertFalse(found.contains { $0.unicodeScalars.contains { (0x1D400 ... 0x1D7FF).contains($0.value) } }, "\(found)")
    }

    /// 全角の 1 字を覚えても、ほかの英単語の途中 (Kindle の ｄ・kernel の ｋ) には入らない。まとめて打っても 1 字ずつ打っても、保存の前も後も。
    /// その字だけを打ったときと、英単語の全体を覚えたときは、今までどおり覚えた字が先に出る
    func testLearnedLetterStaysOutOfOtherLatinWords() throws {
        for saved in [false, true] {
            let dir = try self.temporaryDirectory("HaniWordLatinRun")
            defer { try? FileManager.default.removeItem(at: dir) }
            let converter = KanaKanjiConverter.withDefaultDictionary()
            func list(_ keys: String, oneByOne: Bool) -> [String] {
                converter.stopComposition()
                var text = ComposingText(), found: [Candidate] = []
                for key in oneByOne ? keys.map(String.init) : [keys] {
                    text.insertAtCursorPosition(key, inputStyle: .direct)
                    found = converter.requestCandidates(text, options: options(memory: dir)).mainResults
                }
                return found.map(\.text)
            }
            func learn(_ word: String, _ ruby: String) {
                converter.updateLearningData(Candidate(
                    text: word, value: -10, composingCount: .surfaceCount(ruby.count), lastMid: MIDData.一般.mid,
                    data: [DicdataElement(word: word, ruby: ruby, cid: CIDData.固有名詞.cid, mid: MIDData.一般.mid, value: -10)]
                ))
                if saved { converter.stopComposition(); converter.commitUpdateLearningData() }
            }
            func hasFullWidth(_ text: String) -> Bool { text.unicodeScalars.contains { (0xFF21 ... 0xFF5A).contains($0.value) } }
            _ = list("か", oneByOne: false)
            for (word, ruby) in [("ｄ", "d"), ("ｋ", "k"), ("ｌ", "l"), ("ｘが", "xガ")] { learn(word, ruby) }
            for keys in ["Kindleを", "kernelの", "Linuxが", "kernel", "Kindleとkernel"] {
                for oneByOne in [false, true] {
                    let found = list(keys, oneByOne: oneByOne)
                    XCTAssertFalse(found.contains(where: hasFullWidth), "saved=\(saved) oneByOne=\(oneByOne) \(keys): \(found.prefix(8))")
                }
            }
            for oneByOne in [false, true] {
                XCTAssertEqual(list("k", oneByOne: oneByOne).first, "ｋ", "saved=\(saved)")
                XCTAssertEqual(list("xが", oneByOne: oneByOne).first, "ｘが", "saved=\(saved)")
            }
            // 続きを打ってから消して「k」に戻しても、覚えた字は残っている
            converter.stopComposition()
            var text = ComposingText(), tops: [String] = []
            for key in ["k", "e", "r"] {
                text.insertAtCursorPosition(key, inputStyle: .direct)
                tops.append(converter.requestCandidates(text, options: options(memory: dir)).mainResults.first?.text ?? "")
            }
            for _ in 0 ..< 2 {
                text.deleteBackwardFromCursorPosition(count: 1)
                tops.append(converter.requestCandidates(text, options: options(memory: dir)).mainResults.first?.text ?? "")
            }
            XCTAssertEqual(tops.last, "ｋ", "saved=\(saved) \(tops)")
            XCTAssertFalse(tops[1 ... 3].contains(where: hasFullWidth), "saved=\(saved) \(tops)")
            learn("Ｋｉｎｄｌｅ", "Kindle")
            for oneByOne in [false, true] {
                XCTAssertTrue(list("Kindleを", oneByOne: oneByOne).prefix(2).contains("Ｋｉｎｄｌｅを"), "saved=\(saved) \(list("Kindleを", oneByOne: oneByOne).prefix(4))")
            }
        }
    }

    /// HaniWord (iPad、学習の効きすぎの根の直し): Enter で 1 番目をそのまま確定したときの refreshLearningData は新しくは覚えない。
    /// 弱め (ライブ変換が自分で確定した頭の文節) で覚えた語の点は、ふつうで覚えた語の点より低い (どちらも辞書の値＋持ち上げまで)
    func testRefreshDoesNotLearnAndWeakLiftsLess() throws {
        let dir = try self.temporaryDirectory("HaniWordLearnStrength")
        defer { try? FileManager.default.removeItem(at: dir) }
        let converter = KanaKanjiConverter.withDefaultDictionary()
        let reading = "かがく"
        let katakana = "カガク"
        let before = converter.requestCandidates(composing(reading), options: options(memory: dir))
        let top = try XCTUnwrap(before.mainResults.first?.text)
        let target = try XCTUnwrap(before.mainResults.first { $0.text != top && $0.data.count == 1 && $0.data[0].ruby == katakana })
        converter.stopComposition()
        func learnedValue() -> PValue? {
            let result = converter.requestCandidates(self.composing(reading), options: self.options(memory: dir))
            converter.stopComposition()
            return result.mainResults.lazy.compactMap { $0.data.count == 1 && $0.data[0].metadata.contains(.isLearned) && $0.data[0].word == target.text ? $0.data[0].value() : nil }.first
        }
        converter.refreshLearningData(target)
        converter.stopComposition()
        XCTAssertNil(learnedValue(), "refresh で覚えた")

        converter.updateLearningData(target, strength: .weak)
        converter.stopComposition()
        let weak = try XCTUnwrap(learnedValue())
        converter.resetMemory()
        converter.updateLearningData(target, strength: .normal)
        converter.stopComposition()
        let normal = try XCTUnwrap(learnedValue())
        XCTAssertLessThan(weak, normal)
        let dictionaryValue = try XCTUnwrap(target.data.first?.value())
        XCTAssertLessThanOrEqual(Float(normal), Float(dictionaryValue) + HaniWordLearningLift.firstLift + 0.05)
    }

    /// 利用者が新しく作った語 (辞書に無い語の学習) にはユーザ辞書の印も付く。辞書の語を助詞でつないだ学習には付けない
    func testLearnedNewWordsAreMarkedAsUserDictionary() throws {
        let dir = try self.temporaryDirectory("HaniWordNewWords")
        defer { try? FileManager.default.removeItem(at: dir) }
        let converter = KanaKanjiConverter.withDefaultDictionary()
        _ = converter.requestCandidates(composing("くもねこどう"), options: options(memory: dir))

        let newWord = DicdataElement(word: "雲猫堂", ruby: "クモネコドウ", cid: CIDData.固有名詞.cid, mid: MIDData.一般.mid, value: -10)
        converter.updateLearningData(Candidate(text: newWord.word, value: -10, composingCount: .inputCount(6), lastMid: MIDData.一般.mid, data: [newWord]))
        converter.stopComposition()
        let newResult = converter.requestCandidates(composing("くもねこどう"), options: options(memory: dir))
        let learnedNew = try XCTUnwrap(newResult.mainResults.flatMap(\.data).first { $0.word == "雲猫堂" && $0.metadata.contains(.isLearned) })
        XCTAssertTrue(learnedNew.metadata.contains(.isFromUserDictionary))

        // 辞書の語を助詞でつないだ要素。「空を」は本体の辞書に 1 語で載っていて (つないだ要素にならない)、2 語の道が無いので、辞書に 1 語では無い「港を」(港 ＋ を) で見る。
        // 変換器が確定を覚えるときと同じ形 (頭の語の左の品詞・最後の語の右の品詞) で作る。右の品詞が名詞のままだと文末へのつながりの値が辞書の道と違ってしまう
        converter.stopComposition()
        let plain = converter.requestCandidates(composing("みなとを"), options: options(memory: dir))
        let parts = try XCTUnwrap(plain.mainResults.first { $0.text == "港を" && $0.data.count >= 2 }?.data)
        let head = try XCTUnwrap(parts.first)
        let tail = try XCTUnwrap(parts.last)
        converter.stopComposition()
        let composed = DicdataElement(word: "港を", ruby: "ミナトヲ", lcid: head.lcid, rcid: tail.rcid, mid: tail.mid, value: -10)
        converter.updateLearningData(Candidate(text: composed.word, value: -10, composingCount: .inputCount(4), lastMid: MIDData.一般.mid, data: [composed]))
        converter.stopComposition()
        let composedResult = converter.requestCandidates(composing("みなとを"), options: options(memory: dir))
        let learnedComposed = try XCTUnwrap(composedResult.mainResults.flatMap(\.data).first { $0.word == "港を" && $0.metadata.contains(.isLearned) })
        XCTAssertFalse(learnedComposed.metadata.contains(.isFromUserDictionary))
    }

    /// 実際の覚え方 (2 つの文節を 1 回で確定。変換器が語・文節の二つ組・全体を覚える) のあと、同じ読みの変換で、
    /// 確定した字の候補が一覧に残り、その語の並びに学習の印が付いている (学習の点を抑えても、印は同じ字の辞書の道に負けて消えない)
    func testLearnedMarkSurvivesForRealTwoClauseLearning() throws {
        let dir = try self.temporaryDirectory("HaniWordTwoClause")
        defer { try? FileManager.default.removeItem(at: dir) }
        let converter = KanaKanjiConverter.withDefaultDictionary()
        let before = converter.requestCandidates(composing("みなとをでる"), options: options(memory: dir))
        let chosen = try XCTUnwrap(before.mainResults.first { $0.text == "港を出る" })
        XCTAssertFalse(chosen.data.contains { $0.metadata.contains(.isLearned) })
        converter.updateLearningData(chosen)
        converter.stopComposition()
        let after = converter.requestCandidates(composing("みなとをでる"), options: options(memory: dir))
        let learned = try XCTUnwrap(after.mainResults.first { $0.text == "港を出る" })
        XCTAssertTrue(learned.data.contains { $0.metadata.contains(.isLearned) })
    }

    /// headRelax (既定は入): 入れても、一度に打った形と 1 字ずつ打ち足した形 (打つたびに変換) の 1 番目が食い違う読みの集合は、切のときと同じ。
    /// 入れると、短い動詞の言い切りが同じ読みの名詞の項目より上に出る
    func testHeadRelaxKeepsTypingModeAgreement() throws {
        let dir = try self.temporaryDirectory("HaniWordHeadRelax")
        defer { try? FileManager.default.removeItem(at: dir) }
        let saved = HaniWordShortInput.headRelax
        defer { HaniWordShortInput.headRelax = saved }
        let readings = ["ける", "こる", "へる", "ぬる", "かく", "たつ", "まつ", "うつよ", "ねるね", "かくね", "さくよ", "はる", "そら", "しろ", "つり", "あき", "ゆき", "はし",
                        "くもりだ", "みずをのむ", "はしのうえ", "そとはさむい", "みなとをでる"]
        func tops(relax: Bool) -> (whole: [String: String], mismatches: Set<String>) {
            HaniWordShortInput.headRelax = relax
            let converter = KanaKanjiConverter.withDefaultDictionary()
            var whole: [String: String] = [:]
            var mismatches: Set<String> = []
            for reading in readings {
                converter.stopComposition()
                let once = converter.requestCandidates(composing(reading), options: options(memory: dir)).mainResults.first?.text ?? ""
                converter.stopComposition()
                var growing = ComposingText()
                for character in reading {
                    growing.insertAtCursorPosition(String(character), inputStyle: .direct)
                    _ = converter.requestCandidates(growing, options: options(memory: dir))
                }
                let grown = converter.requestCandidates(growing, options: options(memory: dir)).mainResults.first?.text ?? ""
                whole[reading] = once
                if once != grown {
                    mismatches.insert(reading)
                }
            }
            converter.stopComposition()
            return (whole, mismatches)
        }
        let off = tops(relax: false)
        let on = tops(relax: true)
        XCTAssertEqual(on.mismatches, off.mismatches)
        XCTAssertEqual(on.whole["かく"], "書く")
        // 名詞が正しい短い読みは替えない
        for reading in ["はる", "そら", "しろ", "あき", "ゆき", "はし"] {
            XCTAssertEqual(on.whole[reading], off.whole[reading], reading)
        }
    }

    /// headRelax は文頭の値で比べるので、文の途中の変換 (呼ぶ側が haniwordAtSentenceStart を偽にした変換・左の語の品詞からつなぐ変換) では当てない
    func testHeadRelaxOnlyAtSentenceStart() throws {
        let dir = try self.temporaryDirectory("HaniWordHeadRelaxStart")
        defer { try? FileManager.default.removeItem(at: dir) }
        let saved = HaniWordShortInput.headRelax
        defer { HaniWordShortInput.headRelax = saved }
        func first(relax: Bool, sentenceStart: Bool, leftRcid: Int?) -> String {
            HaniWordShortInput.headRelax = relax
            let converter = KanaKanjiConverter.withDefaultDictionary()
            converter.haniwordAtSentenceStart = sentenceStart
            converter.updateLeftContext(rcid: leftRcid)
            defer { converter.stopComposition() }
            return converter.requestCandidates(composing("かく"), options: options(memory: dir)).mainResults.first?.text ?? ""
        }
        XCTAssertEqual(first(relax: true, sentenceStart: true, leftRcid: nil), "書く")
        XCTAssertEqual(first(relax: true, sentenceStart: false, leftRcid: nil), first(relax: false, sentenceStart: false, leftRcid: nil))
        let noun = CIDData.一般名詞.cid
        XCTAssertEqual(first(relax: true, sentenceStart: true, leftRcid: noun), first(relax: false, sentenceStart: true, leftRcid: noun))
    }
}
