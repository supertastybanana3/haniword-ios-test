//
//  HaniWordLeftPosTests.swift
//  HaniWord: 辞書だけの変換で、新しく打ち始めたかなを左の語の品詞からつなぐ決まり (HaniWordLeftPos、Windows 版の left_pos と同じ)。
//  決まりの関数と、自作の組 (確定した左の語のあとに 頭が助詞・頭が名詞 の続きを打つ) の辞書だけの 1 番目。iPad のシミュレーターと Linux の両方で流す
//

import Foundation
@testable import HaniWordEnglish
import KanaKanjiConverterModuleWithDefaultDictionary
import XCTest

final class HaniWordLeftPosTests: XCTestCase {
    func testStartRcid() {
        let noTail: (String) -> Int? = { _ in nil }
        // 文の区切り・空は文頭から
        for text in ["", "雨だ。", "本当？", "そう!", "一行目\n", "一行目\r\n"] {
            XCTAssertNil(HaniWordLeftPos.startRcid(leftText: text, committed: nil, tailRcid: noTail), text)
        }
        // 開きかっこ・空白・中黒など、文や句の始まりになる記号のあとも文頭から (覚えた語や かな の並びより先に見る)
        for text in ["彼は「", "題は『", "注（", "memo (", "【", "“", "雨 ", "雨　", "雨 \t", "赤・", "例：", "※", " ", "　", "「 "] {
            XCTAssertNil(HaniWordLeftPos.startRcid(leftText: text, committed: (text, 1283), tailRcid: { _ in 999 }), text)
        }
        // 終わりの空白の前が半角の英字・数字なら、今までどおり英字の決まり (1285。英字の語のあとに空白を入れて打つ形)
        for text in ["Zoom ", "Zoom  ", "Zoom　", "v2 "] {
            XCTAssertEqual(HaniWordLeftPos.startRcid(leftText: text, committed: nil, tailRcid: noTail), CIDData.一般名詞.cid, text)
        }
        // 閉じかっこのあとは今までどおり左からつなぐ (「〜」が のように助詞が続く)
        for text in ["「雨」", "『本』", "（注）", "(memo)"] {
            XCTAssertEqual(HaniWordLeftPos.startRcid(leftText: text, committed: nil, tailRcid: noTail), CIDData.一般名詞.cid, text)
        }
        // 漢字・カタカナ・英字・数字で終わる左は 名詞・一般
        for text in ["紙", "カメラ", "Slack", "3"] {
            XCTAssertEqual(HaniWordLeftPos.startRcid(leftText: text, committed: nil, tailRcid: noTail), CIDData.一般名詞.cid, text)
        }
        // ひらがな・、で終わる左は、その並びを引いた品詞 (引けなければ文頭から)
        XCTAssertEqual(HaniWordLeftPos.tailKey("雨がふった"), "がふった")
        XCTAssertEqual(HaniWordLeftPos.tailKey("きょうはあめがふった"), "あめがふった")
        XCTAssertEqual(HaniWordLeftPos.tailKey("雨、"), "、")
        XCTAssertEqual(HaniWordLeftPos.startRcid(leftText: "雨がふった", committed: nil, tailRcid: { $0 == "がふった" ? 999 : nil }), 999)
        XCTAssertNil(HaniWordLeftPos.startRcid(leftText: "雨がふった", committed: nil, tailRcid: noTail))
        // 確定した語の覚えが左の終わりに合えば、それを先に使う
        XCTAssertEqual(HaniWordLeftPos.startRcid(leftText: "きょうの会議", committed: ("会議", 1283), tailRcid: noTail), 1283)
        XCTAssertEqual(HaniWordLeftPos.startRcid(leftText: "きょうの会議", committed: ("資料", 1283), tailRcid: noTail), CIDData.一般名詞.cid)
    }

    func testGate() {
        // 左からの最初の語が助詞 (147〜368) なら左から
        XCTAssertTrue(HaniWordLeftPos.gate(leftFirst: (200, "ニ", -5), starterConnection: -10) { nil })
        // 文頭からのつながりが -6 より良い語 (名詞など) なら文頭から
        XCTAssertFalse(HaniWordLeftPos.gate(leftFirst: (1285, "マエ", -8), starterConnection: -2) { nil })
        // それ以外は、文頭からの最初の語と読み・大きな品詞が同じなら語そのものの点の良いほう
        XCTAssertFalse(HaniWordLeftPos.gate(leftFirst: (600, "カク", -9), starterConnection: -8) { (610, "カク", -7) })
        XCTAssertTrue(HaniWordLeftPos.gate(leftFirst: (600, "カク", -7), starterConnection: -8) { (610, "カク", -9) })
    }

    private func roman(_ keys: String) -> ComposingText {
        var c = ComposingText()
        for key in keys {
            c.insertAtCursorPosition(String(key), inputStyle: .roman2kana)
        }
        return c
    }

