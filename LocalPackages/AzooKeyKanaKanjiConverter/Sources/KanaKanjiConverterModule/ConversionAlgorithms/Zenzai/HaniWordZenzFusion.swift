//
//  HaniWordZenzFusion.swift
//  HaniWord: AI (zenz) の変換の 1 番を、辞書だけの変換の候補・途中で作った候補と比べ直して選ぶ (Windows 版の変換サーバーの fusionChoose の骨組み)。
//
//  zenz の変換は「辞書の候補を 1 字ずつ見て、モデルが別の字を好めばそこから作り直す」を繰り返す。1 字ごとの好みだけで進むので、文の全体では僅差の
//  別の区切り (副詞＋名詞 → 別の副詞＋カタカナ語) や、似た読みの別の語に、辞書の点がどれだけ悪くても替わる。ここで候補の全体を同じ物差しで比べ直す:
//    点 = zenz の対数確率 (候補の全体、文の終わりまで) + words × 語数 + lattice × (辞書の道の点の差のうち latticeDeadZone を超えた分) − headParticle
//  - 辞書の道の点は、語数が AI の候補より少ない候補だけに効かせる (語数が同じ候補どうしでは、辞書の値の小さな差や値の壊れに引っ張られる)
//  - headParticle は、文の頭で助詞から始まる候補から引く
//  重みは Windows 版と同じ値。語ごとの例外は持たない。
//
//  Windows 版と違う所:
//  - 辞書の道の点が AI の答えより latticeDeadZone を超えて良い候補だけを比べる。辞書の点が大差ない候補まで比べると、モデルの対数確率の合計だけで
//    同音の別の語に替わる (よっては/囲碁 → よって/背後) ことが多い。測った文では、直る行はほとんど減らず (31 → 29)、悪くなる行が減った (14 → 8)。
//    計算する回数も減る
//  - 読みの区切りが AI の答えと同じ語は、比べる候補でも AI の語 (字) を残す (keepingWords)。比べ直すのは区切りが違う所だけで、同じ区切りの
//    同音の語 (気密・機密) の選びはモデルの 1 字ごとの選びに任せる (対数確率の合計で選び直すと、悪くなる方が多かった)。
//    AI の語が読みをそのままカタカナにしただけのもの (アー) は、字を選んだとは言えないので残さない
//  - 比べる候補は 4 つまで (Windows 版は 8 つまで。4 つで、測った文の結果が 8 つのときと変わらなかった)
//
//  写していないもの (Windows 版の fusionChoose にあるもの): 漢字 1 字の切れ端を熟語に差し替えた候補・分野の語に差し替えた候補・文の終わりの句・成句の守り・
//  名詞の並び (と・や) の候補・絵文字と形容動詞の「な」の見分け。
//

import Foundation
import SwiftUtils

public enum HaniWordZenzFusion {
    /// 比べ直すか。切るときは false (AI の 1 番をそのまま出す、前の動き)
    nonisolated(unsafe) public static var isEnabled = azkDevEnvironment["AZK_FUSION"] != "0"
    /// AI の答えが辞書だけの変換の 1 番と同じときも比べ直すか (既定は切: 2 つが一致しているので、計算を省く)
    nonisolated(unsafe) static var reselectsWhenDictionaryAgrees = azkDevEnvironment["AZK_FUSION_AGREED"] == "1"
    /// 比べる候補の数の上限 (AI の答えを含む)
    nonisolated(unsafe) static var maxPool = Int(knob("AZK_FUSION_K", 4))

    struct Weights {
        /// 語 1 つごとに足す点
        var words: Float = knob("AZK_FUSION_WORDS", -0.25)
        /// 辞書の道の点の差に掛ける重み
        var lattice: Float = knob("AZK_FUSION_LAT", 0.3)
        /// 辞書の道の点の差のうち、効かせない幅 (差がこれ以下の候補は比べない)
        var latticeDeadZone: Float = knob("AZK_FUSION_LAT_DEADZONE", 5)
        /// 文の頭で、頭の語が助詞の候補から引く点
        var headParticle: Float = knob("AZK_FUSION_HEAD_PARTICLE", 2)
    }
    nonisolated(unsafe) static var weights = Weights()

    private static func knob(_ key: String, _ value: Float) -> Float {
        azkDevEnvironment[key].flatMap(Float.init) ?? value
    }

    /// 比べる候補 1 つ
    struct Entry {
        var data: [DicdataElement]
        /// zenz の対数確率 (候補に共通する頭の分は除いてあってよい。順は変わらない)
        var logProbability: Float
        /// 辞書の道の点 (KanaKanjiConverter.pathValue)
        var pathValue: Float
    }

    /// AI の答えを比べ直してよいか。利用者が新しく作った語・単語登録した語・読み間違いの本来の形を含むときは比べ直さない
    /// (比べ直しはモデルの点が主で、モデルの知らないその語を外してしまう)
    static func canReselect(_ best: Candidate) -> Bool {
        !best.data.contains {
            ($0.metadata.contains(.isLearned) && $0.metadata.contains(.isFromUserDictionary))
                || $0.metadata.contains(.isReadingCorrection) || $0.metadata.contains(.isUserRegistered)
        }
    }

