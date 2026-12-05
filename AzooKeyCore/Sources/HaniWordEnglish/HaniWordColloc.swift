//
//  HaniWordColloc.swift
//  HaniWord: 前後の語との組み合わせの回数で、同音の字を選び直す (Windows 版の変換サーバーの colloc と right_context と同じ決まり)。
//
//  表 (Tables/colloc_choices.tsv。版と出どころは Tables/DATA_SOURCES.txt): 同じ読みの語が同じ文脈に来る回数を数え、いちばん多い表記 (10 回以上) と、
//  その 1/10 より多く出る近い表記 (どちらも正しい書き方) を持つ。行は 読み<TAB>文脈の種類<TAB>文脈<TAB>選ぶ表記<TAB>回数<TAB>近い表記 で、
//  頭の 3 つの欄の UTF-8 のバイトの順に並ぶ (読み込まずに二分探索で引く)。文脈は次の 4 つ:
//    R1 すぐ後ろの内容語・R2 すぐ後ろの格助詞＋内容語・L1 すぐ前の内容語・L2 前の内容語＋格助詞
//  変換で選んだ語の並びで、語の前後がこの文脈に当たり、当たった文脈のどれも今の語を支えず (選ぶ表記でも近い表記でもない)、選ぶ表記がどれも同じで、
//  辞書に同じ読みのその表記の語があるときだけ替える。替えない語: 学習した語・固有名詞の品詞の語 (替える前・替えたあと)。
//  外側の文脈 (入力欄の左の字の終わりの語・カーソルの右の字の頭の語) は、辞書だけの変換でだけ使う。右の字は設定がオンのときだけ
//

import Foundation
import KanaKanjiConverterModule

public struct HaniWordCollocChoice: Equatable, Sendable {
    public var word: String
    public var count: Int
    /// 近い表記 (いちばん多い表記の 1/10 より多く出る別の表記。替えない)
    public var close: Set<String> = []

    public init(word: String, count: Int, close: Set<String> = []) {
        self.word = word
        self.count = count
        self.close = close
    }
}

/// 表。字のまま (ファイルを写像した Data のまま) 持って二分探索で引く
public struct HaniWordCollocTable: Sendable {
    /// 表の字 (UTF-8)。0 から数える
    private(set) var data = Data()
    /// 頭の # の行を飛ばした、本文の始まり
    private(set) var bodyStart = 0
    public var isEmpty: Bool { bodyStart >= data.count }

    public init(bytes: [UInt8] = []) {
        self.init(data: Data(bytes))
    }

    public init(data: Data) {
        // 切り出した Data は startIndex が 0 でないので、0 から数える Data にする
        let data = data.startIndex == 0 ? data : Data(data)
        // Git LFS の指し示しのファイル (中身を取ってこなかった表) は空の表にする
        if data.starts(with: Array("version https://git-lfs".utf8)) {
            self.data = Data()
            self.bodyStart = 0
            return
        }
        self.data = data
        self.bodyStart = data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> Int in
            var at = 0
            while at < bytes.count && bytes[at] == UInt8(ascii: "#") {
                guard let newline = bytes[at...].firstIndex(of: UInt8(ascii: "\n")) else {
                    return bytes.count
                }
                at = newline + 1
            }
            return at
        }
    }

    /// 読み<TAB>文脈の種類<TAB>文脈 の行の選ぶ表記 (無ければ nil)
    public func choice(_ key: String) -> HaniWordCollocChoice? {
        let want = Array(key.utf8) + [UInt8(ascii: "\t")]
        let start = self.bodyStart
        return self.data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> HaniWordCollocChoice? in
            var lo = start, hi = bytes.count
            while lo < hi {
                let mid = (lo + hi) / 2
                var lineStart = mid
                while lineStart > lo && bytes[lineStart - 1] != UInt8(ascii: "\n") {
                    lineStart -= 1
                }
                var end = lineStart
                while end < bytes.count && bytes[end] != UInt8(ascii: "\n") {
                    end += 1
                }
                // 行の頭の 3 つの欄 (と次の TAB) を、探す鍵と比べる
                var tabs = 0, keyEnd = lineStart
                while keyEnd < end && tabs < 3 {
                    if bytes[keyEnd] == UInt8(ascii: "\t") {
                        tabs += 1
                    }
                    keyEnd += 1
                }
                let lineKey = bytes[lineStart ..< keyEnd]
                if lineKey.elementsEqual(want) {
                    return HaniWordColloc.parseChoice(Array(bytes[keyEnd ..< end]))
                }
                if lineKey.lexicographicallyPrecedes(want) {
                    lo = end + 1
                } else {
                    hi = lineStart
                }
            }
            return nil
        }
    }
}

