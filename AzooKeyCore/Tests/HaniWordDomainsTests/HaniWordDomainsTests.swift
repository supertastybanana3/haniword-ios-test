//
//  HaniWordDomainsTests.swift
//
//  HaniWord (iPad) の分野辞書 (Dictionaries/) を、iPad 版と同じ変換器の写しで引く試験。
//  キーボードの拡張と同じく、設定のオフにした分野の名前 → HaniWordDomainDictionaries.identifiers(off:) → KanaKanjiConverter.updateDomainDictionaries と渡す。
//  例の語は各分野の表にあって azooKey の本体の辞書に無い語 (本体の辞書の語をつないでも作れず、ほかの分野の表にも無いもの)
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

    private func appears(_ converter: KanaKanjiConverter, _ reading: String, _ word: String, memory: URL) -> Bool {
        var composing = ComposingText()
        composing.insertAtCursorPosition(reading, inputStyle: .direct)
        let result = converter.requestCandidates(composing, options: options(memory: memory))
        converter.stopComposition()
        return result.mainResults.contains { $0.text == word } || result.firstClauseResults.contains { $0.text == word }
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

    /// メモリと時間の見積もり (記録だけ)。全部の分野を引いたときの LOUDS の大きさ (ファイルの大きさから計算) と、
    /// Linux では常駐の増え方 (本体の辞書は先に同じ読みで引いておき、分野辞書を足した分だけを見る)
    func testMemoryEstimateOfAllDomains() throws {
        let dir = try self.dictionaries()
        let memory = try self.temporaryDirectory("HaniWordDomainsEstimate")
        defer { try? FileManager.default.removeItem(at: memory) }
        // LOUDS を読んだあとに持つもの: 木のビット列 (.louds と同じ大きさ)、文字ごとのノードの表 (ノード 1 つに 4 バイト)、0 の数の表 (64 ビットごとに 4 バイト)
        var loudsBytes = 0
        var loudstxtBytes = 0
        for file in try FileManager.default.contentsOfDirectory(atPath: dir.path) where file.hasPrefix("domain_") {
            let size = ((try FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent(file).path))[.size] as? NSNumber)?.intValue ?? 0
            if file.hasSuffix(".louds") {
                loudsBytes += size + (size / 8 + 1) * 4
            } else if file.hasSuffix(".loudschars2") {
                loudsBytes += size * 4
            } else if file.hasSuffix(".loudstxt3") {
                loudstxtBytes += size
            }
        }
        print("HANIWORD_DOMAIN_ESTIMATE louds_in_memory_bytes=\(loudsBytes) loudstxt3_file_bytes=\(loudstxtBytes)")

        let converter = KanaKanjiConverter.withDefaultDictionary()
        for _ in 0 ..< 2 {
            for s in Self.samples {
                _ = self.appears(converter, s.reading, s.word, memory: memory)
            }
        }
        let before = Self.residentBytes()
        var start = Date()
        converter.updateDomainDictionaries(directoryURL: dir, identifiers: HaniWordDomainDictionaries.identifiers(off: []))
        for s in Self.samples {
            XCTAssertTrue(self.appears(converter, s.reading, s.word, memory: memory))
        }
        let firstPass = -start.timeIntervalSinceNow
        let after = Self.residentBytes()
        start = Date()
        for s in Self.samples {
            _ = self.appears(converter, s.reading, s.word, memory: memory)
        }
        let secondPass = -start.timeIntervalSinceNow
        converter.updateDomainDictionaries(directoryURL: dir, identifiers: [])
        start = Date()
        for s in Self.samples {
            _ = self.appears(converter, s.reading, s.word, memory: memory)
        }
        let offPass = -start.timeIntervalSinceNow
        let delta = (before != nil && after != nil) ? String(after! - before!) : "unknown"
        print("HANIWORD_DOMAIN_MEMORY resident_delta_bytes=\(delta) (11 domains on, 11 conversions)")
        print(String(format: "HANIWORD_DOMAIN_TIME 11_conversions first_with_domains=%.3fs again_with_domains=%.3fs without_domains=%.3fs", firstPass, secondPass, offPass))
        XCTAssertLessThan(loudsBytes, 8 << 20)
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
