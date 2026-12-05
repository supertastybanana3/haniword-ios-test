//
//  HaniWordInsertionJoin.swift
//  HaniWord: かなで書いた語の途中に短い読みを差し込んだときの、辞書だけの変換 (Windows 版の変換サーバーの insertion_join と同じ決まり)。
//  読みだけを文頭として変換すると、1 字・2 字の読みが漢字 1 字になりやすい。左の文脈の終わりのかなとつなげて引き、語の途中ならかなのまま出す。
//
//  条件: 読みが 3 字以下のひらがな、左の文脈の終わりのかなの並び (ひらがなだけかカタカナだけ) が 2 字以上、右の文脈 (カーソルの右の字) が
//  空か左と同じ字の種類のかなで始まる (語の途中に差し込んだ形。漢字の送り仮名・1 字の助詞のあと・右が漢字の所は今までどおり)。
//  - カタカナ: 右もカタカナなら、読みをカタカナで出す。右がカタカナでなければ、左のかなと読みをつなげて引き、左のまま始まって後ろがカタカナなら、それを出す
//  - ひらがな: 左のかなと読みをつなげて引き、左のかなのまま始まって後ろがひらがななら、それを出す。後ろに漢字が出るなら今までどおり。
//    左のかなが別の字になったなら、語の途中とみて読みをかなで出す。ただし左のかなだけの変換の終わりが助詞・助動詞・連体詞なら、そこが語の切れ目
//    なので今までどおり
//

import Foundation
import KanaKanjiConverterModule

public enum HaniWordInsertionJoin {
    /// 読みの長さの上限
    public static let maxReading = 3
    /// 左の終わりのかなの並びの長さの上限と下限 (1 字は漢字の送り仮名か助詞のことが多い)
    public static let maxTail = 8
    public static let minTail = 2
    /// 右の文脈は最初の改行より前の、頭から 20 字まで
    public static let rightMaxCharacters = 20
    /// 助詞・助動詞の品詞の番号の範囲 (変換器の品詞の表)
    public static let particleIDs = 147 ... 549
    /// 連体詞の品詞の番号
    public static let adnominalID = 1315

    public enum Script: Equatable, Sendable {
        case hiragana, katakana
    }

    /// 辞書だけの変換の 1 番目 (読み全体に合う物)。表記と、終わりの語の右の品詞の番号 (語の終わりの品詞。助詞と 1 語になった語 (遠くの) は助詞の側)
    public struct Converted: Equatable, Sendable {
        public var text: String
        public var lastRightID: Int

        public init(text: String, lastRightID: Int) {
            self.text = text
            self.lastRightID = lastRightID
        }
    }

    /// 右の文脈を、最初の改行より前の頭から 20 字までに
    public static func trimmedRight(_ text: String) -> String {
        String(text.prefix { $0 != "\n" && $0 != "\r" }.prefix(Self.rightMaxCharacters))
    }

    static func isHiraganaLetter(_ c: Character) -> Bool {
        c.unicodeScalars.allSatisfy { (0x3041 ... 0x3096).contains($0.value) || $0.value == 0x30FC }
    }

    static func isKatakanaLetter(_ c: Character) -> Bool {
        c.unicodeScalars.allSatisfy { (0x30A1 ... 0x30FA).contains($0.value) || $0.value == 0x30FC }
    }

    /// 左の文脈の終わりの、ひらがなだけかカタカナだけの並び (長音の ー はどちらにも入る。字の種類は ー でない最後の字で決める)
    public static func trailingKanaRun(_ context: String) -> (text: String, script: Script)? {
        guard let last = context.last(where: { $0 != "ー" }) else {
            return nil
        }
        let script: Script
        if last.unicodeScalars.allSatisfy({ (0x3041 ... 0x3096).contains($0.value) }) {
            script = .hiragana
        } else if last.unicodeScalars.allSatisfy({ (0x30A1 ... 0x30FA).contains($0.value) }) {
            script = .katakana
        } else {
            return nil
        }
        let belongs: (Character) -> Bool = { script == .hiragana ? Self.isHiraganaLetter($0) : Self.isKatakanaLetter($0) }
        var characters: [Character] = []
        for character in context.reversed() {
            guard belongs(character), characters.count < Self.maxTail else {
                break
            }
            characters.append(character)
        }
        let run = String(characters.reversed())
        return run.isEmpty ? nil : (run, script)
    }