/// 外側の文脈 (左の文脈の終わり・右の字) の候補。表の鍵の 文脈の種類<TAB>文脈 の候補を、先に試すものから並べたもの
public struct HaniWordCollocOuter: Equatable, Sendable {
    /// 候補の最初の語の前 (L1 の語・L2 の 語|格助詞)
    public var left: [String] = []
    /// 左の文脈の終わりの語 (候補の最初が格助詞のとき、その次の語の L2 に使う)
    public var leftWords: [String] = []
    /// 候補の最後の語の後ろ (R1 の語・R2 の 格助詞|語)
    public var right: [String] = []
    /// 右の字の頭の語 (候補の最後が格助詞のとき、その前の語の R2 に使う)
    public var rightWords: [String] = []

    public init() {}

    public var isEmpty: Bool { left.isEmpty && leftWords.isEmpty && right.isEmpty && rightWords.isEmpty }
}

public enum HaniWordColloc {
    /// 行の後ろの 3 つの欄 (選ぶ表記<TAB>回数<TAB>近い表記)
    static func parseChoice(_ tail: [UInt8]) -> HaniWordCollocChoice? {
        let f = String(decoding: tail, as: UTF8.self).split(separator: "\t", omittingEmptySubsequences: false)
        guard f.count == 3, !f[0].isEmpty, let n = Int(f[1]) else {
            return nil
        }
        // 近い表記: 表記:回数 を , でつないだもの (空なら無し)
        let close = Set(f[2].split(separator: ",").compactMap { item in item.split(separator: ":").first.map(String.init) })
        return HaniWordCollocChoice(word: String(f[0]), count: n, close: close)
    }

    /// 字の表から作る (試験のため)。形の合わない行を捨て、鍵の順に並べ直す
    public static func parseTable(_ text: String) -> HaniWordCollocTable {
        var lines: [[UInt8]] = []
        for line in text.split(whereSeparator: \.isNewline) where !line.hasPrefix("#") {
            let f = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard f.count == 6, ["R1", "R2", "L1", "L2"].contains(f[1]), Int(f[4]) != nil,
                  !f[0].isEmpty, !f[2].isEmpty, !f[3].isEmpty else {
                continue
            }
            lines.append(Array(line.utf8))
        }
        func key(_ line: [UInt8]) -> ArraySlice<UInt8> {
            var tabs = 0, at = 0
            while at < line.count && tabs < 3 {
                if line[at] == UInt8(ascii: "\t") {
                    tabs += 1
                }
                at += 1
            }
            return line[..<at]
        }
        lines.sort { key($0).lexicographicallyPrecedes(key($1)) }
        return HaniWordCollocTable(bytes: Array(lines.joined(separator: [UInt8(ascii: "\n")])) + (lines.isEmpty ? [] : [UInt8(ascii: "\n")]))
    }

    static let caseParticles: Set<String> = ["を", "に", "が", "で", "と", "へ", "から", "より"]

    /// 数詞 (1295) と接尾の語 (接尾・助数詞・接尾の特殊など 1297〜1305)。文脈の語にしない
    static func isNumeralOrSuffix(_ e: DicdataElement) -> Bool {
        [e.lcid, e.rcid].contains { $0 == CIDData.数.cid || (1297 ... 1305).contains($0) }
    }

    /// 固有名詞の品詞の語 (固有名詞・人名・組織・地名: 1288〜1293)
    static func isProperNoun(_ e: DicdataElement) -> Bool {
        (1288 ... 1293).contains(e.lcid) || (1288 ... 1293).contains(e.rcid)
    }

    /// 文脈にする内容語か (助詞・助動詞・記号・数字・英字でない、漢字かかなを含む語)
    static func isContent(_ e: DicdataElement) -> Bool {
        guard !CIDData.isJoshi(cid: e.lcid), !(369 ... 554).contains(e.lcid), e.lcid != 1317, !Self.isNumeralOrSuffix(e) else {
            return false
        }
        return e.word.unicodeScalars.contains { (0x3041 ... 0x30FA).contains($0.value) || (0x4E00 ... 0x9FFF).contains($0.value) || $0.value == 0x3005 }
    }

