//
//  HaniWordTypoTwo.swift
//  HaniWord: 1 つの入力に打ち間違いが 2 つある打鍵の候補。1 か所の替え方 (HaniWordTypo.choose) で直っても直らなくても、読めない字が残っているときだけ比べる。
//  1 つ直した列からもう 1 度替えるので、離れた 2 か所も、同じ所に重なった 2 つ (順の入れ替わりと押し外しなど) も同じ仕組みで比べる。
//  比べる数が多い (約 30 回の変換) ので、1 回ずつ進められる形にして、打鍵が来たらすぐやめる
//

import Foundation
import KanaKanjiConverterModule

extension HaniWordTypo {
    /// 2 つ直した列。singles は片方だけ直した列 (2 つのうちどちらも効いているかを見る)
    struct Edited {
        var bytes: [UInt8]
        var spatial: Double
        var kinds: String
        var leftover: Int
        var singles: [([UInt8], Double)]
        var text: String { String(decoding: bytes, as: UTF8.self) }
    }

    private static func isVowel(_ c: UInt8) -> Bool { c == 97 || c == 101 || c == 105 || c == 111 || c == 117 }
    private static func isLetter(_ c: UInt8) -> Bool { c >= 97 && c <= 122 }

    /// かなの頭になる字の並び (このあとに a・i・u・e・o が続けば読める) を数にした物
    private static let heads: Set<UInt32> = Set([
        "k", "s", "t", "n", "h", "m", "y", "r", "w", "g", "z", "d", "b", "p", "f", "j", "v", "q", "c", "x", "l",
        "ky", "gy", "sy", "sh", "zy", "jy", "ty", "ch", "cy", "ts", "th", "tw", "dy", "dh", "dw", "ny", "hy", "by", "py", "my", "ry", "fy", "vy", "kw", "gw", "xy", "ly", "xk", "lk", "xt", "lt",
        "xts", "lts", "wh", "qy", "qw", "sw", "fw", "xw", "lw",
    ].map { $0.utf8.reduce(UInt32(0)) { $0 << 8 | UInt32($1) } })

    /// leftoverLatinCount の速い形 (組を並べる前の目安)
    static func quickLeftover(_ c: [UInt8]) -> Int {
        c.withUnsafeBufferPointer { c in
            var left = 0
            var i = 0
            while i < c.count {
                guard Self.isLetter(c[i]), !Self.isVowel(c[i]) else {
                    i += 1
                    continue
                }
                var end = i
                var code: UInt32 = 0
                while end < c.count, end - i < 4, Self.isLetter(c[end]), !Self.isVowel(c[end]) {
                    code = code << 8 | UInt32(c[end])
                    end += 1
                }
                if end < c.count, Self.isVowel(c[end]), end - i < 4, Self.heads.contains(code) {
                    i = end + 1
                } else if c[i] == 110, i + 1 < c.count {
                    i += c[i + 1] == 110 ? 2 : 1
                } else if i + 1 < c.count, c[i] == c[i + 1] {
                    i += 1
                } else if c[i] == 116, i + 2 < c.count, c[i + 1] == 99, c[i + 2] == 104 {
                    i += 1 // tch は っch (ketchappu = けっちゃっぷ)
                } else {
                    left += 1
                    i += 1
                }
            }
            return left
        }
    }

