//
//  HaniWordEmojiConversionTests.swift
//
//  HaniWord (iPad): 変換の候補に絵文字が出るか。本体アプリが絵文字の辞書を書き出すのと同じ形 (UserDictionaryUpdater:
//  emoji_dict の 1 行を DicdataElement にして user の辞書へ) で書き出し、この写しの変換器 (Windows 版の直しを写したもの) で引く。
//

import Foundation
@testable import KanaKanjiConverterModuleWithDefaultDictionary
import XCTest

final class HaniWordEmojiConversionTests: XCTestCase {
    private var packageRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    private func options(memory: URL) -> ConvertRequestOptions {
        ConvertRequestOptions(
            N_best: 10,
            requireJapanesePrediction: .autoMix,
            requireEnglishPrediction: .autoMix,
            keyboardLanguage: .ja_JP,
            englishCandidateInRoman2KanaInput: true,
            fullWidthRomanCandidate: true,
            halfWidthKanaCandidate: true,
            learningType: .nothing,
            maxMemoryCount: 65536,
            shouldResetMemory: false,
            memoryDirectoryURL: memory,
            sharedContainerURL: memory,
            textReplacer: .empty,
            specialCandidateProviders: [],
            metadata: nil
        )
    }

    private func composing(_ hiragana: String) -> ComposingText {
        var c = ComposingText()
        c.insertAtCursorPosition(hiragana, inputStyle: .direct)
        return c
    }

    private func emojiDictionaryURL() throws -> URL {
        let directory = packageRoot.appendingPathComponent("Sources/KanaKanjiConverterModuleWithDefaultDictionary/azooKey_emoji_dictionary_storage/EmojiDictionary")
        for name in ["emoji_dict_E17.0.txt", "emoji_dict_E16.0.txt"] {
            let url = directory.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: url.path) {
                return url
            }
        }
        throw XCTSkip("the emoji dictionary submodule is not checked out: \(directory.path)")
    }

    private func charIDFileURL() throws -> URL {
        let url = packageRoot.appendingPathComponent("Sources/KanaKanjiConverterModuleWithDefaultDictionary/azooKey_dictionary_storage/Dictionary/louds/charID.chid")
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw XCTSkip("the dictionary submodule is not checked out: \(url.path)")
        }
        return url
    }

    /// 本体アプリの UserDictionaryUpdater.process と同じ読み方で、絵文字の辞書を user の辞書に書き出す
    private func writeEmojiUserDictionary(to dir: URL) throws -> Int {
        let text = try String(contentsOf: try emojiDictionaryURL(), encoding: .utf8)
        var entries: [DicdataElement] = []
        for line in text.split(separator: "\n") {
            let items = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard items.count == 6 else {
                continue
            }
            let lcid = Int(items[2]) ?? 0
            entries.append(DicdataElement(
                word: items[1],
                ruby: items[0],
                lcid: lcid,
                rcid: Int(items[3]) ?? lcid,
                mid: Int(items[4]) ?? 0,
                value: PValue(items[5]) ?? -30.0
            ))
        }
        try DictionaryBuilder.exportDictionary(entries: entries, to: dir, baseName: "user", shardByFirstCharacter: false, charIDFileURL: try charIDFileURL())
        return entries.count
    }

    func testEmojiAppearsInConversionCandidates() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("HaniWordEmoji-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let count = try writeEmojiUserDictionary(to: dir)
        print("HANIWORD_EMOJI user dictionary entries=\(count)")
        XCTAssertGreaterThan(count, 1000)

        let converter = KanaKanjiConverter.withDefaultDictionary()
        for (reading, emoji) in [("ねこ", "🐱"), ("いぬ", "🐶"), ("さくら", "🌸")] {
            let result = converter.requestCandidates(composing(reading), options: options(memory: dir))
            converter.stopComposition()
            let texts = result.mainResults.map(\.text)
            print("HANIWORD_EMOJI conversion reading=\(reading) rank=\(texts.firstIndex(of: emoji).map(String.init) ?? "none") count=\(texts.count) top=\(texts.prefix(12).joined(separator: " "))")
            XCTAssertTrue(texts.contains(emoji), "\(reading) の候補に \(emoji) が無い")

            // 読みにちょうど合う絵文字を 3 番目へ (キーボードの InputManager.setResult と同じ)
            var promoted = result.mainResults
            HaniWordEmojiCandidates.promote(&promoted, reading: reading)
            let promotedTexts = promoted.map(\.text)
            print("HANIWORD_EMOJI promoted reading=\(reading) top=\(promotedTexts.prefix(5).joined(separator: " "))")
            XCTAssertEqual(promoted.count, result.mainResults.count)
            XCTAssertTrue(HaniWordEmojiCandidates.isEmoji(promotedTexts[2]), "\(reading) の 3 番目が絵文字でない: \(promotedTexts.prefix(5))")
            XCTAssertEqual(Array(promotedTexts.prefix(2)), Array(texts.prefix(2)), "1・2 番目は変えない")
        }
    }

    func testIsEmojiAndPromoteWithoutDictionary() {
        XCTAssertTrue(HaniWordEmojiCandidates.isEmoji("🐱"))
        XCTAssertTrue(HaniWordEmojiCandidates.isEmoji("☀️"))
        XCTAssertTrue(HaniWordEmojiCandidates.isEmoji("🐕‍🦺"))
        XCTAssertTrue(HaniWordEmojiCandidates.isEmoji("🇯🇵"))
        XCTAssertFalse(HaniWordEmojiCandidates.isEmoji("猫"))
        XCTAssertFalse(HaniWordEmojiCandidates.isEmoji("1"))
        XCTAssertFalse(HaniWordEmojiCandidates.isEmoji("#"))
        XCTAssertFalse(HaniWordEmojiCandidates.isEmoji("ねこ🐱"))
        XCTAssertFalse(HaniWordEmojiCandidates.isEmoji(""))

        func candidate(_ text: String, ruby: String) -> Candidate {
            let element = DicdataElement(word: text, ruby: ruby, cid: CIDData.一般名詞.cid, mid: MIDData.一般.mid, value: -10)
            return Candidate(text: text, value: -10, composingCount: .surfaceCount(ruby.count), lastMid: MIDData.一般.mid, data: [element])
        }
        var list = [candidate("猫", ruby: "ネコ"), candidate("ねこ", ruby: "ネコ"), candidate("ネコ", ruby: "ネコ"), candidate("寝子", ruby: "ネコ"), candidate("🐱", ruby: "ネコ"), candidate("😺", ruby: "ネコ")]
        HaniWordEmojiCandidates.promote(&list, reading: "ねこ")
        XCTAssertEqual(list.map(\.text), ["猫", "ねこ", "🐱", "ネコ", "寝子", "😺"])
        // 読みが違う絵文字は動かさない
        var other = [candidate("猫", ruby: "ネコ"), candidate("ねこ", ruby: "ネコ"), candidate("ネコ", ruby: "ネコ"), candidate("🐶", ruby: "イヌ")]
        HaniWordEmojiCandidates.promote(&other, reading: "ねこ")
        XCTAssertEqual(other.map(\.text), ["猫", "ねこ", "ネコ", "🐶"])
        // 一覧が短く、すでに前にあれば動かさない
        var short = [candidate("猫", ruby: "ネコ"), candidate("🐱", ruby: "ネコ")]
        HaniWordEmojiCandidates.promote(&short, reading: "ねこ")
        XCTAssertEqual(short.map(\.text), ["猫", "🐱"])
    }
}