    /// 語の並びの i 番目の語の文脈 (表の鍵の 文脈の種類<TAB>文脈 の部分)
    static func contexts(_ data: [DicdataElement], at i: Int) -> [String] {
        var out: [String] = []
        if i + 1 < data.count {
            let a = data[i + 1]
            if Self.caseParticles.contains(a.word) && CIDData.isJoshi(cid: a.lcid) {
                if i + 2 < data.count, Self.isContent(data[i + 2]) {
                    out.append("R2\t\(a.word)|\(data[i + 2].word)")
                }
            } else if Self.isContent(a) {
                out.append("R1\t\(a.word)")
            }
        }
        if i >= 1 {
            let b = data[i - 1]
            if Self.caseParticles.contains(b.word) && CIDData.isJoshi(cid: b.lcid) {
                if i >= 2, Self.isContent(data[i - 2]) {
                    out.append("L2\t\(data[i - 2].word)|\(b.word)")
                }
            } else if Self.isContent(b) {
                out.append("L1\t\(b.word)")
            }
        }
        return out
    }

    /// 語の かけら (助詞と語が 1 語になった語は、助詞と語に分けて見る)
    struct Piece {
        /// かけらの語 (分けたときは、助詞の側は左右とも助詞の品詞、語の側は元の語の 語の側の品詞)
        var element: DicdataElement
        /// 元の語の並びの何番目か
        var index: Int
        /// 元の語の中で、このかけらの前と後ろの字 (分けていなければ空)
        var head = ""
        var tail = ""
    }

    static let splitParticles = ["から", "より", "を", "に", "が", "で", "と", "へ", "の", "は", "も"]

