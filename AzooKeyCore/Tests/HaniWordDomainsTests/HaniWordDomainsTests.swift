//
//  HaniWordDomainsTests.swift
//
//  HaniWord (iPad) の分野辞書・いつも読む追加辞書・方言とくだけた言葉の辞書 (Dictionaries/) を、iPad 版と同じ変換器の写しで引く試験。
//  キーボードの拡張と同じく、設定 → HaniWordDomainDictionaries.allIdentifiers・identifiers(off:) → KanaKanjiConverter.updateDomainDictionaries と渡す。
//  例の語は各辞書の表にあって azooKey の本体の辞書に無い語 (本体の辞書の語をつないでも作れず、ほかの辞書の表にも無いもの)。
//  速さとメモリを測る文は自作
//

import Foundation
import HaniWordDomains
import KanaKanjiConverterModuleWithDefaultDictionary
import XCTest

final class HaniWordDomainsTests: XCTestCase {
    static let expectedNames = ["architecture", "biology", "chemistry", "earth", "geography", "history", "it", "kokugo", "law", "math", "medicine", "religion", "seikei"]

    static let samples: [(domain: String, reading: String, word: String)] = [
        ("architecture", "かたもちばり", "片持梁"),
        ("biology", "はくげいるい", "歯鯨類"),
        ("chemistry", "はいざいいせいたい", "配座異性体"),
        ("earth", "かいいしんきろう", "下位蜃気楼"),
        ("geography", "ぶながだけ", "武奈ヶ岳"),
        ("history", "りょうのしゅうげ", "令集解"),
        ("it", "じっしんすう", "10進数"),
        ("kokugo", "あさぎぞら", "浅黄空"),
        ("law", "りゅうちてつづき", "領置手続"),
        ("math", "ぜろいんし", "零因子"),
        ("medicine", "かんてつしょう", "肝蛭症"),
        ("religion", "だいじっきょう", "大集経"),
        ("seikei", "あしどりひょう", "足取表"),
    ]

    static let expectedAlways = [
        "core_forms", "core_interjections", "core_ipad_words", "core_misreadings", "core_mozc", "core_mozcprefix", "core_mozcrenyou", "core_names", "core_phrases", "core_products", "core_rare_kanji",
        "core_reading_fixes", "core_roles", "core_words",
    ]

    /// いつも読む追加辞書の語 (感動詞・製品名・役割語の表は、かなやカタカナのままで本体の辞書だけでも出る語ばかりなので、例は置かない)
    static let alwaysSamples: [(dictionary: String, reading: String, word: String)] = [
        ("core_forms", "ほじくりだそ", "穿り出そ"),
        ("core_misreadings", "へきへき", "辟易"),
        ("core_names", "わらうせーるすまん", "笑ゥせぇるすまん"),
        ("core_phrases", "ほうほうのてい", "這う這うの体"),
        ("core_rare_kanji", "しょーろんぽー", "小龍包"),
        ("core_words", "ちりれんげ", "散蓮華"),
    ]
    static let dialectSample = (reading: "まちごう", word: "間違う")
    static let slangSample = (reading: "いやんもう", word: "嫌儲")

    /// 速さとメモリを測る、ふつうの文 (自作)
    static let plainSentences = [
        "きょうはあさからあめがふっている", "あしたのかいぎはごごさんじからです", "えきまでのみちをおしえてください",
        "このほんはとてもおもしろかった", "しゅくだいをおわらせてからねる", "らいしゅうのよていをかくにんする",
        "でんしゃがおくれているらしい", "ばんごはんになにをつくろうか", "あたらしいくつをかいにいきたい", "てがみをかいてぽすとにいれた",
    ]

    private func dictionaries() throws -> URL {
        guard let url = HaniWordDomainDictionaries.directoryURL,
              FileManager.default.fileExists(atPath: url.appendingPathComponent("domains.txt").path) else {
            throw XCTSkip("the domain dictionaries are not available (HANIWORD_DOMAIN_DICTIONARIES)")
        }
        return url
    }