    /// 2 つ直した列を、よさそうな順に (辞書で比べる前)。型は s 置き換え・w 入れ替え・i 母音を 1 字足す、の 2 つの組 (ii は choosePair が見る)
    static func twoEdits(original: String, touches: [HaniWordTouchPoint?], model: HaniWordSpatialModel, protected: [Bool]?, perLeftover: Double = 6)
        -> [Edited] {
        let characters = Array(original)
        let source = Array(original.utf8)
        let n = source.count
        guard characters.count == n else {
            return []
        }
        let leftover = Self.quickLeftover(source)
        let locked = protected?.count == n ? protected! : [Bool](repeating: false, count: n)
        // 字ごとの置き換え先 (触れた位置は字と一緒に動くので、入れ替えのあとも同じ値)
        var subs: [[(UInt8, Double)]] = []
        for i in 0 ..< n {
            guard Self.isLetter(source[i]), !locked[i] else {
                subs.append([])
                continue
            }
            let touch = touches.count == n ? touches[i] : nil
            subs.append(HaniWordKeyLayout.neighbors(of: characters[i]).compactMap { c in
                guard let v = c.asciiValue, Self.isLetter(v), let s = model.logLikelihoodRatio(key: characters[i], other: c, touch: touch), s >= Self.minimumSpatial else {
                    return nil
                }
                return (v, s)
            })
        }
        var swaps: [(Int, Double)] = []
        for i in 0 ..< max(0, n - 1) where source[i] != source[i + 1] && Self.isLetter(source[i]) && Self.isLetter(source[i + 1]) && !locked[i] && !locked[i + 1] {
            if let a = Self.finger(characters[i]), let b = Self.finger(characters[i + 1]), a != b {
                swaps.append((i, Self.swapWeight + (a.hand == b.hand ? Self.sameHandPenalty : 0)))
            }
        }
        var found: [(bytes: [UInt8], spatial: Double, kind: UInt8, leftover: Int, singles: [([UInt8], Double)])] = []
        func add(_ bytes: [UInt8], _ spatial: Double, _ kind: UInt8, _ singles: @autoclosure () -> [([UInt8], Double)]) {
            let l = Self.quickLeftover(bytes)
            if l == 0 || l < leftover {
                found.append((bytes, spatial, kind, l, singles()))
            }
        }
        let vowels: [UInt8] = [97, 105, 117, 101, 111]
        func canInsert(_ c: [UInt8], _ i: Int) -> Bool {
            i + 1 < c.count && Self.isLetter(c[i]) && !Self.isVowel(c[i]) && c[i] != 110 && c[i + 1] != c[i]
        }
        for i in 0 ..< n {
            for (vi, si) in subs[i] {
                var one = source
                one[i] = vi
                for j in (i + 1) ..< max(i + 1, n) {
                    for (vj, sj) in subs[j] {
                        var two = one
                        two[j] = vj
                        add(two, si + sj, 0, { var other = source; other[j] = vj; return [(one, si), (other, sj)] }())
                    }
                }
                for (k, w) in swaps {
                    var two = one
                    two.swapAt(k, k + 1)
                    add(two, si + w, 1, { var other = source; other.swapAt(k, k + 1); return [(one, si), (other, w)] }())
                }
                if Self.quickLeftover(one) > 0 {
                    for k in 0 ..< n - 1 where !locked[k] && canInsert(one, k) {
                        for v in vowels {
                            var two = one
                            two.insert(v, at: k + 1)
                            add(two, si + Self.insertionWeight, 2, { var other = source; other.insert(v, at: k + 1); return [(one, si), (other, Self.insertionWeight)] }())
                        }
                    }
                }
            }
        }
        for (k, w) in swaps {
            var one = source
            one.swapAt(k, k + 1)
            guard Self.quickLeftover(one) > 0 else {
                continue
            }
            for i in 0 ..< n - 1 where !locked[i] && canInsert(one, i) {
                for v in vowels {
                    var two = one
                    two.insert(v, at: i + 1)
                    add(two, w + Self.insertionWeight, 3, [(one, w)])
                }
            }
        }
        func rough(_ i: Int) -> Double { found[i].spatial - perLeftover * Double(found[i].leftover) }
        let keys = found.indices.map(rough)
        let order = found.indices.sorted { keys[$0] != keys[$1] ? keys[$0] > keys[$1] : found[$0].bytes.lexicographicallyPrecedes(found[$1].bytes) }
        var seen = Set<[UInt8]>([source])
        var result: [Edited] = []
        for i in order where result.count < 400 && seen.insert(found[i].bytes).inserted {
            let e = found[i]
            result.append(Edited(bytes: e.bytes, spatial: e.spatial, kinds: ["ss", "sw", "si", "wi"][Int(e.kind)], leftover: e.leftover, singles: e.singles))
        }
        return result
    }