    /// キーボードの requestCandidatesFromLeftWord と同じ手順の、辞書だけの 1 番目 (読みが同じ最初)
    private func leftWordFirst(_ converter: KanaKanjiConverter, left: String, keys: String, options: ConvertRequestOptions) -> String {
        let input = self.roman(keys)
        let start = HaniWordLeftPos.startRcid(leftText: left, committed: nil) { key in
            var composing = ComposingText()
            composing.insertAtCursorPosition(key, inputStyle: .direct)
            converter.updateLeftContext(rcid: nil)
            let rcid = converter.requestCandidates(composing, options: options).mainResults.first { $0.text == key }?.data.last?.rcid
            converter.stopComposition()
            return rcid
        }
        converter.updateLeftContext(rcid: nil)
        let bos = converter.requestCandidates(input, options: options).mainResults
        converter.stopComposition()
        guard let start, let bosFirst = HaniWordCandidates.firstExactReading(bos, reading: input.convertTarget) else {
            return HaniWordCandidates.firstExactReading(bos, reading: input.convertTarget)?.text ?? "-"
        }
        converter.updateLeftContext(rcid: start)
        let converted = converter.requestCandidates(input, options: options).mainResults
        converter.stopComposition()
        converter.updateLeftContext(rcid: nil)
        guard let leftFirst = HaniWordCandidates.firstExactReading(converted, reading: input.convertTarget), let first = leftFirst.data.first,
              let bosHead = bosFirst.data.first else {
            return bosFirst.text
        }
        let useLeft = HaniWordLeftPos.gate(leftFirst: (first.lcid, first.ruby, first.value()), starterConnection: converter.connectionValue(CIDData.BOS.cid, first.lcid)) {
            (bosHead.lcid, bosHead.ruby, bosHead.value())
        }
        return useLeft ? leftFirst.text : bosFirst.text
    }

    func testParticleHeadContinuations() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("haniword_leftpos_tests", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let options = ConvertRequestOptions(
            N_best: 10, requireJapanesePrediction: .autoMix, requireEnglishPrediction: .autoMix, keyboardLanguage: .ja_JP,
            englishCandidateInRoman2KanaInput: true, fullWidthRomanCandidate: true, halfWidthKanaCandidate: true,
            learningType: .nothing, maxMemoryCount: 0, memoryDirectoryURL: directory, sharedContainerURL: directory,
            textReplacer: .empty, specialCandidateProviders: [], metadata: nil
        )
        let converter = KanaKanjiConverter.withDefaultDictionary()
        // 頭が助詞: 文頭から変換すると名詞に取られていた組が、左の語の品詞からつないで直る
        XCTAssertEqual(self.leftWordFirst(converter, left: "紙", keys: "nikaku", options: options), "に書く")
        XCTAssertEqual(self.leftWordFirst(converter, left: "カメラ", keys: "demiru", options: options), "で見る")
        XCTAssertEqual(self.leftWordFirst(converter, left: "部屋", keys: "nikaeru", options: options), "に帰る")
        // 頭が名詞: 見分けで文頭から変換し直し、替わらない
        XCTAssertEqual(self.leftWordFirst(converter, left: "駅", keys: "maenomise", options: options), "前の店")
        XCTAssertEqual(self.leftWordFirst(converter, left: "今日", keys: "tenkigaii", options: options), "天気がいい")
        XCTAssertEqual(self.leftWordFirst(converter, left: "明日", keys: "gakkou", options: options), "学校")
        // 閉じかっこのあとは今までどおり左からつなぐ (頭が助詞の続き)
        XCTAssertEqual(self.leftWordFirst(converter, left: "「紙」", keys: "nikaku", options: options), "に書く")
        // 英字の語＋空白のあとは、空白の無いときと同じく左からつなぐ。日本語＋空白のあとは文頭から
        XCTAssertEqual(self.leftWordFirst(converter, left: "Zoom ", keys: "demiru", options: options),
                       self.leftWordFirst(converter, left: "Zoom", keys: "demiru", options: options))
        XCTAssertEqual(self.leftWordFirst(converter, left: "雨　", keys: "nomimono", options: options),
                       HaniWordCandidates.firstExactReading(converter.requestCandidates(self.roman("nomimono"), options: options).mainResults, reading: "のみもの")?.text)
        converter.stopComposition()
        // 開きかっこのあとは文頭から (頭の の・に を左からつながない)
        for (left, keys) in [("「", "nomimono"), ("『", "norimono"), ("（", "notihodo")] {
            XCTAssertEqual(self.leftWordFirst(converter, left: left, keys: keys, options: options),
                           HaniWordCandidates.firstExactReading(converter.requestCandidates(self.roman(keys), options: options).mainResults,
                                                                reading: self.roman(keys).convertTarget)?.text, left + keys)
            converter.stopComposition()
        }
        // 頭が助詞で、続きが動詞・形容詞: 助詞だけの頭の文節に意味の連接を払わせない・動詞の活用の行の控え (変換器の RegisteredNode・ConjugationRowBackoff) で直る組
        XCTAssertEqual(self.leftWordFirst(converter, left: "試合", keys: "nikatimasu", options: options), "に勝ちます")
        XCTAssertEqual(self.leftWordFirst(converter, left: "冬", keys: "hasamui", options: options), "は寒い")
        // 前から合っていた組は替わらない
        XCTAssertEqual(self.leftWordFirst(converter, left: "返事", keys: "womatu", options: options), "を待つ")
        XCTAssertEqual(self.leftWordFirst(converter, left: "川", keys: "deoyogu", options: options), "で泳ぐ")
        XCTAssertEqual(self.leftWordFirst(converter, left: "今度", keys: "haitatu", options: options), "配達")
        XCTAssertEqual(self.leftWordFirst(converter, left: "駅", keys: "toutyaku", options: options), "到着")
        // 文の区切りのあとは今までどおり文頭から
        XCTAssertEqual(self.leftWordFirst(converter, left: "紙。", keys: "nikaku", options: options),
                       HaniWordCandidates.firstExactReading(converter.requestCandidates(self.roman("nikaku"), options: options).mainResults, reading: "にかく")?.text)
    }
}
