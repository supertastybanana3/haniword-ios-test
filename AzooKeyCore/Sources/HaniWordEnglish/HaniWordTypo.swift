//
//  HaniWordTypo.swift
//  HaniWord: iPad の画面キーボードで、隣のキーを押し外した打鍵の候補を作る (打った列の 1 字を隣のキーに替えた読み)。
//
//  - 打鍵ごとの触れた位置は、押したキーの中心からのずれを、キーの幅・高さで割った単位で持つ (Gboard の空間のモデルと同じ単位。
//    iPad の縦と横は、格子の 1 列・段のピッチをキーの幅・高さで割った比がどちらも同じ (0.589・1.162) なので、同じ表で読める)
//  - 空間のモデル: キーごとの 2 次元の正規分布 (平均は利用者の打鍵で少しずつ動かす、σ は縦横で別)。
//    触れた位置から「隣のキーだった確からしさ」と「押したキーだった確からしさ」の比の対数を出す
//  - 1 字替えた列のうち、読めない並び (ローマ字の残り) が減るもの・空間の点の高いものから最大 4 つを、辞書だけで変換し、
//    変換の点の差と空間の点の和が閾値を越えた 1 つだけを、候補の一覧の 2 番目に混ぜる (1 番目は替えない)
//

import Foundation
import KanaKanjiConverterModule

/// 1 打鍵の触れた位置。押したキーの中心からのずれを、キーの幅・高さで割った単位 (右・下が正)
public struct HaniWordTouchPoint: Sendable, Equatable, Codable {
    public var dx: Double
    public var dy: Double

    public init(dx: Double, dy: Double) {
        self.dx = dx
        self.dy = dy
    }

    public static let zero = HaniWordTouchPoint(dx: 0, dy: 0)

    /// キーのまわり (隣のキーの中ほどまで) に収まっているか。外れた値 (座標の取り違え) は使わない
    public var isPlausible: Bool {
        dx.isFinite && dy.isFinite && dx.magnitude <= 1.2 && dy.magnitude <= 1.2
    }
}

/// iPad の純正の並び (QwertyCustards の 25 列の格子) の字のキーの位置
public enum HaniWordKeyLayout {
    /// 字のキーの中心 (x は格子の列、y は段)。1〜3 段目の字のキーの左端は 2.5・3.2・4.1 列、字のキーは 2 列の幅
    static let centers: [Character: (x: Double, row: Int)] = {
        var table: [Character: (x: Double, row: Int)] = [:]
        // 3 段目の m の右の 、 。 (隣のキーの元にするのは、置き換えに 、 を入れる形を頼んだときだけ)
        for (row, letters, start) in [(0, "qwertyuiop", 2.5), (1, "asdfghjkl", 3.2), (2, "zxcvbnm、。", 4.1)] {
            for (index, letter) in letters.enumerated() {
                table[letter] = (x: start + 2 * Double(index) + 1, row: row)
            }
        }
        return table
    }()

    /// 格子の 1 列はキーの幅の何倍か (縦 33.04pt / 56.08pt、横 47.78pt / 81.06pt。どちらも 0.589)
    public static let columnInKeyWidths = 0.589
    /// 段のピッチはキーの高さの何倍か (縦 64.5pt / 55.5pt、横 85.75pt / 73.75pt。どちらも 1.162)
    public static let rowInKeyHeights = 1.162
    /// 隣とみなす中心の距離 (キーの幅・高さの単位)。横の隣は 1.178、斜め下の隣は 1.23〜1.39
    public static let neighborDistance = 1.6

    /// key から見た other の中心 (キーの幅・高さの単位)。字のキーでなければ nil
    public static func offset(from key: Character, to other: Character) -> HaniWordTouchPoint? {
        guard let a = centers[key], let b = centers[other] else {
            return nil
        }
        return HaniWordTouchPoint(dx: (b.x - a.x) * columnInKeyWidths, dy: Double(b.row - a.row) * rowInKeyHeights)
    }

    /// 隣のキー (中心の距離が neighborDistance まで)。近い順
    public static func neighbors(of key: Character) -> [Character] {
        let lower = Character(key.lowercased())
        return centers.keys.compactMap { other -> (Character, Double)? in
            guard other != lower, let o = offset(from: lower, to: other) else {
                return nil
            }
            let distance = (o.dx * o.dx + o.dy * o.dy).squareRoot()
            return distance <= neighborDistance ? (other, distance) : nil
        }
        .sorted { $0.1 != $1.1 ? $0.1 < $1.1 : $0.0 < $1.0 }
        .map { $0.0 }
    }
}

/// 空間のモデル: キーごとの 2 次元の正規分布 (キーの幅・高さの単位。σ は x と y で同じ)
public struct HaniWordSpatialModel: Sendable {
    /// 縦の σ。11 インチの縦のキー 56×55.5pt (約 10.8mm)。iPad を両手で打つ指のばらつきを約 3.5mm と見て 0.32、少し広めに
    public static let portraitSigma = 0.35
    /// 横の σ。横のキー 81.5×74pt (約 15mm) は縦より大きいので、キーの単位では狭く。ただし手元を見ずに打つ分を見込んで縦の 0.85 倍
    public static let landscapeSigma = 0.30

    public var sigma: Double
    /// キーごとの平均のずれ (利用者の打鍵から。無いキーは 0)
    public var bias: [Character: HaniWordTouchPoint]

    public init(sigma: Double, bias: [Character: HaniWordTouchPoint] = [:]) {
        self.sigma = sigma
        self.bias = bias
    }

    public static func standard(landscape: Bool, bias: [Character: HaniWordTouchPoint] = [:]) -> HaniWordSpatialModel {
        HaniWordSpatialModel(sigma: landscape ? landscapeSigma : portraitSigma, bias: bias)
    }

    /// key を押した打鍵 (触れた位置 touch) が、実は other のつもりだった確からしさと、key のつもりだった確からしさの比の対数。
    /// 位置が分からなければキーの真ん中を押したとみなす。隣でなければ nil
    public func logLikelihoodRatio(key: Character, other: Character, touch: HaniWordTouchPoint?) -> Double? {
        let key = Character(key.lowercased())
        let other = Character(other.lowercased())
        guard let offset = HaniWordKeyLayout.offset(from: key, to: other),
              (offset.dx * offset.dx + offset.dy * offset.dy).squareRoot() <= HaniWordKeyLayout.neighborDistance else {
            return nil
        }
        let point = touch.flatMap { $0.isPlausible ? $0 : nil } ?? .zero
        let own = self.bias[key] ?? .zero
        let theirs = self.bias[other] ?? .zero
        let toOwn = Self.squared(point.dx - own.dx) + Self.squared(point.dy - own.dy)
        let toOther = Self.squared(point.dx - offset.dx - theirs.dx) + Self.squared(point.dy - offset.dy - theirs.dy)
        return (toOwn - toOther) / (2 * self.sigma * self.sigma)
    }

    private static func squared(_ value: Double) -> Double {
        value * value
    }
}

/// 打った列の 1 字を隣のキーに替えた列
public struct HaniWordTypoAlternative: Sendable, Equatable {
    /// 替えた列 (打ったキーの列)
    public var typed: String
    /// 替えた打鍵の位置 (字の数え)
    public var index: Int
    public var from: Character
    public var to: Character
    /// 空間の点 (隣のキーだった確からしさの比の対数)
    public var spatial: Double
    /// ローマ字かなで読んだときに残る英字 (読めない並び) が、元の列より何字減るか
    public var readableGain: Int
    /// 日本語にまれな並び (じぇ・ふぃ など) が、元の列より何か所減るか
    public var rareGain: Int = 0
    /// 替え方の型
    public var kind: Kind = .substitution
    /// 打鍵の間の時間による重さの足し (隣どうしの入れ替えだけ。比べる順には使わず、点にだけ足す)
    public var timing: Double = 0