    static func hiragana(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.map { s in
            (0x30A1 ... 0x30F6).contains(s.value) ? Unicode.Scalar(s.value - 0x60)! : s
        }))
    }

    static func katakana(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.map { s in
            (0x3041 ... 0x3096).contains(s.value) ? Unicode.Scalar(s.value + 0x60)! : s
        }))
    }

    /// 差し込んだ短い読みを出す表記 (かな)。条件に合わなければ nil (今までどおり変換する)。
    /// convert は、ひらがなの読み全体を辞書だけで変換した 1 番目 (無ければ nil)
    public static func insertedKana(reading: String, left: String, right: String, convert: (String) -> Converted?) -> String? {
        guard !reading.isEmpty, reading.count <= Self.maxReading, reading.allSatisfy(Self.isHiraganaLetter),
              let (tail, script) = Self.trailingKanaRun(left), tail.count >= Self.minTail else {
            return nil
        }
        let right = Self.trimmedRight(right)
        let rightKatakana = right.first.map { Self.isKatakanaLetter($0) && $0 != "ー" } ?? false
        let rightHiragana = right.first.map { Self.isHiraganaLetter($0) && $0 != "ー" } ?? false
        // 右が空でなく、左と同じ字の種類のかなで始まらないなら、語の途中ではない (左がカタカナで右がひらがなの形は、つなげて見る)
        if !right.isEmpty && !(script == .katakana ? rightKatakana : rightHiragana) && !(script == .katakana && rightHiragana) {
            return nil
        }
        if script == .katakana && rightKatakana {
            return Self.katakana(reading)
        }
        let tailReading = script == .katakana ? Self.hiragana(tail) : tail
        guard let best = convert(tailReading + reading) else {
            return nil
        }
        if best.text.hasPrefix(tail) {
            // 左のかなのまま始まる: 後ろが左と同じ字の種類のかななら、それを出す (かなの語の続き)。漢字が出るなら今までどおり
            let part = String(best.text.dropFirst(tail.count))
            let sameScript = !part.isEmpty && part.allSatisfy { script == .katakana ? Self.isKatakanaLetter($0) : Self.isHiraganaLetter($0) }
            return sameScript ? part : nil
        }
        // 左のかなが別の字になった (かなで書いた語の途中)。カタカナは、右がカタカナでなければ今までどおり (上で見た形だけ)
        guard script == .hiragana else {
            return nil
        }
        // 左のかなだけの変換の終わりが助詞・助動詞・連体詞なら、そこが語の切れ目で読みは次の語の頭 (助詞と読みがつながって別の語になった形も)
        // なので、つなげない。終わりの品詞は右の品詞で見る (Windows 版は左の品詞。助詞と 1 語になった語 (遠くの) と連体詞 (小さな) を足した)
        if let tailBest = convert(tailReading), Self.particleIDs.contains(tailBest.lastRightID) || tailBest.lastRightID == Self.adnominalID {
            return nil
        }
        return reading
    }

    /// 変換の一覧から、読み全体に合う辞書の変換の 1 番目を選ぶ。変換器が足す「読みをそのままかな・カタカナにした候補」(1 語・固有名詞の品詞) は除く
    /// (短い読みでは、その候補が辞書の変換より前に来ることがある)
    public static func dictionaryBest(_ results: [Candidate], reading: String) -> Candidate? {
        let ruby = Self.katakana(reading)
        return results.first { candidate in
            guard HaniWordCandidates.reading(of: candidate) == ruby else {
                return false
            }
            let plain = candidate.data.count == 1 && candidate.data[0].lcid == CIDData.固有名詞.cid
                && (candidate.text == Self.hiragana(ruby) || candidate.text == ruby)
            return !plain
        }
    }

    /// 一覧の 1 番目を、かなの表記の候補 (読み全体) にする。一覧にあればそれを前へ、無ければ作る。どちらも覚えない (1 字のかなを強めない)
    public static func promote(_ results: inout [Candidate], kana: String, reading: String, inputCount: Int) {
        let ruby = Self.katakana(reading)
        var candidate: Candidate
        if let index = results.firstIndex(where: { $0.text == kana && HaniWordCandidates.reading(of: $0) == ruby }) {
            candidate = results.remove(at: index)
        } else {
            let value: PValue = -14.5
            candidate = Candidate(text: kana, value: value, composingCount: .inputCount(inputCount), lastMid: MIDData.一般.mid,
                                  data: [DicdataElement(word: kana, ruby: ruby, cid: CIDData.固有名詞.cid, mid: MIDData.一般.mid, value: value)])
        }
        candidate.isLearningTarget = false
        results.insert(candidate, at: 0)
    }
}
