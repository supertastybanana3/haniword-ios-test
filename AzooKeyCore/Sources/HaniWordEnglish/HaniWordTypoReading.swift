import Foundation
import KanaKanjiConverterModule

/// HaniWord: 打ち間違いの直しを、読みの自然さ (AI が読みを 1 字ずつ書く対数確率) で選ぶ。
/// 辞書の変換の点で比べる HaniWordTypo.choose は、替え方ごとに変換が要るので 4〜8 個しか比べられず、読めてしまう打ち間違い
/// (となりの母音を押した・2 字の順が入れ替わった) を直せない。読みの点は一度に比べられるので、替え方を広く出して選ぶ。
/// 打ったとおりで自然な読みは、どの替え方よりも点が高くなるので替わらない
public enum HaniWordTypoReading {
    /// 替え方と、その列の読み (かな。読めない字・英字の語は英字のまま)
    public struct Entry: Sendable, Equatable {
        public init(alternative: HaniWordTypoAlternative, reading: String) {
            self.alternative = alternative
            self.reading = reading
        }

        public var alternative: HaniWordTypoAlternative
        public var reading: String
    }

    /// 選んだ替え方
    public struct Choice: Sendable, Equatable {
        public init(entry: Entry, score: Double, lead: Double, confident: Bool) {
            self.entry = entry
            self.score = score
            self.lead = lead
            self.confident = confident
        }

        public var entry: Entry
        /// 読みの自然さの差と、押した位置の点の和
        public var score: Double
        /// 読みの違う 2 番目との差
        public var lead: Double
        /// 1 番目に出すか。false なら、打ったとおりの変換を 1 番目に残して 2 番目に出す
        public var confident: Bool

        /// 替えた読みの変換 candidate を出す直し
        public func typo(_ candidate: Candidate) -> HaniWordTypoChoice {
            HaniWordTypoChoice(alternative: self.entry.alternative, candidate: candidate, gain: self.score, conversionGain: 0, confident: self.confident)
        }
    }

    /// 読む AI に渡す替え方の数 (見込みの点で絞る)
    public static let evaluated = 16
    /// 打ったとおりの読みを 1 度読ませたときの見込みの点が、どの替え方でもこれに届かなければ、替え方ごとの計算に進まない
    /// (正しく打った入力の 8 割ほどがここで終わり、正しい直しはほとんど減らない)
    public static let floor = 0.0
    /// 1 番目に出す線。正しく打った日本語 (958 行) を 1 つも替えず、表に無い名前を混ぜた行 (1,334 行) で替えるのが 2 行までになる値に 1 を足した。
    /// 英字の語を含む入力では、表に無い英単語を丸ごと日本語の打ち間違いと見やすいので高くする
    static let line = 12.3
    static let latinLine = 15.0
    static let lead = 4.0
    /// 1 番目に出すほどではないが、2 番目に添える線。正しく打った日本語で余計に添えるのが 0.5%、表に無い名前を混ぜた行で 2% になる値
    static let secondLine = 6.0
    static let secondLatinLine = 10.5
    static let secondLead = 2.0
    /// 読む AI に渡す打った列の長さ。短い列は手がかりが足りない
    public static let typedRange = 5 ... 32

    /// 替え方に読みを付けて集める。読みを作るには入力の組み立てが要り、英字の語を含む長い列では時間がかかるので、1 つずつ足せる形にしてある
    public struct EntryList: Sendable {
        /// original: 打ったとおりの読み
        public init(original: String) {
            self.doubled = Self.doubledCount(original)
            self.seen = [original]
        }

        public private(set) var entries: [Entry] = []
        /// entries と同じ並びの、替えた列の入力
        public private(set) var inputs: [ComposingText] = []
        private let doubled: Int
        private var seen: Set<String>

        /// んん の数
        private static func doubledCount(_ reading: String) -> Int {
            reading.components(separatedBy: "んん").count
        }

        /// 替えた列 alternative の入力 input を足す。もうある読み・んん を作る読みは足さない
        public mutating func add(_ alternative: HaniWordTypoAlternative, input: ComposingText) {
            let reading = input.convertTarget
            guard Self.doubledCount(reading) <= self.doubled, self.seen.insert(reading).inserted else {
                return
            }
            self.entries.append(Entry(alternative: alternative, reading: reading))
            self.inputs.append(input)
        }
    }

    /// この字数までの英単語は、打ち間違いの字がたまたま表の語になっただけのこと (kiatkaze の at) が多いので、中の字も替えて比べる
    static let shortWord = 3

    /// 打ったとおりに残す字の印 protected から、shortWord 字までの語の印を外す
    static func relaxing(_ protected: [Bool]) -> [Bool] {
        var result = protected
        var index = 0
        while index < result.count {
            guard protected[index] else {
                index += 1
                continue
            }
            let end = protected[index...].firstIndex(of: false) ?? protected.count
            if end - index <= Self.shortWord {
                for i in index ..< end {
                    result[i] = false
                }
            }
            index = end
        }
        return result
    }