    public enum Kind: Sendable, Equatable {
        /// 1 字を隣のキーに替える
        case substitution
        /// 隣どうしの 2 字を入れ替える (ai ↔ ia など)
        case swap
        /// 同じ段 (a・i・u・e・o) の続く 2 つのかなの、頭の字 (k・sh など) を入れ替える (1 字とばし)
        case headSwap
        /// 読めずに残った字のすぐ後ろに、かなを閉じる字 (a・i・u・e・o) を 1 つ足す (1 打抜けた打ち方)
        case insertion
        /// 読めずに残った 2 か所に、それぞれ 1 字足す
        case pair
        /// 打ち間違いが 2 つある形 (HaniWordTypoTwoSearch)。どのキーを押すつもりだったかは打鍵ごとに決めず、利用者の打鍵への合わせに使わない
        case double
    }
}

/// 打鍵の間の時間 (字のキーを離した時刻の差、ms) で、隣どうしの 2 字の入れ替えの重さを替える。
/// 2 打鍵の間が短い (両手でほぼ同時に押した) ほど入れ替わりやすく、長い (順に押した) ときは入れ替わりにくいとみる。
/// 線は利用者のふだんの打鍵の間の時間の分布から (左右の手をまたぐ組と同じ手の組で別に)。分布は端末の中だけに持ち、時間と組の別のほかは持たない
public struct HaniWordKeyTiming: Sendable, Equatable {
    /// 線を出すのに要る打鍵の間の数 (組の別ごと)
    public static let minimumSamples = 200
    /// 数える打鍵の間の上限 (これより長い間は手が止まったとみて数えない)
    public static let maximumInterval = 2000
    /// 25% 点以下の短い間の重さの足し・75% 点以上の長い間の重さの足し
    public static let shortBonus = 2.0
    public static let longPenalty = -3.0

    /// 左右の手をまたぐ組・同じ手の組の打鍵の間 (ms、小さい順)
    public var cross: [Int]
    public var same: [Int]

    public init(cross: [Int], same: [Int]) {
        self.cross = cross.sorted()
        self.same = same.sorted()
    }

    /// 間 milliseconds の 2 打鍵の入れ替えの重さの足し。分布の数が足りなければ 0
    public func adjustment(milliseconds: Double, crossHands: Bool) -> Double {
        let samples = crossHands ? self.cross : self.same
        guard samples.count >= Self.minimumSamples, milliseconds.isFinite, milliseconds >= 0 else {
            return 0
        }
        let low = Double(samples[samples.count / 4])
        let high = Double(samples[samples.count * 3 / 4])
        if milliseconds <= low {
            return Self.shortBonus
        }
        if milliseconds >= high || milliseconds > Double(Self.maximumInterval) {
            return Self.longPenalty
        }
        return 0
    }

    /// 2 字が左右の手をまたぐ組か (標準の指の割り当て)。字のキーでなければ nil
    public static func crossHands(_ a: Character, _ b: Character) -> Bool? {
        guard let fa = HaniWordTypo.finger(Character(a.lowercased())), let fb = HaniWordTypo.finger(Character(b.lowercased())) else {
            return nil
        }
        return fa.hand != fb.hand
    }

    /// 打った列と打鍵の時刻から、続いた字の 2 打鍵の間 (ms, 左右の手をまたぐか)。時刻の無い打鍵・字のキーでない打鍵・長すぎる間は除く
    public static func intervals(typed: String, times: [Date?]) -> [(milliseconds: Int, crossHands: Bool)] {
        let characters = Array(typed)
        guard characters.count == times.count, characters.count >= 2 else {
            return []
        }
        var result: [(milliseconds: Int, crossHands: Bool)] = []
        for i in 0 ..< characters.count - 1 {
            guard let t0 = times[i], let t1 = times[i + 1], let cross = Self.crossHands(characters[i], characters[i + 1]) else {
                continue
            }
            let ms = t1.timeIntervalSince(t0) * 1000
            guard ms >= 0, ms <= Double(Self.maximumInterval) else {
                continue
            }
            result.append((Int(ms.rounded()), cross))
        }
        return result
    }
}

/// 隣のキーの打ち間違いの候補を選んだ結果
public struct HaniWordTypoChoice: Sendable {
    public var alternative: HaniWordTypoAlternative
    /// 替えた列を辞書だけで変換した 1 番目の候補
    public var candidate: Candidate
    /// 変換の点の差と空間の点の和
    public var gain: Double
    /// 変換の点の差 (替えた列 − 元の列)
    public var conversionGain: Double
    /// 自信が強いか (isConfident)。強ければ候補の 1 番目に、打ったとおりの字を 2 番目に置く
    public var confident = false
    /// 次によい替え方 (混ぜる線を越えた、字の違う物)
    public var runnerUp: (alternative: HaniWordTypoAlternative, candidate: Candidate)?
    /// 自信が強いとき、直した読み全体のほかの変換 (同音語・かな・カタカナ)。候補の一覧を、打ち間違えた読みの候補の代わりにこれで作る
    public var others: [Candidate] = []
    /// 自信が強いとき、まだ AI で変換していない直した入力 (変換したら nil)
    public var unrefined: ComposingText?
}

public enum HaniWordTypo {
    /// 辞書で変換して比べる替えた列の数
    public static let maxAlternatives = 4
    /// これより低い空間の点の替え方は作らない (横の隣のキーの真ん中を押したときの点は σ 0.35 で −5.7、σ 0.30 で −7.7)
    public static let minimumSpatial = -9.0
    /// 混ぜる閾値 (変換の点の差 + 空間の点)。元の列が読めない並びを含み、替えた列で減るときは低い方
    public static let threshold = 6.0
    public static let readableThreshold = 1.0

    /// ローマ字かなで読んだ字のうち、残った英字の数 (読めない並び)
    static func leftoverLatinCount(_ typed: String) -> Int {
        Self.romanReading(typed).filter { $0.isASCII && $0.isLetter }.count
    }

    /// 読める並びのうち、日本語にまれな所の数: ローマ字かなで読んだ字の、小さい ぁぃぅぇぉ (じぇ・ふぃ・うぃ など) と ぢ・ゔ の数
    static func rareCount(_ typed: String) -> Int {
        Self.romanReading(typed).filter { "ぁぃぅぇぉぢゔ".contains($0) }.count
    }

    /// 入れ替えの重さ (空間の点の代わり)。隣どうしの入れ替えは、隣のキーの真ん中を押したときの置き換え (σ 0.35 で −5.66) と同じくらいで、
    /// それよりわずかに先に比べる (真ん中を押した打鍵は置き換えより入れ替えの見込み。締め切りで後ろが比べられないことがある)。1 字とばしは少し重く、同じ手の別の指の組はさらに重く
    public static let swapWeight = -5.6
    public static let headSwapWeight = -6.1
    public static let sameHandPenalty = -1.0
    /// 置き換えの数の外で比べる入れ替えの型の数
    public static let maxSwapExtras = 2
    /// 1 字足す型の重さ (隣のキーの真ん中を押したときの置き換えと同じくらい)
    public static let insertionWeight = -5.6
    /// 1 字足す型は、足す字の違う替え方どうしの変換の点の差がこれ以上のときだけ使う (どの字を足すかが確かなときだけ。
    /// Windows 版で辞書の点だけで 1 字足す直しを選ぶときの差と同じ)
    public static let insertionMargin = 6.0
    /// 比べる数の上限 (置き換え・入れ替え・1 字足す型を合わせて)
    public static let maxTotalAlternatives = 8