    private func temporaryDirectory(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func options(memory: URL) -> ConvertRequestOptions {
        ConvertRequestOptions(
            N_best: 10,
            requireJapanesePrediction: .disabled,
            requireEnglishPrediction: .disabled,
            keyboardLanguage: .ja_JP,
            englishCandidateInRoman2KanaInput: true,
            fullWidthRomanCandidate: false,
            halfWidthKanaCandidate: false,
            learningType: .nothing,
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

    private func candidates(_ converter: KanaKanjiConverter, _ reading: String, memory: URL) -> [Candidate] {
        var composing = ComposingText()
        composing.insertAtCursorPosition(reading, inputStyle: .direct)
        let result = converter.requestCandidates(composing, options: options(memory: memory))
        converter.stopComposition()
        return result.mainResults + result.firstClauseResults
    }

    /// 候補の一覧の本体 (mainResults) だけ
    private func mainResults(_ converter: KanaKanjiConverter, _ reading: String, memory: URL) -> [Candidate] {
        var composing = ComposingText()
        composing.insertAtCursorPosition(reading, inputStyle: .direct)
        let result = converter.requestCandidates(composing, options: options(memory: memory))
        converter.stopComposition()
        return result.mainResults
    }

    private func appears(_ converter: KanaKanjiConverter, _ reading: String, _ word: String, memory: URL) -> Bool {
        self.candidates(converter, reading, memory: memory).contains { $0.text == word }
    }

    /// キーボードの拡張と同じ渡し方 (InputManager.applyDomainDictionarySetting)
    private func apply(_ converter: KanaKanjiConverter, directory: URL, off: [String] = [], dialects: [String] = [], internetSlang: Bool = false) {
        converter.updateDomainDictionaries(
            directoryURL: directory,
            identifiers: HaniWordDomainDictionaries.allIdentifiers(off: off, dialects: dialects, internetSlang: internetSlang),
            readingCorrectionIdentifiers: HaniWordDomainDictionaries.readingCorrectionIdentifiers(),
            rareSpellingIdentifiers: HaniWordDomainDictionaries.rareSpellingIdentifiers()
        )
    }

    /// 調べ: かな 2 字の読みを、キーボードと同じ辞書の組 (いつも読む追加辞書・既定の設定) で直接の入力として変換し、
    /// 読みがそのまま合う 1 番目の候補が記号 (○ など) になる読みを数える (AI なし)
    func testShortReadingsWhoseFirstIsSymbol() throws {
        let dir = try self.dictionaries()
        let memory = try self.temporaryDirectory("HaniWordShort")
        defer { try? FileManager.default.removeItem(at: memory) }
        let converter = KanaKanjiConverter.withDefaultDictionary()
        converter.updateSuppressedReadings(HaniWordDomainDictionaries.suppressedReadings)
        converter.updateValueOverrides(HaniWordDomainDictionaries.valueOverrides)
        self.apply(converter, directory: dir)
        var options = self.options(memory: memory)
        options.requireJapanesePrediction = .autoMix
        options.requireEnglishPrediction = .autoMix
        options.specialCandidateProviders = [.calendar, .commaSeparatedNumber, .emailAddress, .timeExpression, .unicode, .version]
        let kana = Array("あいうえおかきくけこさしすせそたちつてとなにぬねのはひふへほまみむめもやゆよらりるれろわをん")
        let isSymbol = { (text: String) in
            !text.isEmpty && text.unicodeScalars.allSatisfy { c in
                switch c.properties.generalCategory {
                case .otherSymbol, .mathSymbol, .otherPunctuation, .dashPunctuation, .modifierSymbol, .currencySymbol: return true
                default: return false
                }
            }
        }
        var hits: [String] = []
        var anyInTop5 = 0
        for a in kana {
            for b in kana {
                let reading = String([a, b])
                var composing = ComposingText()
                composing.insertAtCursorPosition(reading, inputStyle: .direct)
                let results = converter.requestCandidates(composing, options: options).mainResults
                converter.stopComposition()
                let katakana = String(String.UnicodeScalarView(reading.unicodeScalars.map { (0x3041 ... 0x3096).contains($0.value) ? Unicode.Scalar($0.value + 0x60)! : $0 }))
                let exact = results.filter { $0.data.map(\.ruby).joined() == katakana }
                if let first = exact.first, isSymbol(first.text) {
                    hits.append("\(reading)→\(first.text) (\(exact.prefix(4).map(\.text).joined(separator: " ")))")
                }
                if exact.prefix(5).contains(where: { isSymbol($0.text) }) {
                    anyInTop5 += 1
                }
                if reading == "まる" {
                    print("HANIWORD_SHORT まる main=\(results.prefix(6).map(\.text)) exact=\(exact.prefix(6).map(\.text))")
                }
            }
        }
        print("HANIWORD_SHORT readings=\(kana.count * kana.count) symbol_first=\(hits.count) symbol_in_top5=\(anyInTop5)")
        for line in hits {
            print("HANIWORD_SHORT_HIT \(line)")
        }
    }

    /// 入っている分野は 11 (Windows 版 0.1.2 の土台と同じ)、どの分野にも辞書のファイルがある
    func testPublishedDomainsAndFiles() throws {
        let dir = try self.dictionaries()
        XCTAssertEqual(HaniWordDomainDictionaries.publishedNames, Self.expectedNames)
        XCTAssertEqual(Set(Self.samples.map(\.domain)), Set(Self.expectedNames))
        for name in Self.expectedNames {
            for suffix in [".louds", ".loudschars2", "0.loudstxt3"] {
                XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("domain_\(name)\(suffix)").path), "domain_\(name)\(suffix)")
            }
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("LICENSE.txt").path))
        XCTAssertEqual(HaniWordDomainDictionaries.alwaysNames, Self.expectedAlways)
        XCTAssertEqual(HaniWordDomainDictionaries.dialectNames, ["kansai"])
        XCTAssertEqual(HaniWordDomainDictionaries.slangNames, ["internet"])
        for identifier in Self.expectedAlways.map({ "domain_" + $0 }) + ["domain_dialect_kansai", "domain_slang_internet"] {
            for suffix in [".louds", ".loudschars2", "0.loudstxt3"] {
                XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("\(identifier)\(suffix)").path), "\(identifier)\(suffix)")
            }
        }
        for license in ["LICENSE_extra.txt", "LICENSE_dialect.txt", "LICENSE_slang.txt", "reading_suppress.tsv", "value_adjustments.tsv"] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent(license).path), license)
        }
    }

    /// 設定のオフの一覧から、引く分野辞書の名前を作る (入っている分野は既定でオン。Windows 版の domains_off と同じ)
    func testIdentifiersFollowTheOffList() {
        let names = Self.expectedNames
        XCTAssertEqual(HaniWordDomainDictionaries.identifiers(off: [], published: names), names.map { "domain_" + $0 })
        XCTAssertEqual(
            HaniWordDomainDictionaries.identifiers(off: ["law", "math", "unknown"], published: names),
            names.filter { $0 != "law" && $0 != "math" }.map { "domain_" + $0 }
        )
        XCTAssertEqual(HaniWordDomainDictionaries.identifiers(off: names, published: names), [])
        XCTAssertEqual(HaniWordDomainDictionaries.publishedNames("# 説明\nlaw\n\nLaw\nlaw\n../x\n math \n"), ["law", "math"])

        // 全部の並び: いつも読む追加辞書 + オンの分野 + 選んだ方言 + オンのくだけた言葉 (Windows 版の setup_domain_dictionaries と同じ)
        let always = ["core_forms", "core_misreadings"]
        func all(off: [String], dialects: [String], slang: Bool) -> [String] {
            HaniWordDomainDictionaries.allIdentifiers(
                off: off, dialects: dialects, internetSlang: slang,
                always: always, published: ["law", "math"], dialectNames: ["kansai"], slangNames: ["internet"]
            )
        }
        XCTAssertEqual(all(off: [], dialects: [], slang: false), ["domain_core_forms", "domain_core_misreadings", "domain_law", "domain_math"])
        XCTAssertEqual(all(off: ["law", "math"], dialects: [], slang: false), ["domain_core_forms", "domain_core_misreadings"])
        XCTAssertEqual(
            all(off: ["math"], dialects: ["kansai", "unknown"], slang: true),
            ["domain_core_forms", "domain_core_misreadings", "domain_law", "domain_dialect_kansai", "domain_slang_internet"]
        )
        XCTAssertEqual(HaniWordDomainDictionaries.readingCorrectionIdentifiers(always: always), ["domain_core_misreadings"])
        XCTAssertEqual(HaniWordDomainDictionaries.rareSpellingIdentifiers(always: always), [])
        XCTAssertEqual(HaniWordDomainDictionaries.rareSpellingIdentifiers(always: Self.expectedAlways), ["domain_core_rare_kanji"])
        // 値の上書きの表の読み方 (ひらがなの読みはカタカナに、範囲の外・数でない値は外す)
        XCTAssertEqual(
            HaniWordDomainDictionaries.parseValueOverrides("# 説明\nくつわ\t轡\t-14.5\nカタ\t型\t-3\nたか\t高\t5\nやす\t安\tx\n"),
            ["クツワ\t轡": -14.5, "カタ\t型": -3]
        )
    }

    /// Mozc でよく使う語の表 (core_mozc・core_mozcprefix・core_mozcrenyou) の語は、本体の辞書では 1 語で出ず (語を組み合わせた形だけ)、表を読むと 1 語で出る
    func testMozcWordsAppearAsOneWord() throws {
        let dir = try self.dictionaries()
        let memory = try self.temporaryDirectory("HaniWordMozc")
        defer { try? FileManager.default.removeItem(at: memory) }
        let converter = KanaKanjiConverter.withDefaultDictionary()
        let samples = [("しようばん", "試用版"), ("かくきかく", "各規格"), ("のばしぼう", "伸ばし棒")]
        let oneWord = { (reading: String, word: String) in
            self.candidates(converter, reading, memory: memory).contains { $0.text == word && $0.data.count == 1 }
        }
        for (reading, word) in samples {
            XCTAssertFalse(oneWord(reading, word), "本体の辞書だけで 1 語で出る: \(word)")
        }
        self.apply(converter, directory: dir, off: Self.expectedNames)
        for (reading, word) in samples {
            XCTAssertTrue(oneWord(reading, word), "Mozc の表の語が 1 語で出ない: \(word)")
        }
    }

    /// いつも読む追加辞書の語は、設定によらず (分野を全部オフにしても) 候補に出る。
    /// 読み間違いの本来の形の辞書の語には isReadingCorrection、常用外の字の表記の辞書の語には isRareSpelling の印が付く (Windows 版と同じ)
    func testAlwaysDictionaryWordsAppearWithAnySetting() throws {
        let dir = try self.dictionaries()
        let memory = try self.temporaryDirectory("HaniWordAlways")
        defer { try? FileManager.default.removeItem(at: memory) }
        let converter = KanaKanjiConverter.withDefaultDictionary()
        for s in Self.alwaysSamples {
            XCTAssertFalse(self.appears(converter, s.reading, s.word, memory: memory), "本体の辞書だけで出る: \(s.word)")
        }
        for off in [[], Self.expectedNames] {
            self.apply(converter, directory: dir, off: off)
            for s in Self.alwaysSamples {
                XCTAssertTrue(self.appears(converter, s.reading, s.word, memory: memory), "\(s.dictionary) の語が出ない: \(s.word) (オフの分野 \(off.count))")
            }
        }
        func metadata(_ reading: String, _ word: String) -> DicdataElementMetadata? {
            self.candidates(converter, reading, memory: memory).first(where: { $0.text == word && $0.data.count == 1 })?.data[0].metadata
        }
        XCTAssertEqual(metadata("へきへき", "辟易")?.contains(.isReadingCorrection), true)
        XCTAssertEqual(metadata("しょーろんぽー", "小龍包")?.contains(.isRareSpelling), true)
        let plain = try XCTUnwrap(metadata("ちりれんげ", "散蓮華"))
        XCTAssertFalse(plain.contains(.isReadingCorrection))
        XCTAssertFalse(plain.contains(.isRareSpelling))
    }

    /// 本体の辞書の、読みと表記が合わない語 (main_reading_fixes.tsv の今の読みの組。Windows 版の reading_suppress.tsv にも入っている) は、
    /// その読みで打っても 1 番に出ない (候補の一覧では、その組を含まない候補の後ろ)。正しい読みの語は、いつも読む追加辞書 (本体の辞書に無い 6 語) か
    /// 本体の辞書 (値を上書きした 轡、もとから値の高い 雀魂) から出る
    func testMisreadMainDictionaryWordsAreNotFirst() throws {
        let dir = try self.dictionaries()
        let memory = try self.temporaryDirectory("HaniWordSuppress")
        defer { try? FileManager.default.removeItem(at: memory) }
        let table = HaniWordDomainDictionaries.suppressedReadings
        XCTAssertGreaterThanOrEqual(table.count, 82)
        // 表の元 (main_reading_fixes.tsv。辞書の置き場の 1 つ上。Linux の試験でだけ読める)
        let fixesURL = dir.deletingLastPathComponent().appendingPathComponent("main_reading_fixes.tsv")
        var fixes: [(word: String, ruby: String, fixed: String, weighted: Bool)] = []
        if let text = try? String(contentsOf: fixesURL, encoding: .utf8) {
            for line in text.split(whereSeparator: \.isNewline) where !line.hasPrefix("#") {
                let c = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
                if c.count >= 6 {
                    fixes.append((c[0], c[1], c[2], !c[3].isEmpty))
                }
            }
            XCTAssertEqual(fixes.count, 56)
            XCTAssertEqual(fixes.filter(\.weighted).count, 8)
            for fix in fixes {
                XCTAssertEqual(table[fix.word + "\t" + fix.ruby], false, "reading_suppress.tsv に無い: \(fix.word)/\(fix.ruby)")
            }
        }
        let converter = KanaKanjiConverter.withDefaultDictionary()
        func hiragana(_ katakana: String) -> String {
            String(String.UnicodeScalarView(katakana.unicodeScalars.map { (0x30A1 ... 0x30F6).contains($0.value) ? Unicode.Scalar($0.value - 0x60)! : $0 }))
        }
        let named = [("まるさ", "査"), ("ぱく", "楊"), ("ほうせんか", "鳳仙"), ("きづける", "築ける")]
        for (reading, _) in named + [("くつわ", "轡")] {
            print("HANIWORD_SUPPRESS before \(reading): first=\(self.candidates(converter, reading, memory: memory).first?.text ?? "-")")
        }
        self.apply(converter, directory: dir)
        converter.updateSuppressedReadings(table)
        // 本体の辞書にあって値が低い正しい読みの語は、値を上書きする (くつわ → 轡。Windows 版の value_adjustments.tsv)
        XCTAssertEqual(HaniWordDomainDictionaries.valueOverrides["クツワ\t轡"], -14.5)
        converter.updateValueOverrides(HaniWordDomainDictionaries.valueOverrides)
        let kutsuwa = self.mainResults(converter, "くつわ", memory: memory)
        print("HANIWORD_SUPPRESS after くつわ: first=\(kutsuwa.first?.text ?? "-")")
        XCTAssertEqual(kutsuwa.first?.text, "轡", "くつわ の 1 番")
        for (reading, word) in named {
            let list = self.mainResults(converter, reading, memory: memory)
            XCTAssertNotEqual(list.first?.text, word, "\(reading) の 1 番が \(word)")
            // 表の組を含む候補は、含まない候補の後ろにだけある。同じ字の候補が正しい読みで一覧にあるとき (鳳仙/ホウセン の 鳳仙) は、
            // 一覧は字で重なりを除くので、表の組の 鳳仙/ホウセンカ は一覧に出ない
            let index = list.firstIndex { DicdataStore.hasSuppressedReading($0.data, table: table) }
            if let index {
                XCTAssertTrue(list[index...].allSatisfy { DicdataStore.hasSuppressedReading($0.data, table: table) }, "\(word) が後ろに回っていない")
            }
            print("HANIWORD_SUPPRESS after \(reading): first=\(list.first?.text ?? "-") first_suppressed=\(index.map { "\($0) \(list[$0].text)" } ?? "none")/\(list.count)")
        }
        // きづける で 気付ける が出る (築ける/キヅケル が 気付ける より前に出ていた)
        let kizukeru = self.mainResults(converter, "きづける", memory: memory)
        XCTAssertTrue(kizukeru.contains { $0.text == "気付ける" }, "きづける で 気付ける が出ない")
        XCTAssertNotEqual(kizukeru.first?.text, "築ける")
        print("HANIWORD_SUPPRESS kizukeru first=\(kizukeru.first?.text ?? "-") position_of_気付ける=\(kizukeru.firstIndex { $0.text == "気付ける" }.map(String.init) ?? "none")")
        // 表のどの組も、その読みで打ったときの 1 番に入らない
        for fix in fixes {
            let first = self.mainResults(converter, hiragana(fix.ruby), memory: memory).first
            XCTAssertFalse(first.map { DicdataStore.hasSuppressedReading($0.data, table: table) } ?? false, "\(fix.word)/\(fix.ruby) が 1 番の候補に入る: \(first?.text ?? "")")
        }
        // 正しい読みで足した 5 語
        for fix in fixes where fix.weighted {
            XCTAssertTrue(self.appears(converter, hiragana(fix.fixed), fix.word, memory: memory), "\(fix.word)/\(fix.fixed) が出ない")
        }
        for (reading, word) in [("じょうきゅうのらん", "承久の乱"), ("しゅうじ", "州治"), ("じゃんたま", "雀魂"), ("ぎょうぶきょう", "刑部卿")] {
            XCTAssertTrue(self.appears(converter, reading, word, memory: memory), word)
        }
    }

    /// 短い入力の文頭の下限 (HaniWordShortInput.headRelax、既定は切) を入れても、変換に出さない語と読みの組 (本体の辞書の読み違いの項目) は 1 番に上がらない
    func testHeadRelaxDoesNotPromoteSuppressedReadings() throws {
        let dir = try self.dictionaries()
        let memory = try self.temporaryDirectory("HaniWordSuppressHeadRelax")
        defer { try? FileManager.default.removeItem(at: memory) }
        let saved = HaniWordShortInput.headRelax
        defer { HaniWordShortInput.headRelax = saved }
        HaniWordShortInput.headRelax = true
        let table = HaniWordDomainDictionaries.suppressedReadings
        let converter = KanaKanjiConverter.withDefaultDictionary()
        self.apply(converter, directory: dir)
        converter.updateSuppressedReadings(table)
        converter.updateValueOverrides(HaniWordDomainDictionaries.valueOverrides)
        for kana in ["たく", "めんどいい"] {
            let first = self.mainResults(converter, kana, memory: memory).first
            XCTAssertFalse(first.map { DicdataStore.hasSuppressedReading($0.data, table: table) } ?? false, "\(kana) の 1 番に表の組が入る: \(first?.text ?? "")")
        }
    }

    /// 良い・善い・好い の読み いい から機械で作られた活用 (良く/イク・良かっ/イカッ など) は、表で後ろへ回り 1 番に出ない
    func testMachineMadeIiInflectionsAreNotFirst() throws {
        let dir = try self.dictionaries()
        let memory = try self.temporaryDirectory("HaniWordSuppressIi")
        defer { try? FileManager.default.removeItem(at: memory) }
        let table = HaniWordDomainDictionaries.suppressedReadings
        XCTAssertEqual(table["良く\tイク"], false)
        XCTAssertEqual(table["良かっ\tイカッ"], false)
        // 良・善・好・宜 の前に字がある形は入れない (読み全体とぶつかる語が無く、抑えると切れ切れの候補しか残らない)
        XCTAssertNil(table["カッコ良く\tカッコイク"])
        let converter = KanaKanjiConverter.withDefaultDictionary()
        self.apply(converter, directory: dir)
        converter.updateSuppressedReadings(table)
        converter.updateValueOverrides(HaniWordDomainDictionaries.valueOverrides)
        for kana in ["いく", "いかった", "いければ"] {
            let first = self.mainResults(converter, kana, memory: memory).first
            XCTAssertFalse(first.map { DicdataStore.hasSuppressedReading($0.data, table: table) } ?? false, "\(kana) の 1 番に表の組が入る: \(first?.text ?? "")")
        }
    }

    /// 方言 (関西) とネットスラングの辞書は、設定で選んだときだけ引く (初期値はどちらも使わない。Windows 版と同じ)。替えたらすぐ効く
    func testDialectAndSlangOnlyWhenChosen() throws {
        let dir = try self.dictionaries()
        let memory = try self.temporaryDirectory("HaniWordDialect")
        defer { try? FileManager.default.removeItem(at: memory) }
        let converter = KanaKanjiConverter.withDefaultDictionary()
        let (d, s) = (Self.dialectSample, Self.slangSample)
        func check(_ dialect: Bool, _ slang: Bool, _ label: String) {
            XCTAssertEqual(self.appears(converter, d.reading, d.word, memory: memory), dialect, "方言の語 \(label)")
            XCTAssertEqual(self.appears(converter, s.reading, s.word, memory: memory), slang, "ネットスラングの語 \(label)")
        }
        check(false, false, "辞書なし")
        self.apply(converter, directory: dir)
        check(false, false, "初期値")
        self.apply(converter, directory: dir, dialects: ["kansai"])
        check(true, false, "関西だけ")
        self.apply(converter, directory: dir, internetSlang: true)
        check(false, true, "ネットスラングだけ")
        self.apply(converter, directory: dir, dialects: ["kansai"], internetSlang: true)
        check(true, true, "両方")
        self.apply(converter, directory: dir)
        check(false, false, "初期値に戻す")
    }

    /// どの分野の語も、その分野がオンのときだけ候補に出る (1 分野だけオフにすると、その分野の語だけ出なくなる)
    func testEachDomainWordAppearsOnlyWhileItsDomainIsOn() throws {
        let dir = try self.dictionaries()
        let memory = try self.temporaryDirectory("HaniWordDomains")
        defer { try? FileManager.default.removeItem(at: memory) }
        let converter = KanaKanjiConverter.withDefaultDictionary()

        for s in Self.samples {
            XCTAssertFalse(self.appears(converter, s.reading, s.word, memory: memory), "本体の辞書だけで出る: \(s.word)")
        }
        converter.updateDomainDictionaries(directoryURL: dir, identifiers: HaniWordDomainDictionaries.identifiers(off: []))
        XCTAssertEqual(converter.domainDictionaryIdentifiers.count, Self.expectedNames.count)
        for s in Self.samples {
            XCTAssertTrue(self.appears(converter, s.reading, s.word, memory: memory), "分野 \(s.domain) がオンなのに出ない: \(s.word)")
        }
        for (i, s) in Self.samples.enumerated() {
            converter.updateDomainDictionaries(directoryURL: dir, identifiers: HaniWordDomainDictionaries.identifiers(off: [s.domain]))
            XCTAssertFalse(self.appears(converter, s.reading, s.word, memory: memory), "分野 \(s.domain) をオフにしても出る: \(s.word)")
            let other = Self.samples[(i + 1) % Self.samples.count]
            XCTAssertTrue(self.appears(converter, other.reading, other.word, memory: memory), "分野 \(s.domain) だけオフにしたら \(other.word) も出ない")
        }
        converter.updateDomainDictionaries(directoryURL: dir, identifiers: HaniWordDomainDictionaries.identifiers(off: Self.expectedNames))
        for s in Self.samples {
            XCTAssertFalse(self.appears(converter, s.reading, s.word, memory: memory), "全部オフでも出る: \(s.word)")
        }
    }

    /// 国語の分野辞書 (Windows 版 d591351 の kokugo.tsv から書き出し): 修辞の用語が出る。
    /// 同じ読みのふつうの語が本体の辞書にある語 (Windows 版で優遇しない語) の読みや、それを含む自作の文では、国語をオンにしても 1 番が替わらない
    /// (Windows 版の本体の辞書と iPad 版の本体の辞書は版が違うので、iPad 版の辞書で確かめる)
    func testKokugoWordsAppearWithoutChangingCommonReadings() throws {
        let dir = try self.dictionaries()
        let memory = try self.temporaryDirectory("HaniWordDomainsKokugo")
        defer { try? FileManager.default.removeItem(at: memory) }
        let converter = KanaKanjiConverter.withDefaultDictionary()

        self.apply(converter, directory: dir, off: ["kokugo"])
        XCTAssertFalse(self.appears(converter, "かつゆ", "活喩", memory: memory), "国語がオフでも出る: 活喩")
        let commonReadings = ["わか", "わし", "かんしょう", "はいかいし", "ほんかどり", "やまのい", "びょうく", "だんだら", "きょうかく", "ぐさい",
                              "はいたいし", "たんぱい", "くまたがり", "かつゆ",
                              "わかをよむ", "えいがをかんしょうする", "やまのいえにいく"]
        var offTop: [String: String] = [:]
        for reading in commonReadings {
            offTop[reading] = self.mainResults(converter, reading, memory: memory).first?.text
        }
        self.apply(converter, directory: dir)
        XCTAssertTrue(self.appears(converter, "かつゆ", "活喩", memory: memory), "国語がオンなのに出ない: 活喩")
        for reading in commonReadings {
            let onTop = self.mainResults(converter, reading, memory: memory).first?.text
            print("HANIWORD_KOKUGO \(reading) off=\(offTop[reading] ?? "-") on=\(onTop ?? "-")")
            XCTAssertEqual(onTop, offTop[reading], "国語をオンにしたら 1 番が替わった: \(reading)")
        }
    }

    /// 政治・経済の分野辞書 (Windows 版 d28b0f3 の seikei.tsv から書き出し、値の決まりを iPad 版の本体の辞書で当て直した物): 用語が出る。
    /// 同じ読みの別の語が本体の辞書にある語の読みでは、政治・経済をオンにしても 1 番が替わらない
    func testSeikeiWordsAppearWithoutChangingCommonReadings() throws {
        let dir = try self.dictionaries()
        let memory = try self.temporaryDirectory("HaniWordDomainsSeikei")
        defer { try? FileManager.default.removeItem(at: memory) }
        let converter = KanaKanjiConverter.withDefaultDictionary()

        self.apply(converter, directory: dir, off: ["seikei"])
        XCTAssertFalse(self.appears(converter, "あしどりひょう", "足取表", memory: memory), "政治・経済がオフでも出る: 足取表")
        let commonReadings = ["あいでぃーえー", "あいおーえむ", "ゔぃすた", "おたん", "きょうめ", "かりかぶ", "どうぜい", "よじつ"]
        var offTop: [String: String] = [:]
        for reading in commonReadings {
            offTop[reading] = self.mainResults(converter, reading, memory: memory).first?.text
        }
        self.apply(converter, directory: dir)
        XCTAssertTrue(self.appears(converter, "あしどりひょう", "足取表", memory: memory), "政治・経済がオンなのに出ない: 足取表")
        for reading in commonReadings {
            let onTop = self.mainResults(converter, reading, memory: memory).first?.text
            print("HANIWORD_SEIKEI \(reading) off=\(offTop[reading] ?? "-") on=\(onTop ?? "-")")
            XCTAssertEqual(onTop, offTop[reading], "政治・経済をオンにしたら 1 番が替わった: \(reading)")
        }
    }

    /// 分野辞書の語は、打った読みがその語の読みの 7 割以上のときだけ予測に出る (キーボードと同じ絞り方)。読みがちょうど合う変換には出る
    func testFieldWordsInPredictionsNeedMostOfTheReading() throws {
        let dir = try self.dictionaries()
        let memory = try self.temporaryDirectory("HaniWordDomainsPredictionRatio")
        defer { try? FileManager.default.removeItem(at: memory) }
        let converter = KanaKanjiConverter.withDefaultDictionary()
        self.apply(converter, directory: dir)
        converter.updateDomainPredictionRestriction(domains: HaniWordDomainDictionaries.predictionRestrictedIdentifiers,
                                                    minimumRatio: HaniWordDomainDictionaries.predictionMinimumRatio)
        var options = self.options(memory: memory)
        options.requireJapanesePrediction = .autoMix
        func top(_ reading: String) -> [String] {
            var composing = ComposingText()
            composing.insertAtCursorPosition(reading, inputStyle: .direct)
            let result = converter.requestCandidates(composing, options: options).mainResults.prefix(10).map(\.text)
            converter.stopComposition()
            return Array(result)
        }
        XCTAssertFalse(top("りょうの").contains("令集解"))
        XCTAssertTrue(top("りょうのしゅう").contains("令集解"))
        XCTAssertTrue(top("りょうのしゅうげ").contains("令集解"))
        XCTAssertTrue(HaniWordDomainDictionaries.predictionRestrictedIdentifiers.contains("domain_history"))
        XCTAssertFalse(HaniWordDomainDictionaries.predictionRestrictedIdentifiers.contains { $0.hasPrefix("domain_core_") })
    }

    /// 調べ: 分野辞書の語が予測 (読みの続きを補う候補) にどれだけ出るかと、予測を絞る形 (A: 分野の語は予測に出さない、B: 打った読みが語の読みの 7 割以上のときだけ)
    /// で何が替わるか。読みは、清音のかな 2 字の組の全部と、その 2 字で分野の語が予測に出た読みの頭 3 字。分野の語の読みの 5 割・7 割を打ったときに、その語が出るかも見る。
    /// 分野の語かどうかは、A で消える予測かで見る。記録は HANIWORD_DOMAIN_PREDICTION の行 (数だけ)
    func testDomainWordsInPredictions() throws {
        let dir = try self.dictionaries()
        let memory = try self.temporaryDirectory("HaniWordDomainsPrediction")
        defer { try? FileManager.default.removeItem(at: memory) }
        let converter = KanaKanjiConverter.withDefaultDictionary()
        converter.updateValueOverrides(HaniWordDomainDictionaries.valueOverrides)
        self.apply(converter, directory: dir)
        var options = self.options(memory: memory)
        options.requireJapanesePrediction = .autoMix
        options.requireEnglishPrediction = .autoMix
        let field = Set(HaniWordDomainDictionaries.publishedNames.map { "domain_" + $0 })
        let modes: [(name: String, domains: Set<String>, ratio: Double?)] = [("now", [], nil), ("A", field, nil), ("B", field, 0.7)]
        func hiragana(_ text: String) -> String {
            String(String.UnicodeScalarView(text.unicodeScalars.map { (0x30A1 ... 0x30F6).contains($0.value) ? Unicode.Scalar($0.value - 0x60)! : $0 }))
        }
        func results(_ reading: String, _ mode: Int) -> [Candidate] {
            converter.updateDomainPredictionRestriction(domains: modes[mode].domains, minimumRatio: modes[mode].ratio)
            var composing = ComposingText()
            composing.insertAtCursorPosition(reading, inputStyle: .direct)
            let result = converter.requestCandidates(composing, options: options).mainResults
            converter.stopComposition()
            return result
        }
        func key(_ c: Candidate) -> String {
            c.text + "\t" + hiragana(c.data.map(\.ruby).joined())
        }
        func isPrediction(_ c: Candidate, _ reading: String) -> Bool {
            c.data.map(\.ruby).joined().count > reading.count
        }
        struct Tally {
            var readings = 0, withDomainTop5 = 0, domainTop10 = 0, ordinaryTop10 = 0
        }
        func tally(_ readings: [String], collect: ((String, [Candidate]) -> Void)? = nil) -> [Tally] {
            var tallies = Array(repeating: Tally(), count: modes.count)
            for reading in readings {
                let lists = (0 ..< modes.count).map { results(reading, $0) }
                let domainKeys = Set(lists[0].filter { isPrediction($0, reading) }.map(key)).subtracting(Set(lists[1].map(key)))
                collect?(reading, lists[0].filter { domainKeys.contains(key($0)) })
                for (m, list) in lists.enumerated() {
                    tallies[m].readings += 1
                    if list.prefix(5).contains(where: { domainKeys.contains(key($0)) }) {
                        tallies[m].withDomainTop5 += 1
                    }
                    tallies[m].domainTop10 += list.prefix(10).filter { domainKeys.contains(key($0)) }.count
                    tallies[m].ordinaryTop10 += list.prefix(10).filter { isPrediction($0, reading) && !domainKeys.contains(key($0)) }.count
                }
            }
            return tallies
        }
        let kana = Array("あいうえおかきくけこさしすせそたちつてとなにぬねのはひふへほまみむめもやゆよらりるれろわをん")
        let two = kana.flatMap { a in kana.map { b in String([a, b]) } }
        var domainWords: [String: String] = [:]
        let tallies2 = tally(two) { _, found in
            for c in found.prefix(10) {
                domainWords[key(c)] = hiragana(c.data.map(\.ruby).joined())
            }
        }
        let three = Array(Set(domainWords.values.filter { $0.count >= 3 }.map { String($0.prefix(3)) })).sorted().prefix(400)
        let tallies3 = tally(Array(three))
        for (label, tallies) in [("two", tallies2), ("three", tallies3)] {
            for (m, t) in tallies.enumerated() {
                print("HANIWORD_DOMAIN_PREDICTION \(label) mode=\(modes[m].name) readings=\(t.readings) withDomainTop5=\(t.withDomainTop5) domainTop10=\(t.domainTop10) ordinaryTop10=\(t.ordinaryTop10)")
            }
        }
        // 分野の語の読みの 5 割・7 割を打ったとき、その語が 10 番までに出るか
        let words = domainWords.keys.sorted().filter { domainWords[$0]!.count >= 5 }.prefix(300)
        for share in [0.5, 0.7] {
            var shown = Array(repeating: 0, count: modes.count)
            for word in words {
                let reading = domainWords[word]!
                let typed = String(reading.prefix(Int((Double(reading.count) * share).rounded(.up))))
                for m in 0 ..< modes.count where results(typed, m).prefix(10).contains(where: { key($0) == word }) {
                    shown[m] += 1
                }
            }
            print("HANIWORD_DOMAIN_PREDICTION complete share=\(share) words=\(words.count) now=\(shown[0]) A=\(shown[1]) B=\(shown[2])")
        }
        converter.updateDomainPredictionRestriction(domains: [], minimumRatio: nil)
    }

    /// 設定を替えると読み直す: オフにした分野の持ち物は捨て、オンに戻したときにファイルから読む
    /// (分野辞書の写しで、オフの間にファイルを消してからオンにすると出ない。書き戻してオフ・オンすると出る)
    func testChangingTheSettingReadsTheDictionariesAgain() throws {
        let source = try self.dictionaries()
        let copy = try self.temporaryDirectory("HaniWordDomainsCopy")
        let memory = try self.temporaryDirectory("HaniWordDomainsMemory")
        defer {
            try? FileManager.default.removeItem(at: copy)
            try? FileManager.default.removeItem(at: memory)
        }
        let files = try FileManager.default.contentsOfDirectory(atPath: source.path).filter { $0.hasPrefix("domain_math") }
        func restore() throws {
            for file in files {
                try FileManager.default.copyItem(at: source.appendingPathComponent(file), to: copy.appendingPathComponent(file))
            }
        }
        try restore()
        let (reading, word) = ("ぜろいんし", "零因子")
        let converter = KanaKanjiConverter.withDefaultDictionary()

        converter.updateDomainDictionaries(directoryURL: copy, identifiers: HaniWordDomainDictionaries.identifiers(off: [], published: ["math"]))
        XCTAssertTrue(self.appears(converter, reading, word, memory: memory))
        converter.updateDomainDictionaries(directoryURL: copy, identifiers: HaniWordDomainDictionaries.identifiers(off: ["math"], published: ["math"]))
        XCTAssertFalse(self.appears(converter, reading, word, memory: memory))
        for file in files {
            try FileManager.default.removeItem(at: copy.appendingPathComponent(file))
        }
        converter.updateDomainDictionaries(directoryURL: copy, identifiers: HaniWordDomainDictionaries.identifiers(off: [], published: ["math"]))
        XCTAssertFalse(self.appears(converter, reading, word, memory: memory), "オンに戻したときにファイルから読み直している")

        try restore()
        converter.updateDomainDictionaries(directoryURL: copy, identifiers: [])
        converter.updateDomainDictionaries(directoryURL: copy, identifiers: HaniWordDomainDictionaries.identifiers(off: [], published: ["math"]))
        XCTAssertTrue(self.appears(converter, reading, word, memory: memory))

        // 置き場を替えたときも読み直す (本物の置き場に戻す)
        converter.updateDomainDictionaries(directoryURL: source, identifiers: HaniWordDomainDictionaries.identifiers(off: [], published: ["math"]))
        XCTAssertTrue(self.appears(converter, reading, word, memory: memory))
    }

    /// メモリと時間の見積もり (記録だけ)。辞書の種類ごとの LOUDS の大きさ (ファイルの大きさから計算) と、
    /// Linux では常駐の増え方と変換の時間 (辞書なし → 分野辞書だけ → 全部 (いつも読む追加辞書・方言・ネットスラングも))
    func testMemoryEstimateOfAllDomains() throws {
        let dir = try self.dictionaries()
        let memory = try self.temporaryDirectory("HaniWordDomainsEstimate")
        defer { try? FileManager.default.removeItem(at: memory) }
        // LOUDS を読んだあとに持つもの: 木のビット列 (.louds と同じ大きさ)、文字ごとのノードの表 (ノード 1 つに 4 バイト)、0 の数の表 (64 ビットごとに 4 バイト)
        var loudsBytes: [String: Int] = [:]
        var loudstxtBytes: [String: Int] = [:]
        for file in try FileManager.default.contentsOfDirectory(atPath: dir.path) where file.hasPrefix("domain_") {
            let kind = file.hasPrefix("domain_core_") ? "always" : file.hasPrefix("domain_dialect_") ? "dialect" : file.hasPrefix("domain_slang_") ? "slang" : "domains"
            let size = ((try FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent(file).path))[.size] as? NSNumber)?.intValue ?? 0
            if file.hasSuffix(".louds") {
                loudsBytes[kind, default: 0] += size + (size / 8 + 1) * 4
            } else if file.hasSuffix(".loudschars2") {
                loudsBytes[kind, default: 0] += size * 4
            } else if file.hasSuffix(".loudstxt3") {
                loudstxtBytes[kind, default: 0] += size
            }
        }
        for kind in ["domains", "always", "dialect", "slang"] {
            print("HANIWORD_DOMAIN_ESTIMATE \(kind) louds_in_memory_bytes=\(loudsBytes[kind, default: 0]) loudstxt3_file_bytes=\(loudstxtBytes[kind, default: 0])")
        }

        let readings = Self.plainSentences + Self.samples.map(\.reading) + Self.alwaysSamples.map(\.reading) + [Self.dialectSample.reading, Self.slangSample.reading]
        let converter = KanaKanjiConverter.withDefaultDictionary()
        func pass() -> TimeInterval {
            let start = Date()
            for reading in readings {
                _ = self.candidates(converter, reading, memory: memory)
            }
            return -start.timeIntervalSinceNow
        }
        _ = pass()
        _ = pass()
        let base = Self.residentBytes()
        let none = pass()
        converter.updateDomainDictionaries(directoryURL: dir, identifiers: HaniWordDomainDictionaries.identifiers(off: []))
        let domainsFirst = pass()
        let domains = pass()
        let afterDomains = Self.residentBytes()
        self.apply(converter, directory: dir, dialects: ["kansai"], internetSlang: true)
        let allFirst = pass()
        let all = pass()
        let afterAll = Self.residentBytes()
        func delta(_ a: Int?, _ b: Int?) -> String {
            guard let a, let b else {
                return "unknown"
            }
            return String(b - a)
        }
        print("HANIWORD_DOMAIN_MEMORY resident_delta_bytes domains=\(delta(base, afterDomains)) all=\(delta(base, afterAll)) (\(readings.count) conversions)")
        print(String(
            format: "HANIWORD_DOMAIN_TIME %d_conversions none=%.3fs domains_first=%.3fs domains=%.3fs all_first=%.3fs all=%.3fs",
            readings.count, none, domainsFirst, domains, allFirst, all
        ))
        XCTAssertLessThan(loudsBytes.values.reduce(0, +), 8 << 20)
    }

    /// iPad 版だけの追加の語 (core_ipad_words。かなの ぜんず で英字の zenz を出す。値を低くしてあるので 1 番目には出さず、文の中でも選ばない)
    func testIPadWordsAppearButNotFirst() throws {
        let dir = try self.dictionaries()
        let memory = try self.temporaryDirectory("HaniWordIPadWords")
        defer { try? FileManager.default.removeItem(at: memory) }
        let converter = KanaKanjiConverter.withDefaultDictionary()
        XCTAssertFalse(self.appears(converter, "ぜんず", "zenz", memory: memory), "本体の辞書だけで出る")
        self.apply(converter, directory: dir)
        let main = self.mainResults(converter, "ぜんず", memory: memory).map(\.text)
        let index = try XCTUnwrap(main.firstIndex(of: "zenz"), "zenz が一覧に無い")
        print("HANIWORD_IPAD_WORDS zenz_index=\(index) of=\(main.count)")
        XCTAssertGreaterThanOrEqual(index, 3)
        XCTAssertFalse(self.mainResults(converter, "ぜんずのはなし", memory: memory).prefix(5).contains { $0.text.contains("zenz") })
    }

    /// 本体の辞書を新しい版に替えたときに抜けた語 (core_ipad_words の b05798b の行): 読みどおりに打つと出る。同じ読みの語が本体の辞書にあるもの (畔・京) は 1 番に出さない
    func testWordsMissingFromTheNewDictionary() throws {
        let dir = try self.dictionaries()
        let memory = try self.temporaryDirectory("HaniWordMissingWords")
        defer { try? FileManager.default.removeItem(at: memory) }
        let converter = KanaKanjiConverter.withDefaultDictionary()
        XCTAssertFalse(self.appears(converter, "ほとり", "畔", memory: memory), "本体の辞書だけで出る")
        self.apply(converter, directory: dir)
        for (reading, word) in [("とうじょうけん", "搭乗券"), ("ゆうきやさい", "有機野菜"), ("せんぞだいだい", "先祖代々"), ("にじしょうがい", "二次障害")] {
            XCTAssertEqual(self.mainResults(converter, reading, memory: memory).first?.text, word, reading)
        }
        for (reading, word) in [("ほとり", "畔"), ("みやこ", "京")] {
            let main = self.mainResults(converter, reading, memory: memory).map(\.text)
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(main.firstIndex(of: word), "\(word) が一覧に無い"), 1)
        }
    }

    /// まれな読み (reading_suppress.tsv の「まれな読み」の行): 一覧の前の方に出さない。ふだんの読みでは今までどおり出る
    func testRareReadingsAreNotOffered() throws {
        let dir = try self.dictionaries()
        let memory = try self.temporaryDirectory("HaniWordRareReadings")
        defer { try? FileManager.default.removeItem(at: memory) }
        let converter = KanaKanjiConverter.withDefaultDictionary()
        self.apply(converter, directory: dir)
        converter.updateSuppressedReadings(HaniWordDomainDictionaries.suppressedReadings)
        for (reading, word) in [("ばり", "尿"), ("しょう", "姓"), ("いちじょう", "一定"), ("すまい", "相撲")] {
            XCTAssertFalse(self.mainResults(converter, reading, memory: memory).prefix(10).contains { $0.text == word }, "\(word)/\(reading)")
        }
        // 読みと表記の音が違うかなの語
        let ilkhan = self.mainResults(converter, "いるはんこく", memory: memory).prefix(10).map(\.text)
        XCTAssertTrue(ilkhan.contains { $0.hasPrefix("イル=ハン") }, "\(ilkhan)")
        XCTAssertFalse(ilkhan.contains { $0.hasPrefix("イル=カーン") }, "\(ilkhan)")
        for (reading, word) in [("にょう", "尿"), ("せい", "姓"), ("いってい", "一定"), ("すもう", "相撲")] {
            XCTAssertTrue(self.mainResults(converter, reading, memory: memory).prefix(10).contains { $0.text == word }, "\(word)/\(reading)")
        }
    }

    /// 読み間違いの「もしかして」と読みのゆれの表 (Dictionaries/misreading_candidates.tsv、Windows 版の 0.1.0 の表のまま) を読めて、
    /// Windows 版の misuse.swift と同じ決まりで一覧に足す (読み間違いは 4 番目・「後」の行と読みのゆれは後ろ・もとからあれば動かさない・後ろの助詞を付け直す)
    func testMisreadingCandidates() throws {
        _ = try self.dictionaries()
        let table = HaniWordMisreadings.table
        XCTAssertEqual(table.corrections.count, 744)
        XCTAssertEqual(table.corrections.values.map(\.count).reduce(0, +), 759)
        XCTAssertEqual(table.corrections.values.flatMap { $0 }.filter(\.atEnd).count, 19)
        XCTAssertEqual(table.back.count, 21)

        func insert(_ items: [String], _ reading: String) -> [String] {
            HaniWordMisreadings.inserting(items, reading: reading, table: table, text: { $0 }, make: { $0 })
        }
        let list = ["一", "二", "三", "四", "五"]
        // 読み間違い (ごちゅう → 御中): 4 番目に足し、注記を付ける
        XCTAssertEqual(insert(list, "ごちゅう"), ["一", "二", "三", "御中", "四", "五"])
        XCTAssertEqual(HaniWordMisreadings.note(for: "御中", reading: "ごちゅう", table: table), "もしかして: おんちゅう")
        XCTAssertNil(HaniWordMisreadings.note(for: "一", reading: "ごちゅう", table: table))
        // 後ろの助詞は外して引き、形の後ろに付け直す
        XCTAssertEqual(insert(list, "ごちゅうへ"), ["一", "二", "三", "御中へ", "四", "五"])
        XCTAssertEqual(HaniWordMisreadings.note(for: "御中へ", reading: "ごちゅうへ", table: table), "もしかして: おんちゅう")
        // もとから一覧にあれば動かさない (注記は付ける)
        XCTAssertEqual(insert(["御中", "一"], "ごちゅう"), ["御中", "一"])
        // 件数が少なければ後ろ。空の一覧なら 1 つだけ
        XCTAssertEqual(insert(["一"], "ごちゅう"), ["一", "御中"])
        XCTAssertEqual(insert([], "ごちゅう"), ["御中"])
        // 4 列目が「後」の行 (かいし → 壊死) は後ろに注記つきで
        XCTAssertEqual(insert(list, "かいし"), list + ["壊死"])
        XCTAssertEqual(HaniWordMisreadings.note(for: "壊死", reading: "かいし", table: table), "もしかして: えし")
        // 読みのゆれ (せろん → 世論) は後ろに、注記なし
        XCTAssertEqual(insert(list, "せろん"), list + ["世論"])
        XCTAssertNil(HaniWordMisreadings.note(for: "世論", reading: "せろん", table: table))
        // 表に無い読みは何もしない
        XCTAssertFalse(HaniWordMisreadings.matches(reading: "いちにさん", table: table))
        XCTAssertEqual(insert(list, "いちにさん"), list)
        XCTAssertTrue(HaniWordMisreadings.matches(reading: "ごちゅうへ", table: table))

        // 表の読み方の決まり (欄の数・空の欄・説明の行・制御文字)
        let parsed = HaniWordMisreadings.parse("# 説明\nあ\t亜\tあ\nい\t\nう\t宇\tう\t後\tx\nえ\t絵\nお\t尾\u{7}\tお\n")
        XCTAssertEqual(parsed.corrections["あ"], [.init(form: "亜", correct: "あ", atEnd: false)])
        XCTAssertNil(parsed.corrections["う"])
        XCTAssertEqual(parsed.back["え"], ["絵"])
        XCTAssertNil(parsed.corrections["お"])
        XCTAssertNil(parsed.back["い"])
    }

    /// 常駐のバイト数 (Linux の /proc/self/statm。読めなければ nil)
    private static func residentBytes() -> Int? {
        #if os(Linux)
        guard let text = try? String(contentsOfFile: "/proc/self/statm", encoding: .utf8) else {
            return nil
        }
        let fields = text.split(separator: " ")
        guard fields.count > 1, let pages = Int(fields[1]) else {
            return nil
        }
        return pages * 4096
        #else
        return nil
        #endif
    }
}
