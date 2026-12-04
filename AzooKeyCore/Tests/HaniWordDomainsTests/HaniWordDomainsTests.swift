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
    static let expectedNames = ["architecture", "biology", "chemistry", "earth", "geography", "history", "it", "law", "math", "medicine", "religion"]

    static let samples: [(domain: String, reading: String, word: String)] = [
        ("architecture", "かたもちばり", "片持梁"),
        ("biology", "はくげいるい", "歯鯨類"),
        ("chemistry", "はいざいいせいたい", "配座異性体"),
        ("earth", "かいいしんきろう", "下位蜃気楼"),
        ("geography", "ぶながだけ", "武奈ヶ岳"),
        ("history", "りょうのしゅうげ", "令集解"),
        ("it", "じっしんすう", "10進数"),
        ("law", "りゅうちてつづき", "領置手続"),
        ("math", "ぜろいんし", "零因子"),
        ("medicine", "かんてつしょう", "肝蛭症"),
        ("religion", "だいじっきょう", "大集経"),
    ]

    static let expectedAlways = ["core_forms", "core_interjections", "core_misreadings", "core_names", "core_phrases", "core_products", "core_rare_kanji", "core_roles", "core_words"]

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
        for license in ["LICENSE_extra.txt", "LICENSE_dialect.txt", "LICENSE_slang.txt"] {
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
        XCTAssertEqual(converter.domainDictionaryIdentifiers.count, 11)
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
