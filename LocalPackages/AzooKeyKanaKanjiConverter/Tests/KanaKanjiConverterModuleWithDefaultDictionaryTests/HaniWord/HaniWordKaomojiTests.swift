//
//  HaniWordKaomojiTests.swift
//
//  HaniWord (iPad): 顔文字を 1 番目に出さない決まり (HaniWordKaomoji)。顔文字の判定、顔文字の追加辞書 (本体アプリの kaomoji_dict.tsv) の行の見分け、
//  格子で値を下げたあとの既定の辞書の変換 (本体の辞書に顔文字のある読み)、一覧の一番下へ動かす並べ方
//

import Foundation
@testable import KanaKanjiConverterModuleWithDefaultDictionary
import XCTest

final class HaniWordKaomojiTests: XCTestCase {
    private var packageRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    private var kaomojiDictionaryURL: URL {
        // LocalPackages/AzooKeyKanaKanjiConverter → リポジトリの頭 → MainApp/DataSet
        packageRoot.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("MainApp/DataSet/kaomoji_dict.tsv")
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

    private func charIDFileURL() throws -> URL {
        let url = packageRoot.appendingPathComponent("Sources/KanaKanjiConverterModuleWithDefaultDictionary/azooKey_dictionary_storage/Dictionary/louds/charID.chid")
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw XCTSkip("the dictionary submodule is not checked out: \(url.path)")
        }
        return url
    }

    /// 顔文字の追加辞書の行 (読み・表記・品詞・品詞・意味・値)
    private func kaomojiRows() throws -> [[String]] {
        guard let text = try? String(contentsOf: kaomojiDictionaryURL, encoding: .utf8) else {
            throw XCTSkip("kaomoji_dict.tsv が無い: \(kaomojiDictionaryURL.path)")
        }
        return text.split(separator: "\n").map { $0.split(separator: "\t", omittingEmptySubsequences: false).map(String.init) }.filter { $0.count == 6 }
    }

    /// 本体アプリの UserDictionaryUpdater と同じ読み方で、顔文字の追加辞書を user の辞書に書き出す
    private func writeKaomojiUserDictionary(to dir: URL) throws -> Int {
        let entries = try kaomojiRows().map { items in
            let lcid = Int(items[2]) ?? 0
            return DicdataElement(word: items[1], ruby: items[0], lcid: lcid, rcid: Int(items[3]) ?? lcid, mid: Int(items[4]) ?? 0, value: PValue(items[5]) ?? -30.0)
        }
        try DictionaryBuilder.exportDictionary(entries: entries, to: dir, baseName: "user", shardByFirstCharacter: false, charIDFileURL: try charIDFileURL())
        return entries.count
    }

    func testIsKaomoji() {
        for text in ["(^_^;)", "^^;", "^_^;", "(´・ω・`)", "m(_ _)m", "(..)", "(><)", "ヽ(・∀・)ノ", "(*^▽^*)", "(；´Д｀)"] {
            XCTAssertTrue(HaniWordKaomoji.isKaomoji(text), text)
        }
        // 括弧・かぎ・伏せ字・字の入った括弧・単位・矢印・1 字の記号・英字・カタカナの名前の区切り・絵文字は顔文字にしない
        for text in ["()", "（）", "「」", "【】", "○○", "〇〇", "(笑)", "(株)", "°C", "→", "!!", "！？", "^", "ABC", "A_B", "ソラ・ネコ", "ピーター・ノート", "😅", "💦", "", "汗"] {
            XCTAssertFalse(HaniWordKaomoji.isKaomoji(text), text)
        }
    }

    func testKaomojiDictionaryRowsAreCaught() throws {
        let rows = try kaomojiRows()
        var byText = 0
        for items in rows {
            let lcid = Int(items[2]) ?? 0
            var element = DicdataElement(word: items[1], ruby: items[0], lcid: lcid, rcid: Int(items[3]) ?? lcid, mid: Int(items[4]) ?? 0, value: PValue(items[5]) ?? -30.0)
            element.metadata = .isFromUserDictionary
            XCTAssertTrue(HaniWordKaomoji.isKaomoji(element), "追加辞書の行: \(items[1])")
            byText += HaniWordKaomoji.isKaomoji(items[1]) ? 1 : 0
        }
        // 表記だけで見ても 9 割以上 (追加辞書の行の見分けが無い学習の語・ほかの辞書の顔文字も、たいてい表記で当たる)
        print("HANIWORD_KAOMOJI dictionary rows=\(rows.count) by_text=\(byText)")
        XCTAssertGreaterThan(rows.count, 1000)
        XCTAssertGreaterThan(Double(byText) / Double(rows.count), 0.9)
        // 利用者辞書でない (本体の辞書の 感動詞) 同じ品詞の語は、表記が顔文字でなければ当たらない
        XCTAssertFalse(HaniWordKaomoji.isKaomoji(DicdataElement(word: "おっと", ruby: "オット", lcid: 3, rcid: 3, mid: 260, value: -10)))
        // 読みが かおもじ の行は、かな・漢字だけでできていない表記なら顔文字 (表記だけでは見分けにくい ><・U^ェ^U・(-人-))。語そのもの (顔文字・カオモジ) は違う
        for word in ["><", "U^ェ^U", "(-人-)", "orz"] {
            XCTAssertTrue(HaniWordKaomoji.isKaomoji(DicdataElement(word: word, ruby: "カオモジ", cid: 1288, mid: 501, value: -10)), word)
        }
        for word in ["顔文字", "カオモジ", "かおもじ"] {
            XCTAssertFalse(HaniWordKaomoji.isKaomoji(DicdataElement(word: word, ruby: "カオモジ", cid: 1285, mid: 501, value: -10)), word)
        }
        XCTAssertFalse(HaniWordKaomoji.isKaomoji(DicdataElement(word: "><", ruby: "ヤジルシ", cid: 1288, mid: 501, value: -10)))
    }