    /// 直しを調べるきっかけにする、読めない字の数。英単語と分かっている所 (protected) と、終わりの打ちかけの子音は数えない
    /// (英単語を打っている途中・次のかなを打ちかけた途中では調べない)
    static func unreadableCount(_ typed: String, protected: [Bool]?) -> Int {
        var bytes = Array(typed.utf8)
        if let protected, protected.count == bytes.count {
            for i in bytes.indices where protected[i] {
                bytes[i] = 44
            }
        }
        while let last = bytes.last, Self.isLetter(last), !Self.isVowel(last) {
            bytes.removeLast()
        }
        return Self.quickLeftover(bytes)
    }

    /// 終わりの打ちかけの子音の字数
    static func trailingConsonants(_ typed: String) -> Int {
        typed.utf8.reversed().prefix { Self.isLetter($0) && !Self.isVowel($0) }.count
    }
}

/// 2 つ直した形を、1 つずつ変換して比べる。step を false が返るまで呼び、choice で決める
public struct HaniWordTypoTwoSearch {
    /// 比べた結果の数 (選ぶ線に使う)
    public struct Result: Sendable {
        public var choice: HaniWordTypoChoice
        /// 字の違う 2 番目によい形との点の差
        public var margin: Double
        /// 片方だけを直した形の、よい方との点の差 (どちらの直しも効いているか)
        public var overSingle: Double
        /// 直しの型 2 つ (s 置き換え・w 入れ替え・i 1 字足す)
        public var kinds: String
    }

    /// 選ぶ線。打ち間違いを作った 480 行で決め、別の 320 行 (正しい打鍵・1 か所の打ち間違い) で、余計な直しが増えないことを確かめた
    public static let threshold = 10.0
    public static let minimumMargin = 3.0
    public static let minimumOverSingle = 6.0
    public static let minimumOverOne = 10.0
    /// 型 (ss・sw・si・wi) ごとに変換して比べる数
    public static let standardQuotas = ["ss": 12, "sw": 8, "si": 8, "wi": 4]

    private let original: String
    private let characters: [Character]
    private let leftover: Int
    private let edits: [HaniWordTypo.Edited]
    private let composer: ((String) -> ComposingText)?
    private var base: Candidate?
    private var originalWords: Set<String> = []
    private var next = 0
    private var scored: [(index: Int, candidate: Candidate, gain: Double)] = []
    private var ranked = false
    private var singles: [([UInt8], Double)] = []
    private var overSingle = 0.0
    /// 変換した回数
    public private(set) var evaluations = 0

    /// 調べる入力か (読めない字が残っているか)。正しく打てた入力では false
    public static func isNeeded(_ typed: String, protected: [Bool]? = nil) -> Bool {
        typed.utf8.count == typed.count && typed.count >= 4 && HaniWordTypo.unreadableCount(typed, protected: protected) > 0
    }

    /// 調べる物が無ければ nil (isNeeded でない・替え方が無い)
    public init?(original: String, touches: [HaniWordTouchPoint?], model: HaniWordSpatialModel, protected: [Bool]? = nil,
                 quotas: [String: Int] = standardQuotas, composer: ((String) -> ComposingText)? = nil) {
        let characters = Array(original)
        guard Self.isNeeded(original, protected: protected) else {
            return nil
        }
        // 終わりの打ちかけの子音は替えない
        var locked = protected?.count == characters.count ? protected! : [Bool](repeating: false, count: characters.count)
        for i in (characters.count - HaniWordTypo.trailingConsonants(original)) ..< characters.count {
            locked[i] = true
        }
        let collapses = HaniWordTypo.collapseCount(characters)
        var used: [String: Int] = [:]
        var edits: [HaniWordTypo.Edited] = []
        for e in HaniWordTypo.twoEdits(original: original, touches: touches, model: model, protected: locked)
        where used[e.kinds, default: 0] < quotas[e.kinds, default: 0] && HaniWordTypo.collapseCount(Array(e.text)) <= collapses {
            used[e.kinds, default: 0] += 1
            edits.append(e)
        }
        guard !edits.isEmpty else {
            return nil
        }
        self.original = original
        self.characters = characters
        self.leftover = HaniWordTypo.quickLeftover(Array(original.utf8))
        self.edits = edits
        self.composer = composer
    }