    /// 標準の指の割り当て (手, 指)。左手は 0、右手は 1。指は小指 0・薬指 1・中指 2・人差し指 3
    static func finger(_ c: Character) -> (hand: Int, finger: Int)? {
        switch c {
        case "q", "a", "z": return (0, 0)
        case "w", "s", "x": return (0, 1)
        case "e", "d", "c": return (0, 2)
        case "r", "f", "v", "t", "g", "b": return (0, 3)
        case "y", "h", "n", "u", "j", "m": return (1, 3)
        case "i", "k": return (1, 2)
        case "o", "l": return (1, 1)
        case "p": return (1, 0)
        default: return nil
        }
    }

    static func isKanaClose(_ c: Character) -> Bool {
        "aeiou".contains(c)
    }

    /// 打った列のかなの区切り: 頭の字の所 (start ..< close) と、かなを閉じる字 (aiueo) の位置。っ (同じ字を 2 つ)・ん の後ろのかなは、前のかなと続かない (adjacent が false)
    static func kanaUnits(_ characters: [Character]) -> [(start: Int, close: Int, adjacent: Bool)] {
        var units: [(start: Int, close: Int, adjacent: Bool)] = []
        var i = 0
        var previousClose = -2
        while i < characters.count {
            let c = characters[i]
            guard c.isASCII, c.isLetter, c.isLowercase else {
                previousClose = -2
                i += 1
                continue
            }
            if Self.isKanaClose(c) {
                units.append((i, i, previousClose == i - 1))
                previousClose = i
                i += 1
                continue
            }
            let clusterStart = i
            while i < characters.count, characters[i].isASCII, characters[i].isLetter, characters[i].isLowercase, !Self.isKanaClose(characters[i]) {
                i += 1
            }
            guard i < characters.count, Self.isKanaClose(characters[i]) else {
                previousClose = -2
                continue
            }
            var start = clusterStart
            var adjacent = previousClose == clusterStart - 1
            if i - start >= 2, characters[start] == characters[start + 1] || (characters[start] == "n" && characters[start + 1] != "y") {
                // っ (kk) や ん (nk) のあとのかな
                start += 1
                adjacent = false
            }
            units.append((start, i, adjacent))
            previousClose = i
            i += 1
        }
        return units
    }

    /// 読める並びのまれな所が減る替え方は、比べる数をここまで広げる
    public static let maxAlternativesWithRare = 8

    /// 打った列をローマ字かなで読んだ字
    static func romanReading(_ typed: String) -> String {
        Self.composing(typed).convertTarget
    }

    /// 1 字足してよい所の印 (入力中の字の要素ごと。character は要素の字 (字でなければ nil)、directLatin は英字の打ち分けで英字に決まった字か)。
    /// 英字に決まった字は、そのまとまり (続く英字) が知っている英字の語 (known) のときだけ足さない。表に無い英字のまとまり (読めない並びがあって
    /// 英字に決まった所) には、1 字足して全部読める替え方を作る
    public static func insertableMask(_ elements: [(character: Character?, directLatin: Bool)], known: (String) -> Bool) -> [Bool] {
        var mask = elements.map { $0.character != nil }
        var index = 0
        while index < elements.count {
            guard elements[index].directLatin else {
                index += 1
                continue
            }
            var end = index
            while end < elements.count && elements[end].directLatin {
                end += 1
            }
            let word = String(elements[index ..< end].compactMap(\.character))
            if known(word) {
                for i in index ..< end {
                    mask[i] = false
                }
            }
            index = end
        }
        return mask
    }

    /// 英字に決まった字のうち、そのまとまりが知っている英字の語 (known) の所の印 (入力中の字の要素ごと)。その中の字を替える替え方は作らないために使う
    public static func knownLatinMask(_ elements: [(character: Character?, directLatin: Bool)], known: (String) -> Bool) -> [Bool] {
        let insertable = Self.insertableMask(elements, known: known)
        return zip(elements, insertable).map { element, allowed in element.directLatin && !allowed }
    }

    /// 手が止まったときに、打ちかけの所 (入力中の字の最後の、まだかなにならない子音のまとまり。打った列の最後の tail) を替える・そこに足す替え方を外す。
    /// 打っている途中の 子音で止めた所 (…nik) を、隣の母音に替えて崩れた直 (GitHubにい) を出さない。次候補 (空白) のときは外さない
    public static func excludingPendingTail(_ alternatives: [HaniWordTypoAlternative], typedCount: Int, tail: String) -> [HaniWordTypoAlternative] {
        guard !tail.isEmpty else {
            return alternatives
        }
        let start = typedCount - tail.count
        return alternatives.filter { $0.index < start && $0.typed.hasSuffix(tail) }
    }

    /// 選んだ替え方が打ちかけの所を替えたか (2 か所に足す型の結果を、手が止まったときに外すのに使う)
    public static func touchesPendingTail(_ choice: HaniWordTypoChoice?, tail: String) -> Bool {
        guard let choice, !tail.isEmpty else {
            return false
        }
        return !choice.alternative.typed.hasSuffix(tail)
    }

    /// 替え方のうち、印 (protected) の所の字を替える物を除く (置き換え・入れ替え。長さの違う 1 字足す型はそのまま)
    public static func excludingProtected(_ alternatives: [HaniWordTypoAlternative], original: String, protected: [Bool]) -> [HaniWordTypoAlternative] {
        let characters = Array(original)
        guard protected.count == characters.count else {
            return alternatives
        }
        return alternatives.filter { alternative in
            let replaced = Array(alternative.typed)
            guard replaced.count == characters.count else {
                return true
            }
            return !characters.indices.contains { characters[$0] != replaced[$0] && protected[$0] }
        }
    }

    /// 読める列のまま 1 字足りない打ち方の替え方 (調べ用。キーボードではまだ使わない): 前の字と続いて独りで読まれている a i u e o の前に字を 1 つ足す形と、
    /// a i u e o のあとの字の前に n を足す形 (ん)。足した列が全部読めるものだけ。skipLongPairs なら、伸ばす音の並び (ou ei ii uu aa oo ee) の後ろの字には足さない
    public static func readableInsertions(_ typed: String, skipLongPairs: Bool) -> [HaniWordTypoAlternative] {
        let characters = Array(typed)
        let vowels: Set<Character> = ["a", "i", "u", "e", "o"]
        let longPairs: Set<String> = ["ou", "ei", "ii", "uu", "aa", "oo", "ee"]
        let heads: [Character] = ["k", "s", "t", "n", "h", "m", "r", "g", "z", "d", "b", "p"]
        var result: [HaniWordTypoAlternative] = []
        var seen: Set<String> = [typed]
        func add(_ letter: Character, at index: Int) {
            var replaced = characters
            replaced.insert(letter, at: index)
            let text = String(replaced)
            guard Self.leftoverLatinCount(text) == 0, seen.insert(text).inserted else {
                return
            }
            result.append(HaniWordTypoAlternative(typed: text, index: index, from: characters[index], to: letter, spatial: Self.insertionWeight, readableGain: 0, kind: .insertion))
        }
        for index in 1 ..< max(1, characters.count) {
            let c = characters[index]
            let previous = characters[index - 1]
            guard c.isASCII, previous.isASCII else {
                continue
            }
            if vowels.contains(c) && vowels.contains(previous) {
                if skipLongPairs && longPairs.contains(String([previous, c])) {
                    continue
                }
                var letters = heads
                if ["a", "u", "o"].contains(c) {
                    letters.append("y")
                }
                if ["a", "o"].contains(c) {
                    letters.append("w")
                }
                for letter in letters {
                    add(letter, at: index)
                }
            } else if vowels.contains(previous) && c.isLetter && !vowels.contains(c) && c != "n" && c != "y"
                        && !(index + 1 < characters.count && characters[index + 1] == c) {
                add("n", at: index)
            }
        }
        return result
    }