    /// 比べる替え方の全部: 隣のキーへの置き換え・2 字の入れ替え・1 字の打ち忘れ。読めない字が増える物と、最後の n の場所が動く物は出さない。
    /// 起きやすい順に並べる (途中でやめても、起きやすい物は比べられる)
    public static func alternatives(typed: String, touches: [HaniWordTouchPoint?], model: HaniWordSpatialModel, times: [Date?] = [], timing: HaniWordKeyTiming? = nil,
                                    protected: [Bool]? = nil, pendingTail: String = "", omissions: Bool = true) -> [HaniWordTypoAlternative] {
        var list = HaniWordTypo.alternatives(typed: typed, touches: touches, model: model, limit: .max, times: times, timing: timing, punctuation: true)
        if omissions {
            list += Self.omissions(typed)
        }
        if let protected {
            list = HaniWordTypo.excludingProtected(list, original: typed, protected: Self.relaxing(protected))
        }
        list = HaniWordTypo.excludingPendingTail(list, typedCount: typed.count, tail: pendingTail)
        let trailing = typed.hasSuffix("n")
        return list.filter { alternative in
            alternative.readableGain >= 0 && !(trailing && alternative.kind != .substitution && !alternative.typed.hasSuffix("n"))
        }.enumerated().sorted { lhs, rhs in
            let a = lhs.element.spatial + lhs.element.timing
            let b = rhs.element.spatial + rhs.element.timing
            return a != b ? a > b : lhs.offset < rhs.offset
        }.map(\.element)
    }

    /// 1 字の打ち忘れ: 子音の後ろに母音を、母音が続く所に子音を足した列。読めない字が残る列では、読めない字が減る物だけ
    static func omissions(_ typed: String) -> [HaniWordTypoAlternative] {
        let characters = Array(typed)
        let vowels: [Character] = ["a", "i", "u", "e", "o"]
        let heads: [Character] = ["k", "s", "t", "n", "h", "m", "r", "g", "z", "d", "b", "p", "y", "w"]
        let leftover = HaniWordTypo.leftoverLatinCount(typed)
        var result: [HaniWordTypoAlternative] = []
        func add(_ letter: Character, at index: Int) {
            var replaced = characters
            replaced.insert(letter, at: index)
            let text = String(replaced)
            let rest = HaniWordTypo.leftoverLatinCount(text)
            guard rest <= max(0, leftover - 1) else {
                return
            }
            result.append(HaniWordTypoAlternative(typed: text, index: index, from: characters[index], to: letter, spatial: HaniWordTypo.insertionWeight,
                                                  readableGain: leftover - rest, kind: .insertion))
        }
        for index in characters.indices.dropFirst() {
            let previous = characters[index - 1]
            let c = characters[index]
            guard previous.isASCII, previous.isLowercase, c.isASCII, c.isLowercase else {
                continue
            }
            switch (vowels.contains(previous), vowels.contains(c)) {
            case (false, false):
                // っ になる重なりと tch は打ち忘れではない
                guard previous != c, !(previous == "t" && c == "c" && index + 1 < characters.count && characters[index + 1] == "h") else {
                    continue
                }
                vowels.forEach { add($0, at: index) }
            case (true, true):
                for head in heads where !(head == "y" && (c == "i" || c == "e")) && !(head == "w" && c != "a" && c != "o") {
                    add(head, at: index)
                }
            case (false, true):
                // 母音が続く所の 1 つ目を打ち忘れると、残りも読める (koujou → kujou)
                vowels.filter { $0 != c }.forEach { add($0, at: index) }
            default:
                continue
            }
        }
        return result
    }

    /// 読みの自然さの差 gains (entries の番号と差) から、いちばんよい 1 つ。十分よければ 1 番目に出す物 (confident)、2 番目に添える線にも届かなければ nil
    public static func choose(_ entries: [Entry], gains: [(index: Int, gain: Double)], containsLatin: Bool) -> Choice? {
        var scored: [(index: Int, score: Double)] = []
        for (index, gain) in gains where entries.indices.contains(index) && gain.isFinite {
            let alternative = entries[index].alternative
            scored.append((index, gain + alternative.spatial + alternative.timing))
        }
        scored.sort { lhs, rhs in
            lhs.score != rhs.score ? lhs.score > rhs.score : lhs.index < rhs.index
        }
        guard let best = scored.first, best.score >= (containsLatin ? Self.secondLatinLine : Self.secondLine) else {
            return nil
        }
        let lead = scored.dropFirst().first.map { best.score - $0.score } ?? .infinity
        guard lead >= Self.secondLead else {
            return nil
        }
        let confident = best.score >= (containsLatin ? Self.latinLine : Self.line) && lead >= Self.lead
        return Choice(entry: entries[best.index], score: best.score, lead: lead, confident: confident)
    }

    /// 選んだ読みの変換 candidate を直しとして出してよいか: 読みが替えた列そのもので、読めない英字が残らない
    /// (英字の語を含む入力では、打ったとおりの入力にもある表の英単語だけを許す。HaniWordTypo.choose と同じ)
    public static func accepts(_ candidate: Candidate, for choice: Choice, original: String, composer: ((String) -> ComposingText)? = nil) -> Bool {
        let expected = HaniWordTypo.expected(choice.entry.alternative.typed, composer: composer)
        let words = Set(HaniWordTypo.expected(original, composer: composer).words.map { $0.lowercased() })
        return HaniWordCandidates.reading(of: candidate) == HaniWordCandidates.katakana(expected.reading)
            && HaniWordTypo.latinAllowed(candidate, expected: expected, originalWords: words, known: HaniWordAutoEnglish.isKnownLatinWord)
    }
}