    static func katakana(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.map { (0x3041 ... 0x3096).contains($0.value) ? Unicode.Scalar($0.value + 0x60)! : $0 }))
    }

    /// 語の並びを かけら に分ける。頭が助詞 (左の品詞が助詞) で後ろに語が続く 1 語は 助詞 | 語、終わりが助詞 (右の品詞が助詞) の 1 語は 語 | 助詞
    static func pieces(_ data: [DicdataElement]) -> [Piece] {
        var out: [Piece] = []
        for (i, e) in data.enumerated() {
            if CIDData.isJoshi(cid: e.lcid), !CIDData.isJoshi(cid: e.rcid),
               let p = Self.splitParticles.first(where: { e.word.hasPrefix($0) && e.word.count > $0.count && e.ruby.hasPrefix(Self.katakana($0)) }) {
                let ruby = Self.katakana(p)
                out.append(Piece(element: DicdataElement(word: p, ruby: ruby, lcid: e.lcid, rcid: e.lcid, mid: e.mid, value: e.value()), index: i, tail: String(e.word.dropFirst(p.count))))
                out.append(Piece(element: DicdataElement(word: String(e.word.dropFirst(p.count)), ruby: String(e.ruby.dropFirst(ruby.count)), lcid: e.rcid, rcid: e.rcid, mid: e.mid, value: e.value()),
                                 index: i, head: p))
                continue
            }
            if CIDData.isJoshi(cid: e.rcid), !CIDData.isJoshi(cid: e.lcid),
               let p = Self.splitParticles.first(where: { e.word.hasSuffix($0) && e.word.count > $0.count && e.ruby.hasSuffix(Self.katakana($0)) }) {
                let ruby = Self.katakana(p)
                out.append(Piece(element: DicdataElement(word: String(e.word.dropLast(p.count)), ruby: String(e.ruby.dropLast(ruby.count)), lcid: e.lcid, rcid: e.lcid, mid: e.mid, value: e.value()),
                                 index: i, tail: p))
                out.append(Piece(element: DicdataElement(word: p, ruby: ruby, lcid: e.rcid, rcid: e.rcid, mid: e.mid, value: e.value()), index: i, head: String(e.word.dropLast(p.count))))
                continue
            }
            out.append(Piece(element: e, index: i))
        }
        return out
    }

    // MARK: - 外側の文脈 (左の文脈の終わりの語・カーソルの右の字)

    private static func isKanji(_ c: Character) -> Bool {
        c.unicodeScalars.allSatisfy { (0x4E00 ... 0x9FFF).contains($0.value) || (0x3400 ... 0x4DBF).contains($0.value) || [0x3005, 0x3006, 0x30F6].contains($0.value) }
    }

    private static func isHiragana(_ c: Character) -> Bool {
        c.unicodeScalars.allSatisfy { (0x3041 ... 0x3096).contains($0.value) }
    }

    private static func isKatakana(_ c: Character) -> Bool {
        c.unicodeScalars.allSatisfy { (0x30A1 ... 0x30FA).contains($0.value) || $0.value == 0x30FC }
    }

    private static let kanjiNumerals = Set("〇一二三四五六七八九十百千万億兆")

    /// 字の並びの頭の語の候補 (長いほうから): 漢字の並び＋送り仮名 2・1・0 字、カタカナの並び。かなで始まる・数詞だけの漢字の並びは無し
    static func leadingWords(_ text: Substring) -> [String] {
        guard let first = text.first else {
            return []
        }
        if Self.isKatakana(first) {
            return [String(text.prefix(while: Self.isKatakana))]
        }
        guard Self.isKanji(first) else {
            return []
        }
        let kanji = text.prefix(while: Self.isKanji)
        if kanji.allSatisfy({ Self.kanjiNumerals.contains($0) }) {
            return []
        }
        let kana = text.dropFirst(kanji.count).prefix(while: Self.isHiragana)
        return (0 ... min(2, kana.count)).reversed().map { String(kanji) + String(kana.prefix($0)) }
    }

    /// 字の並びの終わりの語の候補: 漢字の並び＋その後ろのかな (3 字まで) 全部、カタカナの並び。数詞だけの漢字の並びは無し
    static func trailingWords(_ text: Substring) -> [String] {
        guard let last = text.last else {
            return []
        }
        if Self.isKatakana(last) {
            return [String(text.reversed().prefix(while: Self.isKatakana).reversed())]
        }
        let kana = text.reversed().prefix(while: Self.isHiragana)
        guard kana.count <= 3 else {
            return []
        }
        let kanji = text.dropLast(kana.count).reversed().prefix(while: Self.isKanji)
        guard !kanji.isEmpty, !kanji.allSatisfy({ Self.kanjiNumerals.contains($0) }) else {
            return []
        }
        return [String(kanji.reversed()) + String(kana.reversed())]
    }

    private static let caseParticlesLongestFirst = Self.caseParticles.sorted { $0.count > $1.count }

    /// 左の文脈・右の字から、外側の文脈の候補を作る
    public static func outerContexts(left: String, right: String, useLeft: Bool, useRight: Bool) -> HaniWordCollocOuter {
        var out = HaniWordCollocOuter()
        if useRight, !right.isEmpty {
            let r = Substring(right)
            if let p = Self.caseParticlesLongestFirst.first(where: { r.hasPrefix($0) }) {
                out.right = Self.leadingWords(r.dropFirst(p.count)).map { "R2\t\(p)|\($0)" }
            } else {
                out.right = Self.leadingWords(r).map { "R1\t\($0)" }
            }
            out.rightWords = Self.leadingWords(r)
        }
        if useLeft, !left.isEmpty {
            let l = Substring(left)
            if let p = Self.caseParticlesLongestFirst.first(where: { l.hasSuffix($0) }), !Self.trailingWords(l.dropLast(p.count)).isEmpty {
                out.left = Self.trailingWords(l.dropLast(p.count)).map { "L2\t\($0)|\(p)" }
            } else {
                out.left = Self.trailingWords(l).map { "L1\t\($0)" }
            }
            out.leftWords = Self.trailingWords(l)
        }
        return out
    }

    /// 候補の k 番目のかけらに足す外側の文脈 (表の鍵の 文脈の種類<TAB>文脈 の候補。表にある最初のものを使う)
    static func outerKeys(_ outer: HaniWordCollocOuter, pieces: [DicdataElement], at k: Int) -> [[String]] {
        var keys: [[String]] = []
        let isCaseParticle: (DicdataElement) -> Bool = { Self.caseParticles.contains($0.word) && CIDData.isJoshi(cid: $0.lcid) }
        if k == pieces.count - 1, !outer.right.isEmpty {
            keys.append(outer.right)
        }
        if k == pieces.count - 2, isCaseParticle(pieces[k + 1]), !outer.rightWords.isEmpty {
            keys.append(outer.rightWords.map { "R2\t\(pieces[k + 1].word)|\($0)" })
        }
        if k == 0, !outer.left.isEmpty {
            keys.append(outer.left)
        }
        if k == 1, isCaseParticle(pieces[0]), !outer.leftWords.isEmpty {
            keys.append(outer.leftWords.map { "L2\t\($0)|\(pieces[0].word)" })
        }
        return keys
    }

    // MARK: - 選び直し

    /// 語の並びの同音の語を、表の文脈で選ぶ表記に替えた並び。lookup は 読み・表記 → 辞書の語 (無ければ nil)、keep は替えない語。替える所が無ければ nil
    public static func choosing(_ data: [DicdataElement], table: HaniWordCollocTable, lookup: (String, String) -> DicdataElement?,
                                keep: (DicdataElement) -> Bool, singleCharacter: Bool = true, outer: HaniWordCollocOuter = HaniWordCollocOuter()) -> [DicdataElement]? {
        var out = data
        var changed = false
        let pieces = Self.pieces(data)
        let pieceElements = pieces.map(\.element)
        for (k, piece) in pieces.enumerated() {
            let e = piece.element
            let i = piece.index
            guard e.word.unicodeScalars.contains(where: { (0x4E00 ... 0x9FFF).contains($0.value) }),
                  singleCharacter || e.word.count > 1, !Self.isProperNoun(e) else {
                continue
            }
            var choices = Self.contexts(pieceElements, at: k).compactMap { table.choice("\(e.ruby)\t\($0)") }
            for alternatives in Self.outerKeys(outer, pieces: pieceElements, at: k) {
                if let hit = alternatives.lazy.compactMap({ table.choice("\(e.ruby)\t\($0)") }).first {
                    choices.append(hit)
                }
            }
            // 当たった文脈のどれかが今の語を支える (選ぶ表記か近い表記) なら替えない
            guard !choices.isEmpty, !choices.contains(where: { $0.word == e.word || $0.close.contains(e.word) }) else {
                continue
            }
            let words = Set(choices.map(\.word))
            guard words.count == 1, let word = words.first, !keep(e), !keep(data[i]) else {
                continue
            }
            guard singleCharacter || word.count > 1,
                  let better = lookup(e.ruby, word), better.word == word, better.ruby == e.ruby, !keep(better), !Self.isProperNoun(better) else {
                continue
            }
            if piece.head.isEmpty && piece.tail.isEmpty {
                out[i] = DicdataElement(word: word, ruby: e.ruby, lcid: better.lcid, rcid: better.rcid, mid: better.mid, value: e.value())
            } else {
                // 助詞と 1 語になった語の中の語を替えたときは、元の 1 語の形のまま
                let original = data[i]
                out[i] = DicdataElement(word: piece.head + word + piece.tail, ruby: original.ruby, lcid: original.lcid, rcid: original.rcid, mid: original.mid, value: original.value())
            }
            changed = true
        }
        return changed ? out : nil
    }

    /// 候補に choosing をかけた候補 (替える所が無ければ nil)。dictionaryOnly のときだけ 1 字の語も替え、外側の文脈を使う
    public static func chosen(_ candidate: Candidate, table: HaniWordCollocTable, dictionaryOnly: Bool, outer: HaniWordCollocOuter,
                              lookup: (String, String) -> DicdataElement?) -> Candidate? {
        guard !table.isEmpty else {
            return nil
        }
        let keep: (DicdataElement) -> Bool = { $0.metadata.contains(.isLearned) }
        guard let data = Self.choosing(candidate.data, table: table, lookup: lookup, keep: keep, singleCharacter: dictionaryOnly,
                                       outer: dictionaryOnly ? outer : HaniWordCollocOuter()) else {
            return nil
        }
        var fixed = candidate
        fixed.text = data.map(\.word).joined()
        fixed.data = data
        return fixed
    }

    // MARK: - 表の読み込み

    /// 表を裏で写像して読み、はじめて使うときに読み終わるのを待つ
    public final class Loader: @unchecked Sendable {
        private let done = DispatchSemaphore(value: 0)
        private var table = HaniWordCollocTable()

        public init(url: URL?) {
            DispatchQueue.global(qos: .utility).async { [self] in
                if let url, let data = try? Data(contentsOf: url, options: [.alwaysMapped]) {
                    self.table = HaniWordCollocTable(data: data)
                }
                self.done.signal()
            }
        }

        /// 読み終わっていれば表、まだなら nil (待たない)
        public func tableIfReady() -> HaniWordCollocTable? {
            guard self.done.wait(timeout: .now()) == .success else {
                return nil
            }
            self.done.signal()
            return self.table
        }
    }

    /// 表の置き場 (HaniWordEnglish の Tables の中)
    public static var tableURL: URL? {
        #if HANIWORD_TABLES_FROM_ENV
        return ProcessInfo.processInfo.environment["HANIWORD_TABLES"].map { URL(fileURLWithPath: $0).appendingPathComponent("colloc_choices.tsv") }
        #else
        return Bundle.module.url(forResource: "Tables", withExtension: nil)?.appendingPathComponent("colloc_choices.tsv")
        #endif
    }
}