    /// 打った列で ASCII になっている、日本語の面のキーの字 (HaniWordAutoEnglish.typedKeys の逆)
    static let japaneseKeyForms: [Character: String] = [",": "、", ".": "。", "-": "ー"]

    /// 打ったキーの列を、ふつうの入力と同じ形で入力中の字にする (記号のキーはふつうの入力と同じ記号の形に)。
    /// 打った列では 、。ー のキーが , . - になっているので、キーが入れる字 (、。ー) に戻す (数字のあとの - と、数字の間の . , は半角のまま。2-3・2.5・1,000)
    public static func composing(_ keys: String) -> ComposingText {
        var composing = ComposingText()
        let characters = Array(keys.lowercased())
        let isDigit: (Character?) -> Bool = { $0.map { $0.isASCII && $0.isNumber } ?? false }
        for (index, key) in characters.enumerated() {
            let text = String(key)
            let previous = index > 0 ? characters[index - 1] : nil
            let next = index + 1 < characters.count ? characters[index + 1] : nil
            let form: String
            if key.isASCII && (key.isLetter || key.isNumber) {
                form = text
            } else if key == "-" && isDigit(previous) {
                // 数字のあとの - (引き算・範囲) は半角のまま
                form = "-"
            } else if (key == "." || key == ",") && isDigit(previous) && isDigit(next) {
                // 数字の間の . , (小数点・桁区切り) は半角のまま
                form = text
            } else if let japanese = Self.japaneseKeyForms[key] {
                form = japanese
            } else {
                form = HaniWordAutoEnglish.keySymbolForm(text)
            }
            composing.insertAtCursorPosition(form, inputStyle: .roman2kana)
        }
        return composing
    }

    /// 締め切りを過ぎても変換して比べる替えた列の数 (読めない並びが減る替え方が 2 つ並んだときに、片方だけで終えないため)
    public static let minimumEvaluations = 2

    /// 頭の字が読まれずに消える綴り (音の頭の w の後ろの u、y の後ろの i・e) の数
    static func collapseCount(_ characters: [Character]) -> Int {
        var count = 0
        for i in 0 ..< max(0, characters.count - 1) {
            let c = characters[i]
            let next = characters[i + 1]
            // 音の頭 (並びの頭か、前の字が a・i・u・e・o・n か英字でない) の w・y だけ (ky・ry の y は数えない)
            let starts = i == 0 || !(characters[i - 1].isASCII && characters[i - 1].isLetter) || "aiueon".contains(characters[i - 1])
            if starts && ((c == "w" && next == "u") || (c == "y" && (next == "i" || next == "e"))) {
                count += 1
            }
        }
        return count
    }

    /// 読めずに残った字のすぐ後ろに a・i・u・e・o を 1 つ足して、列の全部が読めるようになる替え方。
    /// 足すのは英小文字のうち a・i・u・e・o・n でない字の後ろで、列の最後の字 (打ちかけ) と、っ (同じ字の重ね)・tch の t の後ろには足さない。
    /// insertable は、その位置の字の後ろに足してよいか (英字の打ち分けで英字に決まった所は false)。無ければどこでも
    static func insertions(_ characters: [Character], insertable: [Bool]?) -> [HaniWordTypoAlternative] {
        let typed = String(characters)
        let originalLeftover = Self.leftoverLatinCount(typed)
        guard originalLeftover > 0, characters.count >= 2 else {
            return []
        }
        var result: [HaniWordTypoAlternative] = []
        for index in 0 ..< characters.count - 1 {
            let c = characters[index]
            let next = characters[index + 1]
            guard c.isASCII, c.isLetter, c.isLowercase, !Self.isKanaClose(c), c != "n", next != c,
                  insertable.map({ index < $0.count && $0[index] }) ?? true else {
                continue
            }
            if c == "t", index + 2 < characters.count, next == "c", characters[index + 2] == "h" {
                continue
            }
            for v in ["a", "i", "u", "e", "o"] as [Character] {
                var replaced = characters
                replaced.insert(v, at: index + 1)
                let text = String(replaced)
                // 1 つ足して列の全部が読めるときだけ (読めない所が 2 か所以上ある・足しても残る並びは、略語や名前とみて足さない)
                guard Self.leftoverLatinCount(text) == 0 else {
                    continue
                }
                result.append(HaniWordTypoAlternative(typed: text, index: index + 1, from: c, to: v, spatial: Self.insertionWeight, readableGain: originalLeftover, kind: .insertion))
            }
        }
        return result
    }