    func testMovingToEndKeepsOrder() {
        func candidate(_ text: String, ruby: String) -> Candidate {
            let element = DicdataElement(word: text, ruby: ruby, cid: CIDData.一般名詞.cid, mid: MIDData.一般.mid, value: -10)
            return Candidate(text: text, value: -10, composingCount: .surfaceCount(ruby.count), lastMid: MIDData.一般.mid, data: [element])
        }
        let list = [candidate("^^;", ruby: "アセ"), candidate("汗", ruby: "アセ"), candidate("(^_^;)", ruby: "アセ"), candidate("あせ", ruby: "アセ"), candidate("💦", ruby: "アセ")]
        XCTAssertEqual(HaniWordKaomoji.movingToEnd(list).map(\.text), ["汗", "あせ", "💦", "^^;", "(^_^;)"])
        // 顔文字を交ぜた文の候補 (語のどれかが顔文字) も下へ
        let mixed = Candidate(text: "^^;だ", value: -20, composingCount: .surfaceCount(3), lastMid: MIDData.一般.mid,
                              data: [DicdataElement(word: "^^;", ruby: "アセ", cid: 5, mid: 501, value: -10), DicdataElement(word: "だ", ruby: "ダ", cid: CIDData.一般名詞.cid, mid: MIDData.一般.mid, value: -5)])
        XCTAssertEqual(HaniWordKaomoji.movingToEnd([mixed, candidate("汗だ", ruby: "アセダ")]).map(\.text), ["汗だ", "^^;だ"])
        HaniWordKaomoji.isEnabled = false
        defer { HaniWordKaomoji.isEnabled = true }
        XCTAssertEqual(HaniWordKaomoji.movingToEnd(list).map(\.text), list.map(\.text))
    }

    /// 本体の辞書に顔文字のある読み (と、顔文字の追加辞書を入れたとき) で、顔文字が 1 番目に来ず、文の候補にも交ざらず、一覧の下には残るか。
    /// 決まりを切ったとき (前の形) の位置も記録する
    func testKaomojiReadingsInConversion() throws {
        let readings = ["あせ", "かおもじ", "えがお", "なみだ", "はてな", "ういんく", "あせだく", "なみだめ"]
        for withDictionary in [false, true] {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("HaniWordKaomoji-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            if withDictionary {
                _ = try writeKaomojiUserDictionary(to: dir)
            }
            for enabled in [false, true] {
                HaniWordKaomoji.isEnabled = enabled
                defer { HaniWordKaomoji.isEnabled = true }
                let converter = KanaKanjiConverter.withDefaultDictionary()
                for reading in readings {
                    let result = converter.requestCandidates(composing(reading), options: options(memory: dir))
                    converter.stopComposition()
                    // 決まりを切ったときも、顔文字かどうかは決まりの判定で数える
                    HaniWordKaomoji.isEnabled = true
                    let firstKaomoji = result.mainResults.firstIndex(where: HaniWordKaomoji.containsKaomoji)
                    let kaomojiCount = result.mainResults.filter(HaniWordKaomoji.containsKaomoji).count
                    let sentences = result.mainResults.filter { $0.data.count > 1 && HaniWordKaomoji.containsKaomoji($0) }.count
                    let arranged = HaniWordKaomoji.movingToEnd(result.mainResults)
                    HaniWordKaomoji.isEnabled = enabled
                    print("HANIWORD_KAOMOJI conversion dict=\(withDictionary) rule=\(enabled) reading=\(reading) first_kaomoji=\(firstKaomoji.map(String.init) ?? "none") kaomoji=\(kaomojiCount) in_sentences=\(sentences) count=\(result.mainResults.count) top=\(result.mainResults.prefix(5).map(\.text)) arranged_top=\(arranged.prefix(3).map(\.text)) first_clause=\(result.firstClauseResults.prefix(3).map(\.text))")
                    guard enabled else {
                        continue
                    }
                    XCTAssertFalse(arranged.first.map(HaniWordKaomoji.containsKaomoji) ?? false, "\(reading) の 1 番目が顔文字")
                    // 格子と予測で値を下げたので、本体の辞書だけなら変換器の 1 番目も顔文字でない。頭の文節の 1 番目はどちらでも顔文字でない
                    // (追加辞書を入れたときの変換器の 1 番目は記録だけ。キーボードは並べ直しの最後で一番下へ動かす)
                    if !withDictionary {
                        XCTAssertFalse(result.mainResults.first.map(HaniWordKaomoji.containsKaomoji) ?? false, "\(reading) の変換器の 1 番目が顔文字: \(result.mainResults.prefix(3).map(\.text))")
                    }
                    XCTAssertFalse(result.firstClauseResults.first.map(HaniWordKaomoji.containsKaomoji) ?? false, "\(reading) の頭の文節の 1 番目が顔文字")
                    if reading == "かおもじ" {
                        XCTAssertGreaterThan(kaomojiCount, 0, "かおもじ の一覧から顔文字が消えた")
                    }
                }
            }
        }
    }
}