    /// other のうち、読みの区切りが best と同じ語を best の語に替えた並び。区切りが違う所は other の語のまま。
    /// 字が同じ語 (前後の語とのつながりが other に合っている) と、best の語が読みをそのままカタカナにしただけのときも other のまま
    static func keepingWords<T>(of best: [T], in other: [T], element: (T) -> DicdataElement) -> [T] {
        var result: [T] = []
        result.reserveCapacity(other.count)
        var i = 0
        // best の i 番目の語の頭の、読みの中での位置
        var start = 0
        var position = 0
        for item in other {
            let data = element(item)
            while i < best.count, start < position || (start == position && element(best[i]).ruby.isEmpty) {
                start += element(best[i]).ruby.count
                i += 1
            }
            if i < best.count, start == position, !data.ruby.isEmpty, element(best[i]).ruby == data.ruby, element(best[i]).word != data.word,
               element(best[i]).word != data.ruby {
                result.append(best[i])
            } else {
                result.append(item)
            }
            position += data.ruby.count
        }
        return result
    }

    /// 比べる候補の並び。先頭は AI の答え、そのあとは、辞書の道の点が AI の答えより latticeDeadZone を超えて良いものを、辞書の値の高い順に maxPool まで。
    /// 読みが入力とちょうど同じものだけ (同じ字の候補は、辞書の値の高い方の区切りを残す。AI の答えの区切りは替えない)
    static func pool<T>(
        best: T,
        others: [T],
        reading: String,
        isExcluded: (Candidate) -> Bool,
        candidate: (T) -> Candidate,
        pathValue: ([DicdataElement]) -> Float,
        weights: Weights = Self.weights
    ) -> [(item: T, pathValue: Float)] {
        var index = [candidate(best).text: 0]
        var pool = [best]
        for other in others {
            let c = candidate(other)
            guard !c.text.isEmpty, c.data.map(\.ruby).joined() == reading, !isExcluded(c) else {
                continue
            }
            if let i = index[c.text] {
                if i != 0 && c.value > candidate(pool[i]).value {
                    pool[i] = other
                }
            } else {
                index[c.text] = pool.count
                pool.append(other)
            }
        }
        let bestValue = pathValue(candidate(best).data)
        let better = pool.dropFirst()
            .map { (item: $0, pathValue: pathValue(candidate($0).data)) }
            .filter { $0.pathValue - bestValue > weights.latticeDeadZone }
            .sorted { candidate($0.item).value > candidate($1.item).value }
        return [(best, bestValue)] + better.prefix(max(0, Self.maxPool - 1))
    }

    /// 選ぶ候補の番号。entries の先頭は AI の答えで、同点なら前のもの
    static func selectedIndex(_ entries: [Entry], leftSideContext: String, weights: Weights = Self.weights) -> Int {
        guard let best = entries.first else {
            return 0
        }
        var selected = 0
        var selectedScore = -Float.infinity
        for (i, entry) in entries.enumerated() {
            let score = Self.score(entry, against: best, leftSideContext: leftSideContext, weights: weights)
            if score > selectedScore {
                selectedScore = score
                selected = i
            }
        }
        return selected
    }

    static func score(_ entry: Entry, against best: Entry, leftSideContext: String, weights: Weights = Self.weights) -> Float {
        let difference = entry.pathValue - best.pathValue
        let effective = entry.data.count < best.data.count ? max(0, difference - weights.latticeDeadZone) : 0
        return entry.logProbability + weights.words * Float(entry.data.count) + weights.lattice * effective
            - (Self.startsWithParticleAtSentenceHead(entry.data, leftSideContext: leftSideContext) ? weights.headParticle : 0)
    }

    /// 文の頭か (左の文脈が空か、文の終わりの字・改行で終わる)。空白は読み飛ばす
    static func isSentenceHead(_ leftSideContext: String) -> Bool {
        guard let last = leftSideContext.last(where: { !$0.isWhitespace || $0.isNewline }) else {
            return true
        }
        return last.isNewline || "。！？.!?".contains(last)
    }

    /// 文の頭で、頭の語 (読みのある最初の語) が助詞か
    static func startsWithParticleAtSentenceHead(_ data: [DicdataElement], leftSideContext: String) -> Bool {
        guard let head = data.first(where: { !$0.ruby.isEmpty }), CIDData.isJoshi(cid: head.lcid) else {
            return false
        }
        return Self.isSentenceHead(leftSideContext)
    }

    /// zenz に渡した左の文脈
    static func leftSideContext(of config: ConvertRequestOptions.ZenzaiVersionDependentMode) -> String {
        switch config {
        case .v2(let mode): mode.leftSideContext ?? ""
        case .v3(let mode): mode.leftSideContext ?? ""
        }
    }
}

/// HaniWord: 頭の重なる並びを木にまとめたもの (同じ頭は 1 回だけ計算する)。各並びの最後の字 (文の終わりの印) は当てるだけで読ませないので、木には入れない
struct HaniWordTokenTree {
    struct Node {
        var token: Int32
        /// 並びの中での位置
        var depth: Int
        /// この節を通る並びの番号
        var sequences: [Int32]
        fileprivate var children: [Int32: Int] = [:]
    }

    private(set) var nodes: [Node] = []
    /// 並びごとの、節の番号の列
    private(set) var paths: [[Int]] = []
    private var roots: [Int32: Int] = [:]

    mutating func append(_ tokens: some Collection<Int32>, sequence: Int32) {
        var path: [Int] = []
        path.reserveCapacity(tokens.count)
        for (depth, token) in tokens.dropLast().enumerated() {
            let existing = path.last.map { self.nodes[$0].children[token] } ?? self.roots[token]
            let id: Int
            if let existing {
                id = existing
                self.nodes[id].sequences.append(sequence)
            } else {
                id = self.nodes.count
                self.nodes.append(Node(token: token, depth: depth, sequences: [sequence]))
                if let parent = path.last {
                    self.nodes[parent].children[token] = id
                } else {
                    self.roots[token] = id
                }
            }
            path.append(id)
        }
        self.paths.append(path)
    }
}