    /// 打った列 typed (touches は打鍵ごとの触れた位置。数が合わなければ位置なし) の 1 字を隣のキーに替えた列を、
    /// 読めない並びが減るもの、空間の点の高いものの順に最大 limit 個。
    /// insertion が true なら、読めずに残った字の後ろに 1 字足す替え方も足す (insertable はその位置に足してよいか)
    /// times は打鍵ごとの時刻 (数が合わなければ使わない)、timing は利用者の打鍵の間の分布 (隣どうしの 2 字の入れ替えの重さに足す)
    public static func alternatives(typed: String, touches: [HaniWordTouchPoint?], model: HaniWordSpatialModel, limit: Int = maxAlternatives,
                                    insertion: Bool = false, insertable: [Bool]? = nil, times: [Date?] = [], timing: HaniWordKeyTiming? = nil,
                                    punctuation: Bool = false) -> [HaniWordTypoAlternative] {
        let characters = Array(typed)
        guard !characters.isEmpty else {
            return []
        }
        let positions: [HaniWordTouchPoint?] = touches.count == characters.count ? touches : [HaniWordTouchPoint?](repeating: nil, count: characters.count)
        let originalLeftover = Self.leftoverLatinCount(typed)
        let originalRare = Self.rareCount(typed)
        var result: [HaniWordTypoAlternative] = []
        var seen: Set<String> = [typed]
        // punctuation が true なら、打った 、 も隣の字のキー (m・k・l) の押し外しの元にする
        for (index, character) in characters.enumerated() where (character.isASCII && character.isLetter) || (punctuation && character == "、") {
            // 隣のキーのうち英字だけを相手にする (- などの記号のキーは打ち間違いの元にしない)
            for neighbor in HaniWordKeyLayout.neighbors(of: character) where neighbor.isASCII && neighbor.isLetter {
                guard let spatial = model.logLikelihoodRatio(key: character, other: neighbor, touch: positions[index]),
                      spatial >= Self.minimumSpatial else {
                    continue
                }
                var replaced = characters
                replaced[index] = character.isUppercase ? Character(neighbor.uppercased()) : neighbor
                let text = String(replaced)
                guard seen.insert(text).inserted else {
                    continue
                }
                let gain = originalLeftover - Self.leftoverLatinCount(text)
                let rareGain = originalRare > 0 ? originalRare - Self.rareCount(text) : 0
                result.append(HaniWordTypoAlternative(typed: text, index: index, from: character, to: neighbor, spatial: spatial, readableGain: gain, rareGain: rareGain))
            }
        }
        // 入れ替えの型: 隣どうしの 2 字 (同じ指の組は出さない)・同じ段の続く 2 つのかなの頭の字 (2 字の頭は入れ替えた列がそのまま読めるときだけ)
        func appendSwap(_ replaced: [Character], index: Int, kind: HaniWordTypoAlternative.Kind, weight: Double, timing: Double = 0) {
            let text = String(replaced)
            guard seen.insert(text).inserted else {
                return
            }
            let gain = originalLeftover - Self.leftoverLatinCount(text)
            let rareGain = originalRare > 0 ? originalRare - Self.rareCount(text) : 0
            result.append(HaniWordTypoAlternative(typed: text, index: index, from: characters[index], to: replaced[index], spatial: weight, readableGain: gain, rareGain: rareGain, kind: kind, timing: timing))
        }
        for index in 0 ..< max(0, characters.count - 1) {
            let a = characters[index]
            let b = characters[index + 1]
            guard a != b, a.isASCII, a.isLowercase, b.isASCII, b.isLowercase, let fa = Self.finger(a), let fb = Self.finger(b), fa != fb else {
                continue
            }
            var replaced = characters
            replaced.swapAt(index, index + 1)
            // 2 打鍵の間の時間 (両方の時刻があるとき)
            var timed = 0.0
            if let timing, times.count == characters.count, let t0 = times[index], let t1 = times[index + 1] {
                timed = timing.adjustment(milliseconds: t1.timeIntervalSince(t0) * 1000, crossHands: fa.hand != fb.hand)
            }
            appendSwap(replaced, index: index, kind: .swap, weight: Self.swapWeight + (fa.hand == fb.hand ? Self.sameHandPenalty : 0), timing: timed)
        }
        let units = Self.kanaUnits(characters)
        for k in 0 ..< max(0, units.count - 1) {
            let first = units[k]
            let second = units[k + 1]
            guard second.adjacent, characters[first.close] == characters[second.close], first.start < first.close, second.start < second.close else {
                continue
            }
            let c1 = Array(characters[first.start ..< first.close])
            let c2 = Array(characters[second.start ..< second.close])
            guard c1 != c2 else {
                continue
            }
            let replaced = Array(characters[0 ..< first.start]) + c2 + [characters[first.close]] + c1 + Array(characters[second.close...])
            if (c1.count >= 2 || c2.count >= 2) && Self.leftoverLatinCount(String(replaced)) > 0 {
                continue
            }
            appendSwap(replaced, index: first.start, kind: .headSwap, weight: Self.headSwapWeight)
        }
        // 替えた字が隣の字と合わさって、頭の字の無い音 (wu → う・yi → い・ye → いぇ) になる替え方は作らない
        // (す が う になるなど、キーの押し外しでなく 1 字消したのと同じ形になる)
        let collapses = Self.collapseCount(characters)
        result.removeAll { Self.collapseCount(Array($0.typed)) > collapses }
        // 読めない並びが減る物 → 読める並びのまれな所 (じぇ など) が減る物 → 空間の点の高い物。まれな所が減る物があるときは、比べる数を広げる
        // (混ぜる閾値はふつうのまま。正しく打った外来語 (じぇっと など) は変換の点で残る)
        result.sort { lhs, rhs in
            if lhs.readableGain != rhs.readableGain {
                return lhs.readableGain > rhs.readableGain
            }
            if lhs.rareGain != rhs.rareGain {
                return lhs.rareGain > rhs.rareGain
            }
            if lhs.spatial != rhs.spatial {
                return lhs.spatial > rhs.spatial
            }
            // 同じ重さなら入れ替えの型を先に (真ん中を押した置き換えと同じ重さのとき)
            if (lhs.kind == .substitution) != (rhs.kind == .substitution) {
                return lhs.kind != .substitution
            }
            if lhs.index != rhs.index {
                return lhs.index < rhs.index
            }
            return lhs.typed < rhs.typed
        }
        let rareFixes = result.filter { $0.readableGain >= 0 && $0.rareGain > 0 }.count
        let count = rareFixes > 0 ? max(limit, min(Self.maxAlternativesWithRare, rareFixes + 1)) : limit
        // 入れ替えの型は、読めない並びを増やさない物を 2 つまで、置き換えの数の外でも比べる (触れた位置の点が無いので、置き換えに押し出されないように)
        let swaps = result.dropFirst(count).filter { $0.kind != .substitution && $0.readableGain >= 0 }.prefix(Self.maxSwapExtras)
        let chosen = Array(result.prefix(count)) + swaps
        // 1 字足す型 (読めない並びがあり、1 つ足すと全部読めるとき)。英字が残る候補は使わないので、ほかの型も全部読める物だけにして、合わせて 8 つまで。
        // ほかの型を先に比べ、1 字足す型は足す字の違う物をまとめて後ろに (どの字を足すかを比べて確かめるため)
        let added = insertion ? Array(Self.insertions(characters, insertable: insertable).filter { seen.insert($0.typed).inserted }.prefix(5)) : []
        guard !added.isEmpty else {
            return chosen
        }
        let readable = chosen.filter { $0.readableGain == originalLeftover }
        return Array(readable.prefix(Self.maxTotalAlternatives - added.count)) + added
    }

    /// alternatives を convert (打った列を辞書だけで変換した 1 番目の候補) で比べ、元の列 original より十分よい 1 つ。無ければ nil。
    /// 点は (替えた列の候補の点 − 元の列の候補の点) + 空間の点。元の列に読めない並びがあり、替えた列で減るときは閾値を下げる。
    /// deadline を過ぎたら、残りの替えた列は変換しない (辞書のまだ読んでいない所を初めて引くと 1 回で 1 秒を越えることがある)
    /// 替えた列の変換と照らし合わせる形: 読み (入力中の字) と、英字の要素として入れた英字 (英字の打ち分けで英字のまま入れた字) と、
    /// そのまとまりごとの語 (続けて入れた英字の並び)。composer が無ければ今までどおり (全部ローマ字かなの入力として読み、候補の英字は 1 字も許さない)
    static func expected(_ keys: String, composer: ((String) -> ComposingText)?) -> (reading: String, latin: String, words: [String]) {
        guard let composer else {
            return (Self.romanReading(keys), "", [])
        }
        let composing = composer(keys)
        var latin = ""
        var words: [String] = []
        var current = ""
        for element in composing.input {
            if element.inputStyle == .direct, case let .character(c) = element.piece, c.isASCII, c.isLetter {
                latin.append(c)
                current.append(c)
            } else if !current.isEmpty {
                words.append(current)
                current = ""
            }
        }
        if !current.isEmpty {
            words.append(current)
        }
        return (composing.convertTarget, latin, words)
    }

    /// 元の入力で英字と決まった表の英単語 (この字数から) が、替えた列でかなに崩れる形は、読み 1 字あたりの点がこれ以上の、ふつうの日本語になるときだけ使う。
    /// soccerha の h を y に替えると そっせりゃ と読め、英字の点が低いぶん差が大きく出る (今日はsoccerは高い → 今日はそっせりゃ高い)。
    /// 打ち間違いが表の語を作った所 (konosyousetu の打ち間違い konosyiusetu の nosy) は、直した形がふつうの日本語なので残る
    static let brokenWordLength = 4
    static let brokenWordLine = -4.5

