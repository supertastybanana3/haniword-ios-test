//
//  HaniWordUnknownRescue.swift
//  HaniWord: 辞書に無い語の読みが、接頭詞の お・ご ＋ 別の語 や短い語の細切れの継ぎはぎになった 1 番の道を、区間ごとに 1 語のかな・カタカナに戻す
//  (辞書だけの変換の後ろの直し。Windows 版と同じ決まり)。
//  1 番の道を内容語の区間に切り、継ぎはぎの証拠 (E3s: 頭が お・ご の接頭詞で次が固有名詞・かなで打った数字の語・1 字の代わりの語、
//  E3n: 頭が お・ご の接頭詞で次が値の低い漢数字の語、E4: 短い語の細切れで値が低い) のある区間だけ、区間全体を 1 語の未知語とみた値と比べ、未知語の方が高ければ 1 語に替える。
//  格子の側の決まり (接頭詞のすぐ後ろにかなで打った数字の語をつながない) と組で使う
//

import KanaKanjiConverterModule

public enum HaniWordUnknownRescue {
    /// 切るときは false (試験の比べ用)
    nonisolated(unsafe) public static var isEnabled = true
    /// 未知語の値: -(base + perChar × min(字数, cap))、品詞は固有名詞 (1288)
    static let unknownBase: PValue = 13.5
    static let unknownPerChar: PValue = 1.5
    static let unknownLengthCap = 6
    /// E3n: 漢数字で始まる語の値がこれ以下のときだけ
    static let e3nValue: PValue = -11.0
    static let kanjiNumerals: Set<Character> = ["一", "二", "三", "四", "五", "六", "七", "八", "九", "十", "百", "千", "万", "億", "兆", "〇", "零"]
    /// E4: 区間の中の値 (語の値＋中のつながり) を字数で割った値がこれより低い
    static let fragmentPerChar: PValue = -4.0
    /// 区間の端から外す「ふつうの漢字の語」の値の下限
    static let trimValue: PValue = -11.5
    /// 区間を切る「安定した活用語」の値の下限
    static let stableVerbValue: PValue = -10.0
    static let unknownCid = 1288
    static let bosCid = 0
    static let eosCid = 1316
    /// 数接続でない接頭詞 (形容詞接続・動詞接続・名詞接続)
    public static let prefixCids: Set<Int> = [557, 559, 560]
    /// 語の頭に来ない字 (この字で始まる区間は見ない)
    static let badHeads: Set<Character> = ["ン", "ー", "ァ", "ィ", "ゥ", "ェ", "ォ", "ャ", "ュ", "ョ", "ッ", "ヮ"]
    /// 外来の手がかり (あれば表記はカタカナ)
    static let foreignCues = ["ー", "ヴ", "ファ", "フィ", "フェ", "フォ", "ティ", "ディ", "トゥ", "ドゥ", "ツァ", "ツィ", "ツェ", "ツォ", "シェ", "ジェ", "チェ", "ウィ", "ウェ", "ウォ"]

    /// 替えた形の表記 (外来の手がかりの無い区間)
    public enum Plain: Sendable {
        case hiragana
        case katakana
    }

    static func isDigit(_ scalar: Unicode.Scalar) -> Bool {
        (0x30 ... 0x39).contains(scalar.value) || (0xFF10 ... 0xFF19).contains(scalar.value)
    }

    /// かなで打った数字の語 (K): 表記の頭が半角の数字で、読みに数字が無い (サンコ → 3個)
    static func isKanaNumeral(_ e: DicdataElement) -> Bool {
        guard let head = e.word.unicodeScalars.first, (0x30 ... 0x39).contains(head.value) else {
            return false
        }
        return !e.ruby.unicodeScalars.contains(where: Self.isDigit)
    }

    /// 1 字の代わりの語 (F): 読み 1 字のカタカナを、ひらがな (値 -13)・カタカナ (値 -14) の固有名詞 (1288) にした語
    static func isFiller(_ e: DicdataElement) -> Bool {
        guard e.ruby.count == 1, e.lcid == 1288, e.value() == -13 || e.value() == -14, let c = e.ruby.unicodeScalars.first,
              (0x30A1 ... 0x30FC).contains(c.value) else {
            return false
        }
        return e.word == e.ruby || e.word == Self.hiragana(e.ruby)
    }

