//
//  HaniWordDomainDictionaryTests.swift
//
//  HaniWord (iPad) の分野辞書 (専門語の辞書) の読み込みの試験。分野辞書は自作の 1 語だけの辞書をその場で書き出して使う (本体の辞書と同じ LOUDS の形)。
//  語は本体の辞書に無く、本体の辞書の語をつないでも作れないもの (㠀 は 島 の異体字で、本体の辞書に シマ の読みでは無い)
//

import Foundation
@testable import KanaKanjiConverterModuleWithDefaultDictionary
import XCTest

final class HaniWordDomainDictionaryTests: XCTestCase {
    private static let identifier = "domain_selftest"
    private static let reading = "ゆめのしまね"
    private static let word = "夢乃㠀根"
    private static let katakana = "ユメノシマネ"

    private func options(memory: URL, prediction: ConvertRequestOptions.PredictionMode = .disabled, learning: LearningType = .nothing) -> ConvertRequestOptions {
        ConvertRequestOptions(
            N_best: 10,
            requireJapanesePrediction: prediction,
            requireEnglishPrediction: .disabled,
            keyboardLanguage: .ja_JP,
            englishCandidateInRoman2KanaInput: true,
            fullWidthRomanCandidate: false,
            halfWidthKanaCandidate: false,
            learningType: learning,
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

    /// 本体の辞書の文字の表 (分野辞書も同じ表で書く)。辞書はサブモジュール
    private func charIDFileURL() throws -> URL {
        let packageRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let url = packageRoot.appendingPathComponent("Sources/KanaKanjiConverterModuleWithDefaultDictionary/azooKey_dictionary_storage/Dictionary/louds/charID.chid")
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw XCTSkip("the dictionary submodule is not checked out: \(url.path)")
        }
        return url
    }

    /// 自作の 1 語の分野辞書を dir に書き出す
    private func writeDomainDictionary(to dir: URL) throws {
        try DictionaryBuilder.exportDictionary(
            entries: [DicdataElement(word: Self.word, ruby: Self.katakana, cid: CIDData.一般名詞.cid, mid: MIDData.一般.mid, value: -6)],
            to: dir,
            baseName: Self.identifier,
            shardByFirstCharacter: false,
            charIDFileURL: try self.charIDFileURL()
        )
    }

    private func appears(_ converter: KanaKanjiConverter, memory: URL) -> Bool {
        let result = converter.requestCandidates(composing(Self.reading), options: options(memory: memory))
        converter.stopComposition()
        return result.mainResults.contains { $0.text == Self.word } || result.firstClauseResults.contains { $0.text == Self.word }
    }

    /// 分野をオンにした間だけ、分野辞書の語が候補に出る。オフに戻せば出ず、もう一度オンにすれば出る
    func testDomainWordAppearsOnlyWhileTheDomainIsOn() throws {
        let dir = try self.temporaryDirectory("HaniWordDomain")
        defer { try? FileManager.default.removeItem(at: dir) }
        try self.writeDomainDictionary(to: dir)
        let converter = KanaKanjiConverter.withDefaultDictionary()

        XCTAssertFalse(self.appears(converter, memory: dir), "本体の辞書だけでは出ない語を選んでいる")
        converter.updateDomainDictionaries(directoryURL: dir, identifiers: [Self.identifier])
        XCTAssertEqual(converter.domainDictionaryIdentifiers, [Self.identifier])
        XCTAssertTrue(self.appears(converter, memory: dir))
        converter.updateDomainDictionaries(directoryURL: dir, identifiers: [])
        XCTAssertFalse(self.appears(converter, memory: dir))
        converter.updateDomainDictionaries(directoryURL: dir, identifiers: [Self.identifier])
        XCTAssertTrue(self.appears(converter, memory: dir))
    }

    /// 入力の途中で分野を替えても、作りかけの格子を使い回さない (同じ入力のまま、替えたあとの選びで引き直す)
    func testChangingDomainsDropsTheLatticeOfTheCurrentInput() throws {
        let dir = try self.temporaryDirectory("HaniWordDomainLattice")
        defer { try? FileManager.default.removeItem(at: dir) }
        try self.writeDomainDictionary(to: dir)
        let converter = KanaKanjiConverter.withDefaultDictionary()
        func current() -> Bool {
            let result = converter.requestCandidates(composing(Self.reading), options: options(memory: dir))
            return result.mainResults.contains { $0.text == Self.word }
        }
        XCTAssertFalse(current())
        converter.updateDomainDictionaries(directoryURL: dir, identifiers: [Self.identifier])
        XCTAssertTrue(current())
        converter.updateDomainDictionaries(directoryURL: dir, identifiers: [])
        XCTAssertFalse(current())
    }

    /// オフにした分野の持ち物は捨て、オンに戻したときにファイルから読み直す (ファイルを消してからオンにすると出ない。書き戻せば出る)
    func testDomainFilesAreReadAgainAfterTurningOn() throws {
        let dir = try self.temporaryDirectory("HaniWordDomainReload")
        defer { try? FileManager.default.removeItem(at: dir) }
        try self.writeDomainDictionary(to: dir)
        let converter = KanaKanjiConverter.withDefaultDictionary()
        converter.updateDomainDictionaries(directoryURL: dir, identifiers: [Self.identifier])
        XCTAssertTrue(self.appears(converter, memory: dir))

        converter.updateDomainDictionaries(directoryURL: dir, identifiers: [])
        for file in try FileManager.default.contentsOfDirectory(atPath: dir.path) where file.hasPrefix(Self.identifier) {
            try FileManager.default.removeItem(at: dir.appendingPathComponent(file))
        }
        converter.updateDomainDictionaries(directoryURL: dir, identifiers: [Self.identifier])
        XCTAssertFalse(self.appears(converter, memory: dir), "オンに戻したときに読み直している (消したファイルは読めない)")

        try self.writeDomainDictionary(to: dir)
        converter.updateDomainDictionaries(directoryURL: dir, identifiers: [])
        converter.updateDomainDictionaries(directoryURL: dir, identifiers: [Self.identifier])
        XCTAssertTrue(self.appears(converter, memory: dir))
    }

    /// 名前として使えないもの (置き場の外を指すもの・大文字) と重なりは外す。置き場が無ければ何も引かない
    func testInvalidIdentifiersAndMissingDirectory() throws {
        let dir = try self.temporaryDirectory("HaniWordDomainNames")
        defer { try? FileManager.default.removeItem(at: dir) }
        try self.writeDomainDictionary(to: dir)
        let converter = KanaKanjiConverter.withDefaultDictionary()
        converter.updateDomainDictionaries(directoryURL: dir, identifiers: ["domain_../x", "domain_Selftest", "selftest", "domain_", Self.identifier, Self.identifier])
        XCTAssertEqual(converter.domainDictionaryIdentifiers, [Self.identifier])
        XCTAssertTrue(self.appears(converter, memory: dir))

        converter.updateDomainDictionaries(directoryURL: nil, identifiers: [Self.identifier])
        XCTAssertEqual(converter.domainDictionaryIdentifiers, [])
        XCTAssertFalse(self.appears(converter, memory: dir))

        // 無い分野の名前は、引いても何も出ない (落ちない)
        converter.updateDomainDictionaries(directoryURL: dir, identifiers: ["domain_missing", Self.identifier])
        XCTAssertTrue(self.appears(converter, memory: dir))
    }

    /// 印を付ける辞書に挙げた分野辞書の語には印が付く (読み間違いの本来の形 isReadingCorrection・常用外の字の表記 isRareSpelling。Windows 版と同じ)。
    /// 読み間違いの本来の形を学習した語にも同じ印が付く (Windows 版の markLearnedReadingCorrections)
    func testMarksOfReadingCorrectionAndRareSpellingDictionaries() throws {
        let dir = try self.temporaryDirectory("HaniWordDomainMarks")
        defer { try? FileManager.default.removeItem(at: dir) }
        try self.writeDomainDictionary(to: dir)
        let converter = KanaKanjiConverter.withDefaultDictionary()
        func elements(learning: LearningType = .nothing) -> [DicdataElement] {
            let result = converter.requestCandidates(composing(Self.reading), options: options(memory: dir, learning: learning))
            return result.mainResults.flatMap(\.data).filter { $0.word == Self.word }
        }
        converter.updateDomainDictionaries(directoryURL: dir, identifiers: [Self.identifier])
        let plain = elements()
        converter.stopComposition()
        XCTAssertFalse(plain.isEmpty)
        XCTAssertFalse(plain.contains { $0.metadata.contains(.isReadingCorrection) || $0.metadata.contains(.isRareSpelling) })

        converter.updateDomainDictionaries(directoryURL: dir, identifiers: [Self.identifier], rareSpellingIdentifiers: [Self.identifier])
        let rare = elements()
        converter.stopComposition()
        XCTAssertFalse(rare.isEmpty)
        XCTAssertTrue(rare.allSatisfy { $0.metadata.contains(.isRareSpelling) && !$0.metadata.contains(.isReadingCorrection) })

        // 引かない辞書の名前は印の一覧に入れても無視する
        converter.updateDomainDictionaries(directoryURL: dir, identifiers: [Self.identifier], readingCorrectionIdentifiers: [Self.identifier, "domain_other"])
        let first = converter.requestCandidates(self.composing(Self.reading), options: options(memory: dir, learning: .inputAndOutput))
        let target = try XCTUnwrap(first.mainResults.first { $0.text == Self.word && $0.data.count == 1 })
        XCTAssertTrue(target.data[0].metadata.contains(.isReadingCorrection))
        // 学習した語 (同じ読み・表記) にも印が付く
        converter.updateLearningData(target)
        converter.stopComposition()
        let learned = converter.requestCandidates(self.composing(Self.reading), options: options(memory: dir, learning: .inputAndOutput)).mainResults
            .flatMap(\.data).filter { $0.word == Self.word && $0.metadata.contains(.isLearned) }
        converter.stopComposition()
        XCTAssertFalse(learned.isEmpty, "学習した語が出ない")
        XCTAssertTrue(learned.allSatisfy { $0.metadata.contains(.isReadingCorrection) })
    }

    /// 変換に出さない語と読みの組 (Windows 版の reading_suppress.tsv) に入れた語は、1 番に出ず、候補の一覧からは消えずに後ろへ回る。
    /// 表を空に戻せば、また 1 番に出る (替えたら作りかけの格子を捨てて引き直す)
    func testSuppressedReadingIsNeverFirstButStaysInTheList() throws {
        let dir = try self.temporaryDirectory("HaniWordSuppress")
        defer { try? FileManager.default.removeItem(at: dir) }
        try self.writeDomainDictionary(to: dir)
        let converter = KanaKanjiConverter.withDefaultDictionary()
        converter.updateDomainDictionaries(directoryURL: dir, identifiers: [Self.identifier])
        func results() -> [Candidate] {
            let result = converter.requestCandidates(composing(Self.reading), options: options(memory: dir))
            converter.stopComposition()
            return result.mainResults
        }
        XCTAssertEqual(results().first?.text, Self.word, "表が無ければ 1 番 (値 -6)")

        let table = [Self.word + "\t" + Self.katakana: false]
        converter.updateSuppressedReadings(table)
        let suppressed = results()
        XCTAssertNotEqual(suppressed.first?.text, Self.word)
        XCTAssertFalse(suppressed.first.map { DicdataStore.hasSuppressedReading($0.data, table: table) } ?? true)
        let index = try XCTUnwrap(suppressed.firstIndex { $0.text == Self.word }, "候補の一覧からは消さない")
        XCTAssertTrue(suppressed[index...].allSatisfy { DicdataStore.hasSuppressedReading($0.data, table: table) }, "後ろに回す")

        // head の組も、先頭なら避ける
        converter.updateSuppressedReadings([Self.word + "\t" + Self.katakana: true])
        XCTAssertNotEqual(results().first?.text, Self.word)

        converter.updateSuppressedReadings([:])
        XCTAssertEqual(results().first?.text, Self.word)
    }

    /// 辞書にある語の値を上書きできる (Windows 版の value_adjustments.tsv)。表を空に戻せばもとの値
    func testValueOverrides() throws {
        let dir = try self.temporaryDirectory("HaniWordValueOverride")
        defer { try? FileManager.default.removeItem(at: dir) }
        try self.writeDomainDictionary(to: dir)
        let converter = KanaKanjiConverter.withDefaultDictionary()
        converter.updateDomainDictionaries(directoryURL: dir, identifiers: [Self.identifier])
        func value() -> PValue? {
            let result = converter.requestCandidates(composing(Self.reading), options: options(memory: dir))
            converter.stopComposition()
            return result.mainResults.first { $0.text == Self.word && $0.data.count == 1 }?.data[0].value()
        }
        XCTAssertEqual(value(), -6)
        converter.updateValueOverrides([Self.katakana + "\t" + Self.word: -9])
        XCTAssertEqual(value(), -9)
        converter.updateValueOverrides([:])
        XCTAssertEqual(value(), -6)
    }

    /// head の組 (熟語の中でだけ濁る読み) は、先頭か助詞の直後のときだけ避ける (Windows 版の isSuppressedReading と同じ)
    func testHeadOnlySuppressedReading() {
        let target = DicdataElement(word: "表紙", ruby: "ビョウシ", cid: CIDData.一般名詞.cid, mid: MIDData.一般.mid, value: -10)
        let noun = DicdataElement(word: "紙", ruby: "カミ", cid: CIDData.一般名詞.cid, mid: MIDData.一般.mid, value: -10)
        let particle = DicdataElement(word: "の", ruby: "ノ", lcid: 200, rcid: 200, mid: MIDData.一般.mid, value: -5)
        let head = ["表紙\tビョウシ": true]
        XCTAssertTrue(DicdataStore.hasSuppressedReading([target], table: head))
        XCTAssertTrue(DicdataStore.hasSuppressedReading([noun, particle, target], table: head))
        XCTAssertFalse(DicdataStore.hasSuppressedReading([noun, target], table: head))
        XCTAssertTrue(DicdataStore.hasSuppressedReading([noun, target], table: ["表紙\tビョウシ": false]))
        XCTAssertFalse(DicdataStore.hasSuppressedReading([noun, target], table: [:]))
        XCTAssertFalse(DicdataStore.hasSuppressedReading([target], table: ["表紙\tヒョウシ": false]), "読みが違えば当たらない")
    }

    /// 分野辞書の語は予測の候補にも出る (読みの頭を打ったとき)
    func testDomainWordsArePredicted() throws {
        let dir = try self.temporaryDirectory("HaniWordDomainPrediction")
        defer { try? FileManager.default.removeItem(at: dir) }
        try self.writeDomainDictionary(to: dir)
        let converter = KanaKanjiConverter.withDefaultDictionary()
        func predicted() -> Bool {
            let result = converter.requestCandidates(composing("ゆめのしま"), options: options(memory: dir, prediction: .manualMix))
            converter.stopComposition()
            return result.predictionResults.contains { $0.text == Self.word }
        }
        XCTAssertFalse(predicted())
        converter.updateDomainDictionaries(directoryURL: dir, identifiers: [Self.identifier])
        XCTAssertTrue(predicted())
    }
}