    /// 替えた列の候補の英字を使ってよいか: 候補の英字が打ち分けで英字のまま入れた字とちょうど同じで、その英字のまとまりがどれも、
    /// 表の英単語 (英単語の表・社名と製品名の表・文脈の表・覚えた英字の語) で、元の入力にもそのまま英字のまとまりとしてあるとき (originalWords は小文字)。
    /// 打ち間違いでできた読めない並び (kitqi) や、表に無い名前を替えてできた並び (表の語に見える頭だけの並びも) は使わない
    static func latinAllowed(_ candidate: Candidate, expected: (reading: String, latin: String, words: [String]), originalWords: Set<String>,
                             known: (String) -> Bool) -> Bool {
        Self.latinMatches(candidate, allowed: expected.latin)
            && expected.words.allSatisfy { known($0) && originalWords.contains($0.lowercased()) }
            && (Double(candidate.value) >= Self.brokenWordLine * Double(max(1, expected.reading.count)) || originalWords.allSatisfy { word in
                word.count < Self.brokenWordLength || !known(word) || expected.words.contains { $0.lowercased() == word }
            })
    }

    /// 候補の英字が、打ち分けで英字のまま入れた字 (allowed) とちょうど同じか (allowed が空なら、英字が 1 字も無いか)
    static func latinMatches(_ candidate: Candidate, allowed: String) -> Bool {
        String(candidate.text.filter { $0.isASCII && $0.isLetter }) == allowed
    }

    /// composer: 替えた列の入力の作り方 (英字の語を含む入力では、キーボードと同じく英字の打ち分けに通した入力。convert もそれで変換する)。
    /// 渡すと、読みの照らし合わせをその入力の読みで、英字の照らし合わせを「打ち分けで英字のまま入れた字と同じなら使う」で行う
    public static func choose(original: String, alternatives: [HaniWordTypoAlternative], deadline: Date? = nil, readableLine: Double = HaniWordTypo.readableThreshold,
                              readableMargin: Double? = nil, composer: ((String) -> ComposingText)? = nil, convert: (String) -> Candidate?) -> HaniWordTypoChoice? {
        guard !alternatives.isEmpty, let base = convert(original) else {
            return nil
        }
        var best: HaniWordTypoChoice?
        // 元の入力の英字のまとまり (替えた列の英字は、この中の表の英単語だけを許す)
        let originalWords = Set(Self.expected(original, composer: composer).words.map { $0.lowercased() })
        // 1 字足す型: 比べ終えた物の変換の点 (1 つでも比べずに終えたら使わない)
        var insertionValues: [Double] = []
        var insertionBest: HaniWordTypoChoice?
        var insertionsComplete = true
        // 読めない所を置き換え・入れ替えで直した替え方の変換の点 (readableMargin のとき、1 番の替え方が 2 番目よりその差以上よいときだけ使う)
        var readableValues: [Double] = []
        // 自信の強さを見るための、比べた替え方の全部 (時間切れで比べ残しがあれば complete が false)
        var compared: [(alternative: HaniWordTypoAlternative, candidate: Candidate, gain: Double, passes: Bool)] = []
        var complete = true
        for (order, alternative) in alternatives.enumerated() {
            if let deadline, order >= Self.minimumEvaluations, Date() > deadline {
                complete = false
                if alternatives[order...].contains(where: { $0.kind == .insertion }) {
                    insertionsComplete = false
                }
                break
            }
            guard let candidate = convert(alternative.typed), candidate.text != base.text else {
                continue
            }
            // 替えた列の読みそのものの変換だけを使う (変換器がさらに別の読みに直した候補 (ぐら → 庫 など) は重ねない)
            let expected = Self.expected(alternative.typed, composer: composer)
            guard HaniWordCandidates.reading(of: candidate) == HaniWordCandidates.katakana(expected.reading) else {
                continue
            }
            // 替えた列の候補に英字が残るなら (読めない並び) 使わない。英単語の綴りの直しはここではしない。
            // 英字の語を含む入力 (composer あり) では、打ち分けで英字のまま入れた字と同じで、表の英単語の英字だけを許す
            guard Self.latinAllowed(candidate, expected: expected, originalWords: originalWords, known: HaniWordAutoEnglish.isKnownLatinWord) else {
                continue
            }
            let conversionGain = Double(candidate.value) - Double(base.value)
            let gain = conversionGain + alternative.spatial + alternative.timing
            compared.append((alternative, candidate, gain, alternative.kind != .insertion && gain >= (alternative.readableGain > 0 ? readableLine : Self.threshold)))
            if alternative.kind == .insertion {
                insertionValues.append(Double(candidate.value))
                if insertionBest.map({ gain > $0.gain }) ?? true {
                    insertionBest = HaniWordTypoChoice(alternative: alternative, candidate: candidate, gain: gain, conversionGain: conversionGain)
                }
                continue
            }
            if alternative.readableGain > 0 {
                readableValues.append(Double(candidate.value))
            }
            // 読めない所を置き換え・入れ替えで直した替え方の線は readableLine (1 字足す型は下で readableThreshold のまま)
            let needed = alternative.readableGain > 0 ? readableLine : Self.threshold
            guard gain >= needed else {
                continue
            }
            if best.map({ gain > $0.gain }) ?? true {
                best = HaniWordTypoChoice(alternative: alternative, candidate: candidate, gain: gain, conversionGain: conversionGain)
            }
        }
        if let readableMargin, let chosen = best, chosen.alternative.readableGain > 0 {
            var others = readableValues
            if let own = others.firstIndex(of: Double(chosen.candidate.value)) {
                others.remove(at: own)
            }
            if let second = others.max(), Double(chosen.candidate.value) - second < readableMargin {
                best = nil
            }
        }
        // 1 字足す型は、足す字の違う替え方の中で変換の点が 2 番目より insertionMargin 以上よく、閾値を越えたときだけ
        if insertionsComplete, let candidate = insertionBest {
            let sorted = insertionValues.sorted(by: >)
            let margin = sorted.count >= 2 ? sorted[0] - sorted[1] : .infinity
            let needed = candidate.alternative.readableGain > 0 ? Self.readableThreshold : Self.threshold
            if margin >= Self.insertionMargin, candidate.gain >= needed, best.map({ candidate.gain > $0.gain }) ?? true {
                best = candidate
            }
        }
        if let chosen = best {
            let others = compared.filter { $0.candidate.text != chosen.candidate.text }.sorted { $0.gain > $1.gain }
            best?.confident = complete && Self.isConfident(chosen, lead: others.first.map { chosen.gain - $0.gain } ?? .infinity)
            best?.runnerUp = others.first { $0.passes }.map { ($0.alternative, $0.candidate) }
        }
        return best
    }

    /// 自信が強い直しの線: gain・2 番目との差・1 音あたりの変換の点。3 つとも越えたときだけ 1 番目に出す
    /// (ふつうに打った 25,001 行で 1 番目が替わった行は 0、隣のキーを押した 2,000 行の 13% が 1 番目で直る。
    /// 2 番目との差が 8 に足りないと、辞書に無い英字の名前を打った文を直してしまうことがある)
    static let confidentGain = 12.0
    static let confidentLead = 8.0
    static let confidentValuePerMora = -3.5