    private mutating func score(_ typed: String, spatial: Double, convert: (String) -> Candidate?) -> (candidate: Candidate, gain: Double)? {
        self.evaluations += 1
        guard let base = self.base, let candidate = convert(typed), candidate.text != base.text else {
            return nil
        }
        let expected = HaniWordTypo.expected(typed, composer: self.composer)
        guard HaniWordCandidates.reading(of: candidate) == HaniWordCandidates.katakana(expected.reading),
              HaniWordTypo.latinAllowed(candidate, expected: expected, originalWords: self.originalWords, known: HaniWordAutoEnglish.isKnownLatinWord) else {
            return nil
        }
        return (candidate, Double(candidate.value) - Double(base.value) + spatial)
    }

    /// 1 回だけ変換して進める。続きがあれば true
    public mutating func step(convert: (String) -> Candidate?) -> Bool {
        if self.base == nil {
            self.evaluations += 1
            guard let base = convert(self.original) else {
                return false
            }
            self.base = base
            self.originalWords = Set(HaniWordTypo.expected(self.original, composer: self.composer).words.map { $0.lowercased() })
            return true
        }
        if self.next < self.edits.count {
            let index = self.next
            self.next += 1
            if let result = self.score(self.edits[index].text, spatial: self.edits[index].spatial, convert: convert) {
                self.scored.append((index, result.candidate, result.gain))
            }
            guard self.next == self.edits.count else {
                return true
            }
            self.scored.sort { $0.gain != $1.gain ? $0.gain > $1.gain : $0.index < $1.index }
            guard let best = self.scored.first else {
                return false
            }
            self.overSingle = best.gain
            self.singles = self.edits[best.index].singles
            self.ranked = self.singles.isEmpty
            return !self.ranked
        }
        guard let (bytes, spatial) = self.singles.popLast(), let best = self.scored.first else {
            return false
        }
        if let single = self.score(String(decoding: bytes, as: UTF8.self), spatial: spatial, convert: convert) {
            self.overSingle = min(self.overSingle, best.gain - single.gain)
        }
        self.ranked = self.singles.isEmpty
        return !self.ranked
    }

    /// 比べた結果 (最後まで進めていなければ nil)
    public var result: Result? {
        guard self.ranked, let best = self.scored.first else {
            return nil
        }
        let edit = self.edits[best.index]
        let margin = self.scored.dropFirst().first { $0.candidate.text != best.candidate.text }.map { best.gain - $0.gain } ?? 99
        let goal = Array(edit.text)
        let index = zip(self.characters, goal).enumerated().first { $0.element.0 != $0.element.1 }?.offset ?? 0
        let alternative = HaniWordTypoAlternative(typed: edit.text, index: index, from: self.characters[index], to: goal[index], spatial: edit.spatial,
                                                  readableGain: self.leftover - edit.leftover, kind: .double)
        return Result(choice: HaniWordTypoChoice(alternative: alternative, candidate: best.candidate, gain: best.gain, conversionGain: best.gain - edit.spatial),
                      margin: margin, overSingle: self.overSingle, kinds: edit.kinds)
    }

    /// 出す直し。one は 1 か所の直し (choose・choosePair) の答えで、それより十分よいときだけ替える
    public func choice(over one: HaniWordTypoChoice?) -> HaniWordTypoChoice? {
        guard let result = self.result, result.choice.gain >= Self.threshold, result.margin >= Self.minimumMargin, result.overSingle >= Self.minimumOverSingle,
              one.map({ result.choice.gain - $0.gain >= Self.minimumOverOne }) ?? true else {
            return nil
        }
        return result.choice
    }
}