    /// カタカナをひらがなに (長音・ほかの字はそのまま)
    static func hiragana(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.map { scalar in
            (0x30A1 ... 0x30F6).contains(scalar.value) ? Unicode.Scalar(scalar.value - 0x60) ?? scalar : scalar
        }))
    }

    static func startsWithKanjiNumeral(_ text: String) -> Bool {
        text.first.map { Self.kanjiNumerals.contains($0) } ?? false
    }

    static func isProper(_ cid: Int) -> Bool {
        (1288 ... 1294).contains(cid)
    }

    static func isKatakanaOnly(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.allSatisfy { (0x30A1 ... 0x30F6).contains($0.value) || $0.value == 0x30FC }
    }

    static func hasKanji(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x4E00 ... 0x9FFF).contains($0.value) || $0.value == 0x3005 }
    }

    /// 区間を切る語 (区間に入れない)
    static func isCut(_ e: DicdataElement) -> Bool {
        if e.ruby.unicodeScalars.contains(where: Self.isDigit) {
            return true   // 数字キーで打った数
        }
        if Self.isFiller(e) || Self.isKanaNumeral(e) {
            return false
        }
        let l = e.lcid, r = e.rcid
        if (147 ... 556).contains(l) || (1 ... 10).contains(l) {
            return true   // 助詞・助動詞・接続詞・感動詞など・記号
        }
        if (147 ... 554).contains(r) {
            return true   // 内容語＋助詞の句の語
        }
        if ((561 ... 1280).contains(l) || (11 ... 146).contains(l)) && e.ruby.count >= 2 && e.value() > Self.stableVerbValue {
            return true   // 読み 2 字以上の安定した動詞・形容詞
        }
        if [558, 1281, 1282, 1315].contains(l) {
            return true   // 数接続の接頭詞・副詞・連体詞
        }
        return !Self.isKatakanaOnly(e.ruby)
    }

    /// 区間の端から外す語: 漢字を含む、ふつうの名詞 (1283〜1287)・名詞の接尾 (1297〜1305) で、読み 2 字以上・値が trimValue より上
    static func isGoodKanjiWord(_ e: DicdataElement) -> Bool {
        !Self.isKanaNumeral(e) && !Self.isFiller(e) && Self.hasKanji(e.word) && e.ruby.count >= 2 && e.value() > Self.trimValue
            && ((1283 ... 1287).contains(e.lcid) || (1297 ... 1305).contains(e.lcid))
    }

    /// 助詞などで始まり数接続でない接頭詞で終わる句の語 (の＋お) の、終わりの接頭詞の (読み, 表記)。
    /// isPrefixReading は、その読みの「左右とも数接続でない接頭詞の辞書の語」があるか
    static func prefixTail(_ e: DicdataElement, isPrefixReading: (String) -> Bool) -> (ruby: String, word: String)? {
        guard Self.prefixCids.contains(e.rcid), !Self.prefixCids.contains(e.lcid) else {
            return nil
        }
        for n in [2, 1] where e.ruby.count > n && e.word.count >= n {
            let tail = String(e.ruby.suffix(n))
            if isPrefixReading(tail) {
                return (tail, String(e.word.suffix(n)))
            }
        }
        return nil
    }

    /// 1 つの区間の語 (句の語から切り出した接頭詞は ruby・word・cid だけ)
    struct SpanWord {
        var word: String
        var ruby: String
        var lcid: Int
        var rcid: Int
        var value: PValue
        var isKanaNumeral: Bool
        var isFiller: Bool
    }

    /// 結果: 替えた語の並び (外来の手がかりの無い区間の表記が plain) と、当たった証拠の印 (E3s・E4) と区間の読み
    public struct Rescue: Sendable {
        public var data: [DicdataElement]
        public var evidences: [(evidence: String, reading: String)]
        public var text: String {
            self.data.map(\.word).joined()
        }
    }

    /// 1 番の候補の語の並びに救いを当てる。替える区間が無ければ nil。
    /// - leftRcid: 左の文脈の右の品詞 (無ければ文頭 0)
    /// - connection: 品詞の連接の値 (左の右の品詞, 右の左の品詞)
    /// - isPrefixReading: 読み (カタカナ) の、左右とも数接続でない接頭詞 (557・559・560) の辞書の語があるか
    /// - 学習の語・利用者辞書の語・登録した語を含む区間は替えない
    public static func rescue(_ words: [DicdataElement], leftRcid: Int?, plain: Plain, connection: (Int, Int) -> PValue,
                              isPrefixReading: (String) -> Bool) -> Rescue? {
        let n = words.count
        guard n >= 2 else {
            return nil
        }
        var out: [DicdataElement?] = words
        var evidences: [(evidence: String, reading: String)] = []
        var i = 0
        while i < n {
            var head: (ruby: String, word: String)?
            if Self.isCut(words[i]) {
                head = Self.prefixTail(words[i], isPrefixReading: isPrefixReading)
                if head == nil {
                    i += 1
                    continue
                }
            }
            var j = head != nil ? i + 1 : i
            while j < n && !Self.isCut(words[j]) {
                j += 1
            }
            var lo = head != nil ? i + 1 : i
            var hi = j
            while hi - lo >= 2 && Self.isGoodKanjiWord(words[hi - 1]) {
                hi -= 1
            }
            while head == nil && hi - lo >= 2 && Self.isGoodKanjiWord(words[lo]) {
                lo += 1
            }
            defer { i = max(j, i + 1) }
            guard lo < hi else {
                continue
            }
            let span = Array(words[lo ..< hi])
            // 学習の語・利用者辞書の語・登録した語を含む区間は替えない (句の語の側も)
            let protected: DicdataElementMetadata = [.isLearned, .isFromUserDictionary, .isUserRegistered]
            if span.contains(where: { !$0.metadata.intersection(protected).isEmpty })
                || (head != nil && !words[i].metadata.intersection(protected).isEmpty) {
                continue
            }
            var spanAll: [SpanWord] = []
            if let head {
                spanAll.append(SpanWord(word: head.word, ruby: head.ruby, lcid: 560, rcid: 560, value: -3.5, isKanaNumeral: false, isFiller: false))
            }
            spanAll += span.map { SpanWord(word: $0.word, ruby: $0.ruby, lcid: $0.lcid, rcid: $0.rcid, value: $0.value(),
                                           isKanaNumeral: Self.isKanaNumeral($0), isFiller: Self.isFiller($0)) }
            let reading = spanAll.map(\.ruby).joined()
            let length = reading.count
            let count = spanAll.count
            let fillers = spanAll.filter(\.isFiller).count
            let cue = Self.foreignCues.contains { reading.contains($0) }
            guard count >= 2, length >= 4 || (length == 3 && (fillers > 0 || cue)), let first = reading.first, !Self.badHeads.contains(first) else {
                continue
            }
            let values = spanAll.map(\.value)
            let lcids = spanAll.map(\.lcid)
            let inner = (0 ..< count - 1).map { connection(spanAll[$0].rcid, lcids[$0 + 1]) }
            // ふつうの複合語は見ない
            let normal = lcids.allSatisfy { $0 == 1285 || (1297 ... 1305).contains($0) || (561 ... 1280).contains($0) }
                && (values.min() ?? 0) > -9.5 && (inner.min() ?? 0) > -4.0
            guard !normal else {
                continue
            }
            var found: [String] = []
            let internalPerChar = (values.reduce(0, +) + inner.reduce(0, +)) / PValue(length)
            if Self.prefixCids.contains(lcids[0]) && (spanAll[0].ruby == "オ" || spanAll[0].ruby == "ゴ") {
                let next = spanAll[1]
                if Self.isProper(next.lcid) || next.isKanaNumeral || next.isFiller {
                    found.append("E3s")
                }
                // E3n: 次の語の表記が漢数字で始まり、読みに数字が無く、左の品詞が 数 (1295) でなく、値が e3nValue 以下
                // (格子の決まりで数字の語が外れたあとに来る「お・ご ＋ 値の低い漢数字の語」。数＋助数詞の語・よく使う語は当てない)
                if Self.startsWithKanjiNumeral(next.word) && !next.ruby.unicodeScalars.contains(where: Self.isDigit) && next.lcid != 1295
                    && next.value <= Self.e3nValue {
                    found.append("E3n")
                }
            }
            // 細切れに数える語: 固有名詞か値 -11.0 以下の語。ただし表記に漢字があり読みが 2 字以上で値が -11.0 より上の固有名詞 (辞書でよく引ける
            // 漢字の名前。織田・大和 の並び) は数えない
            let fragments = spanAll.filter { word in
                let solidName = Self.hasKanji(word.word) && word.ruby.count >= 2 && word.value > -11.0
                return (Self.isProper(word.lcid) && !solidName) || word.value <= -11.0
            }
            if count >= 3 && PValue(length) / PValue(count) <= 2.0 && fragments.count >= 2 && internalPerChar < Self.fragmentPerChar {
                found.append("E4")
            }
            guard !found.isEmpty else {
                continue
            }
            // 句の語 (の＋お) の頭の助詞の側は替えないので、その句の語の左の品詞 (助詞) から未知語へつなぐと見る
            let previous: Int = if head != nil {
                words[i].lcid
            } else if lo > 0 {
                words[lo - 1].rcid
            } else {
                leftRcid ?? Self.bosCid
            }
            let next = hi < n ? words[hi].lcid : Self.eosCid
            let patch = connection(previous, lcids[0]) + values.reduce(0, +) + inner.reduce(0, +) + connection(spanAll[count - 1].rcid, next)
            let unknown = connection(previous, Self.unknownCid) - (Self.unknownBase + Self.unknownPerChar * PValue(min(length, Self.unknownLengthCap)))
                + connection(Self.unknownCid, next)
            guard unknown >= patch else {
                continue
            }
            if let head {
                var phrase = words[i]
                phrase.word = String(phrase.word.dropLast(head.word.count))
                phrase.ruby = String(phrase.ruby.dropLast(head.ruby.count))
                out[i] = phrase
            }
            let surface = cue || plain == .katakana ? reading : Self.hiragana(reading)
            let merged = DicdataElement(word: surface, ruby: reading, lcid: Self.unknownCid, rcid: Self.unknownCid, mid: span[0].mid,
                                        value: span.map { $0.value() }.reduce(0, +))
            for t in lo ..< hi {
                out[t] = nil
            }
            out[lo] = merged
            evidences.append((found.joined(separator: "+"), reading))
        }
        guard !evidences.isEmpty else {
            return nil
        }
        return Rescue(data: out.compactMap { $0 }, evidences: evidences)
    }
}