    /// 打ったとおりでは読めない字が残る列で、1 字を隣のキーに替えると読めるようになり、ほかの替え方より十分よいか。
    /// 打ったとおりで読める列は、どんなに点がよくても 1 番目を替えない
    static func isConfident(_ choice: HaniWordTypoChoice, lead: Double) -> Bool {
        choice.alternative.kind == .substitution && choice.alternative.readableGain > 0
            && choice.gain >= Self.confidentGain && lead >= Self.confidentLead
            && Double(choice.candidate.value) / Double(max(1, Self.moraCount(choice.alternative.typed))) >= Self.confidentValuePerMora
    }

    /// 打った列をローマ字として左から読んだ音の数 (促音・最後の n は 1 音。読めずに残った字は数えない)
    static func moraCount(_ typed: String) -> Int {
        let c = Array(typed)
        func vowel(_ i: Int) -> Bool { i < c.count && "aiueo".contains(c[i]) }
        func starts(_ i: Int, _ text: String) -> Bool { i + text.count <= c.count && String(c[i ..< i + text.count]) == text }
        /// i から始まる 1 音の字数 (読めなければ 0)
        func length(_ i: Int) -> Int {
            if starts(i, "xtsu") { return 4 }
            if starts(i, "xtu") || starts(i, "ltu") { return 3 }
            if c[i] == "x" || c[i] == "l" {
                if i + 2 < c.count, c[i + 1] == "y", "auo".contains(c[i + 2]) { return 3 }
                return vowel(i + 1) ? 2 : 0
            }
            if let next = i + 1 < c.count ? c[i + 1] : nil, vowel(i + 2) {
                if next == "y", "kgsztdnhbpmrcj".contains(c[i]) { return 3 }
                if next == "h", "sctdw".contains(c[i]) { return 3 }
                if next == "s", c[i] == "t" { return 3 }
                if next == "w", "td".contains(c[i]) || ("kg".contains(c[i]) && c[i + 2] == "a") { return 3 }
            }
            if "jfvq".contains(c[i]), vowel(i + 1) { return 2 }
            if starts(i, "nn") { return 2 }
            if vowel(i) { return 1 }
            return "kgsztdnhbpmyrwc".contains(c[i]) && vowel(i + 1) ? 2 : 0
        }
        var (i, count) = (0, 0)
        while i < c.count {
            guard c[i].isASCII, c[i].isLowercase else {
                (i, count) = (i + 1, count + 1)
                continue
            }
            let read = length(i)
            if read > 0 {
                (i, count) = (i + read, count + 1)
            } else if c[i] == "n" && !vowel(i + 1) && !(i + 1 < c.count && c[i + 1] == "y") {
                (i, count) = (i + 1, count + 1)
            } else if i + 1 < c.count, c[i + 1] == c[i], !vowel(i) {
                (i, count) = (i + 1, count + 1)
            } else {
                i += 1
            }
        }
        return count
    }

    /// 読めずに残った所が 2 か所ある列で、所ごとに 1 字足して読めるようにする替え方を組み合わせ (全部の組。多くて 5 × 5)、確かな物だけ選ぶ。
    /// 組み合わせは 1 字足す型と同じ決まり (全部読める・足す字の違う組み合わせどうしの差が insertionMargin 以上・閾値)。
    /// deadline を過ぎたら、そこでやめる (nil)
    public static func choosePair(original: String, insertable: [Bool]? = nil, deadline: Date? = nil, composer: ((String) -> ComposingText)? = nil,
                                  convert: (String) -> Candidate?) -> HaniWordTypoChoice? {
        let characters = Array(original)
        let leftover = Self.leftoverLatinCount(original)
        guard leftover >= 2, characters.count >= 3 else {
            return nil
        }
        // 所ごとの、1 字足して読めない字が 1 つ減る替え方
        var spots: [Int: [Character]] = [:]
        for index in 0 ..< characters.count - 1 {
            let c = characters[index]
            let next = characters[index + 1]
            guard c.isASCII, c.isLetter, c.isLowercase, !Self.isKanaClose(c), c != "n", next != c,
                  insertable.map({ index < $0.count && $0[index] }) ?? true else {
                continue
            }
            if c == "t", index + 2 < characters.count, next == "c", characters[index + 2] == "h" {
                continue
            }
            for v in ["a", "i", "u", "e", "o"] as [Character] {
                var replaced = characters
                replaced.insert(v, at: index + 1)
                if Self.leftoverLatinCount(String(replaced)) == leftover - 1 {
                    spots[index, default: []].append(v)
                }
            }
        }
        guard spots.count == 2, let base = convert(original) else {
            return nil
        }
        let originalWords = Set(Self.expected(original, composer: composer).words.map { $0.lowercased() })
        let order = spots.keys.sorted()
        var results: [(alternative: HaniWordTypoAlternative, candidate: Candidate, value: Double)] = []
        // 2 か所の足し方の組を全部比べる (1 か所だけ足した列は、もう 1 か所が読めないままなので、点で足す字を絞れない)
        for first in spots[order[0]] ?? [] {
            for second in spots[order[1]] ?? [] {
                if let deadline, Date() > deadline {
                    return nil
                }
                var replaced = characters
                replaced.insert(second, at: order[1] + 1)
                replaced.insert(first, at: order[0] + 1)
                let text = String(replaced)
                let expected = Self.expected(text, composer: composer)
                guard Self.leftoverLatinCount(text) == 0, let candidate = convert(text), candidate.text != base.text,
                      HaniWordCandidates.reading(of: candidate) == HaniWordCandidates.katakana(expected.reading),
                      Self.latinAllowed(candidate, expected: expected, originalWords: originalWords, known: HaniWordAutoEnglish.isKnownLatinWord) else {
                    continue
                }
                let alternative = HaniWordTypoAlternative(typed: text, index: order[0] + 1, from: characters[order[0]], to: first, spatial: 2 * Self.insertionWeight, readableGain: leftover, kind: .pair)
                results.append((alternative, candidate, Double(candidate.value)))
            }
        }
        let sorted = results.sorted { $0.value > $1.value }
        guard let best = sorted.first else {
            return nil
        }
        if sorted.count >= 2, best.value - sorted[1].value < Self.insertionMargin {
            return nil
        }
        let conversionGain = best.value - Double(base.value)
        let gain = conversionGain + best.alternative.spatial
        guard gain >= Self.readableThreshold else {
            return nil
        }
        return HaniWordTypoChoice(alternative: best.alternative, candidate: best.candidate, gain: gain, conversionGain: conversionGain)
    }

    /// 候補の一覧に混ぜる。1 番目は替えない。同じ字の候補が 2 番目より後ろにあれば 2 番目へ上げ、無ければ 2 番目に入れる。
    /// 1 番目と同じ字なら混ぜない (nil)
    public static func merge(_ candidates: [Candidate], typo: Candidate, position: Int = 1) -> [Candidate]? {
        if candidates.first?.text == typo.text {
            return nil
        }
        var result = candidates
        let at = min(position, result.count)
        if let index = result.firstIndex(where: { $0.text == typo.text }) {
            if index <= at {
                return nil
            }
            result.remove(at: index)
        }
        result.insert(typo, at: min(at, result.count))
        return result
    }

    /// 自信の強い直しを混ぜる: 1 番目に直し、2 番目に打ったとおりの字 (typed。無ければ今の 1 番目)、3 番目に次によい直し。
    /// 直しがもう 1 番目なら混ぜない (nil)
    ///
    /// 直した読みのほかの変換 others があれば、打ち間違えた読みの候補と次によい直しの代わりに、それを並べる。残すのは、直しが外れたときの
    /// ための打ったとおりの字 (2 番目) と、打った英字 typedKeys そのまま (最後。知らない英単語を打っていたとき)
    public static func mergeFirst(_ candidates: [Candidate], typo: Candidate, typed: Candidate?, runnerUp: Candidate?, others: [Candidate] = [], typedKeys: String = "") -> [Candidate]? {
        guard let first = candidates.first, first.text != typo.text else {
            return nil
        }
        let second = typed ?? first
        var head = [typo, second]
        if let runnerUp, others.isEmpty, !head.contains(where: { $0.text == runnerUp.text }) {
            head.append(runnerUp)
        }
        for other in others where !head.contains(where: { $0.text == other.text }) {
            head.append(other)
        }
        let rest = others.isEmpty ? candidates : candidates.filter { $0.text == typedKeys }
        return head + rest.filter { candidate in !head.contains { $0.text == candidate.text } }
    }

    /// 直しの候補を、直した読みを AI で変換した一覧 results の 1 番目に替える (辞書だけの変換は 庭に咲く を 庭に昨 にすることがある)。
    /// 辞書の 1 番目とほかの変換は、AI の一覧のうしろに残す
    public static func refining(_ choice: HaniWordTypoChoice, results: [Candidate], reading: String) -> HaniWordTypoChoice {
        var choice = choice
        choice.unrefined = nil
        guard let best = HaniWordCandidates.firstExactReading(results, reading: reading) else {
            return choice
        }
        choice.others = Self.otherConversions(results + [choice.candidate] + choice.others, reading: reading, chosen: best)
        choice.candidate = best
        return choice
    }

    /// 直した列の変換の一覧 results のうち、読み全体 reading の変換で、直し chosen と字の違う物 (一覧の順のまま)
    public static func otherConversions(_ results: [Candidate], reading: String, chosen: Candidate) -> [Candidate] {
        let reading = HaniWordCandidates.katakana(reading)
        var seen: Set<String> = [chosen.text]
        return results.filter { candidate in
            HaniWordCandidates.reading(of: candidate) == reading && !HaniWordKaomoji.containsKaomoji(candidate) && seen.insert(candidate.text).inserted
        }
    }
}

/// 利用者の打鍵に合わせる: 後で消されなかった確定の打鍵の触れた位置から、キーごとの平均のずれを出す。縦と横は別。
/// キーごとに直近 60 打鍵を持ち (キーごとにまとめて並べ、打った順は残さない。順が残ると打った文が読み取れるため)、キーに 50 打鍵たまったらそのキーの平均、たまるまでは全部のキーの平均 (200 打鍵から)。
/// 記録は端末の中 (キーボードの拡張の置き場) にだけ置く
public struct HaniWordTouchAdaptation: Codable, Sendable, Equatable {
    public struct Sample: Codable, Sendable, Equatable {
        public var key: String
        public var dx: Double
        public var dy: Double
    }

    public static let perKeyWindow = 60
    public static let perKeyMinimum = 50
    public static let overallMinimum = 200

    public var portrait: [Sample] = []
    public var landscape: [Sample] = []
    /// 打鍵の間の時間 (ms)。左右の手をまたぐ組と同じ手の組で別に、直近 intervalWindow 個 (字・並びは持たない)
    public var crossIntervals: [Int]?
    public var sameIntervals: [Int]?

    public static let intervalWindow = 1000

    public init() {}

    /// 確定した打鍵の間を 1 つ足す
    public mutating func addInterval(milliseconds: Int, crossHands: Bool) {
        guard milliseconds >= 0, milliseconds <= HaniWordKeyTiming.maximumInterval else {
            return
        }
        var list = (crossHands ? self.crossIntervals : self.sameIntervals) ?? []
        list.append(milliseconds)
        if list.count > Self.intervalWindow {
            list.removeFirst(list.count - Self.intervalWindow)
        }
        if crossHands {
            self.crossIntervals = list
        } else {
            self.sameIntervals = list
        }
    }

    /// 打鍵の間の分布
    public var timing: HaniWordKeyTiming {
        HaniWordKeyTiming(cross: self.crossIntervals ?? [], same: self.sameIntervals ?? [])
    }

    /// 確定した打鍵を 1 つ足す (key はそのつもりだったキー)。キーの外れた位置・字のキーでないものは足さない
    public mutating func add(key: Character, touch: HaniWordTouchPoint, landscape: Bool) {
        let lower = Character(key.lowercased())
        guard HaniWordKeyLayout.centers[lower] != nil, touch.isPlausible, touch.dx.magnitude <= 0.8, touch.dy.magnitude <= 0.8 else {
            return
        }
        let sample = Sample(key: String(lower), dx: touch.dx, dy: touch.dy)
        if landscape {
            Self.insert(sample, into: &self.landscape)
        } else {
            Self.insert(sample, into: &self.portrait)
        }
    }

    /// 同じキーのまとまりの終わりに足し、そのキーが perKeyWindow 個を超えたら古い物を 1 つ落とす
    private static func insert(_ sample: Sample, into samples: inout [Sample]) {
        let first = samples.firstIndex { $0.key >= sample.key } ?? samples.count
        let end = samples[first...].firstIndex { $0.key != sample.key } ?? samples.count
        samples.insert(sample, at: end)
        if end - first + 1 > Self.perKeyWindow {
            samples.remove(at: first)
        }
    }

    /// キーごとにまとめて並べ、キーごとに新しい perKeyWindow 個だけ残す (ほかのキーとの前後は残らない)
    static func grouped(_ samples: [Sample]) -> [Sample] {
        let byKey = Dictionary(grouping: samples, by: \.key)
        return byKey.keys.sorted().flatMap { (byKey[$0] ?? []).suffix(Self.perKeyWindow) }
    }

    /// キーごとの平均のずれ (空間のモデルの bias)
    public func bias(landscape: Bool) -> [Character: HaniWordTouchPoint] {
        let samples = landscape ? self.landscape : self.portrait
        var overall: HaniWordTouchPoint?
        if samples.count >= Self.overallMinimum {
            let n = Double(samples.count)
            overall = HaniWordTouchPoint(dx: samples.map(\.dx).reduce(0, +) / n, dy: samples.map(\.dy).reduce(0, +) / n)
        }
        var byKey: [Character: [Sample]] = [:]
        for sample in samples {
            guard let key = sample.key.first else {
                continue
            }
            byKey[key, default: []].append(sample)
        }
        var result: [Character: HaniWordTouchPoint] = [:]
        for key in HaniWordKeyLayout.centers.keys {
            if let own = byKey[key], own.count >= Self.perKeyMinimum {
                let n = Double(own.count)
                result[key] = HaniWordTouchPoint(dx: own.map(\.dx).reduce(0, +) / n, dy: own.map(\.dy).reduce(0, +) / n)
            } else if let overall {
                result[key] = overall
            }
        }
        return result
    }

    public static func load(from url: URL) -> HaniWordTouchAdaptation {
        guard let data = try? Data(contentsOf: url),
              var decoded = try? JSONDecoder().decode(HaniWordTouchAdaptation.self, from: data) else {
            return HaniWordTouchAdaptation()
        }
        // 前の版が打った順に書いた記録も、読んだ所でまとめ直す
        decoded.portrait = Self.grouped(decoded.portrait)
        decoded.landscape = Self.grouped(decoded.landscape)
        return decoded
    }

    public func save(to url: URL) {
        guard let data = try? JSONEncoder().encode(self) else {
            return
        }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: [.atomic])
    }
}
