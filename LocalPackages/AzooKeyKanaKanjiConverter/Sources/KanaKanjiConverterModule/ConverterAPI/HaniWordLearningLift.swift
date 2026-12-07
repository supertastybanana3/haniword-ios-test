//
//  HaniWordLearningLift.swift
//  HaniWord (iPad、2026-12-05 学習の効きすぎの根の直し・12-06 文脈と回数で効き方を変える形に): 学習の語の点を、辞書の値からの上限つきの持ち上げに抑える。
//  azooKey の学習の点 (−1 − 4/読みの字数 − 3(1 − 回数/255)³) は、その語の辞書の値・前後の語・選んだ回数をほとんど見ない固定の点なので、
//  1 回選んだだけのまれな語・送り仮名のない形・となりとつないだ要素が、別の文の同じ読みに割り込む (学習の守りの表に無い語は全部)。
//  - 辞書に同じ読み・同じ字の語がある学習の語: 点を「その語の辞書の値 ＋ 持ち上げ」までに抑える (今の点は上限に残す)。
//    持ち上げは 1 回目 firstLift、選ぶたびに増えて selectionsToMax 回で maxLift
//    (まれな語ほど辞書の値が低いので、1 回では別の文に勝てず、選び続ければ勝つ。値の近い同音語は 1 回で替わる)
//  - 同じ字の語が無い学習の要素 (となりとつないだ要素・文節の並び): 辞書の語だけで切り分けられるなら、切り分けた道の値 ＋ 持ち上げまでに抑える
//    (12-05 の形では固定の点のままで、語＋助詞 を 1 回確定すると、別の文の同じ読みの並びに割り込んだ)
//  - 入力の全体が学習の要素の読みとちょうど同じとき (同じ並びの打ち直し) は、今までの学習の点のまま (exactLift で上限を付けられる)。
//    格子の点には入れず (格子の節は打ち足しても使い回される)、候補を並べるとき (promotingExactLearned) に差を足す
//  辞書の語で切り分けられない要素と、内容語だけを並べた要素 (どちらも利用者が新しく作った語) は今の点のまま。
//  回数は確定の仕方ごとの単位で数える (ふつう 2・弱め 1・強め 3。Strength)
//

import Foundation
import SwiftUtils

public enum HaniWordLearningLift {
    /// 抑えるか (試験で前後を比べるため。既定は真)
    nonisolated(unsafe) public static var enabled = true
    /// ふつうの確定 1 回目の持ち上げ (別の文の中で使うとき)。2026-12-06: 4 → 1。自作の組 (公開の辞書から機械的に作った、学習の守りの表に無い語 246 組・
    /// 別の文 738) で、先に決めた決まり〈同じ読みの打ち直しで 1 番目が今の式以上・値の差 2 以上のまれな語が別の文に割り込む割合 5% 以下、を満たす
    /// うちいちばん大きい値〉で 0.5・1・2 から選んだ (1 回選んだあと別の文に割り込む: 今の式 572・持ち上げ 4 は 363・この値で 64)
    nonisolated(unsafe) public static var firstLift: Float = 1.0
    /// 持ち上げの上限
    nonisolated(unsafe) public static var maxLift: Float = 4.0
    /// 上限に届く回数 (ふつうの確定の回数で数える)
    nonisolated(unsafe) public static var selectionsToMax: Float = 4

    /// 2026-12-06: 入力の全体が学習の要素の読みとちょうど同じとき (同じ並びの打ち直し) の持ち上げの上限。既定は上限なし = 今までの azooKey の学習の点のまま
    /// (その読みでその語を選んだのだから、同じ読みを打ち直したときは値の差によらず今までどおり出す)。格子の点には入れず (格子の節は打ち足しても
    /// 使い回されるため)、候補を並べるとき (promotingExactLearned) に、格子で使った点との差を足す
    nonisolated(unsafe) public static var exactLift: Float = .infinity
    /// 2026-12-06: 同じ字の語が辞書に無い学習の要素 (となりとつないだ要素) も、辞書の語で切り分けた道の値＋持ち上げまでに抑えるか
    nonisolated(unsafe) public static var capsComposedElements = true

    /// 格子で抑えた学習の要素の、同じ並びの打ち直しのときとの持ち上げの差 ((読み<TAB>表記) → 差)
    private static let withheldLock = NSLock()
    nonisolated(unsafe) private static var withheld: [String: Float] = [:]

    static func noteWithheld(key: String, amount: Float) {
        withheldLock.lock(); defer { withheldLock.unlock() }
        if amount > 0 {
            if withheld.count >= 4096 && withheld[key] == nil {
                withheld.removeAll()
            }
            withheld[key] = amount
        } else if withheld[key] != nil {
            withheld[key] = nil
        }
    }

    /// 学習を忘れた・空にしたときに呼ぶ
    public static func clearWithheld() {
        withheldLock.lock(); defer { withheldLock.unlock() }
        withheld.removeAll()
    }

    /// 同じ字の 2 つの候補をまとめるときに残す候補。どちらを残すかは今までどおり (candidate のほうが値が高いか読みが長ければ candidate、でなければ kept)。
    /// 学習の点を辞書の値＋持ち上げまでに抑えてからは、学習の要素の候補が、同じ字の辞書の道の候補にわずかに負けることがある
    /// (となりとつないだ要素は左右の品詞が道と違い、つながりの値が違うため)。そのままだと字と順位は同じでも学習の印が消え、印を見る所
    /// (最後に使った日の更新・AI の確かめの優先) が効かなくなる。残すほうに学習の印が無く、もう一方にあって読みが同じなら、
    /// 中身 (語の並び) は印のあるほうにし、値は残すほうの値にする (字と順位は替わらない)
    static func mergingSameText(_ kept: Candidate, _ candidate: Candidate) -> Candidate {
        let takesNew = kept.value < candidate.value || kept.rubyCount < candidate.rubyCount
        let winner = takesNew ? candidate : kept
        guard enabled else {
            return winner
        }
        let loser = takesNew ? kept : candidate
        func hasLearned(_ c: Candidate) -> Bool {
            c.data.contains { $0.metadata.contains(.isLearned) }
        }
        guard !hasLearned(winner), hasLearned(loser), winner.data.map(\.ruby).joined() == loser.data.map(\.ruby).joined() else {
            return winner
        }
        var marked = loser
        marked.value = winner.value
        return marked
    }

    /// 入力の全体 (reading、ひらがなかカタカナ) が学習の要素の読みとちょうど同じとき、その要素の字の候補を、同じ並びの打ち直しの点で比べ直す。
    /// 1 番目の候補の値を越えるなら 1 番目に、越えなければ 2 番目に置く (その読みで選んだ語が一覧の奥に沈まないように。ほかの候補の順は変えない)。
    /// 別の文の一部として出るときは格子の点のまま
    public static func promotingExactLearned(_ candidates: [Candidate], reading: String) -> [Candidate] {
        guard enabled, candidates.count > 1, let top = candidates.first else {
            return candidates
        }
        let ruby = reading.toKatakana()
        withheldLock.lock()
        let table = withheld
        withheldLock.unlock()
        guard !table.isEmpty else {
            return candidates
        }
        let topValue = top.value + PValue(table[ruby + "\t" + top.text] ?? 0)
        var bestIndex: Int? = nil
        var bestValue: PValue = 0
        for (index, candidate) in candidates.enumerated().dropFirst() {
            guard let amount = table[ruby + "\t" + candidate.text], candidate.data.map(\.ruby).joined() == ruby else {
                continue
            }
            let value = candidate.value + PValue(amount)
            if bestIndex == nil || value > bestValue {
                bestValue = value
                bestIndex = index
            }
        }
        guard let bestIndex else {
            return candidates
        }
        let target = bestValue > topValue ? 0 : 1
        guard bestIndex > target else {
            return candidates
        }
        var result = candidates
        let moved = result.remove(at: bestIndex)
        result.insert(moved, at: target)
        return result
    }

    /// 確定の仕方 (学習の回数に足す単位)
    public enum Strength: Sendable {
        /// ライブ変換が自分で確定した頭の文節
        case weak
        /// 候補を叩いた・空白で選んで確定した
        case normal
        /// 確定したものを消して同じ読みを打ち直し、別の候補を選んだ (選び直し)
        case strong

        public var units: UInt8 {
            switch self {
            case .weak: 1
            case .normal: HaniWordLearningLift.unitsPerSelection
            case .strong: 3
            }
        }
    }

    /// ふつうの確定 1 回で回数に足す数 (回数はこの単位で持つ)
    public static let unitsPerSelection: UInt8 = 2

    /// 回数 (単位つき) からの持ち上げ
    public static func lift(units: Float) -> Float {
        let n = units / Float(unitsPerSelection)
        guard n > 0 else {
            return 0
        }
        if n < 1 {
            return firstLift * n
        }
        let t: Float = selectionsToMax <= 1 ? 1 : min(1, (n - 1) / (selectionsToMax - 1))
        return firstLift + (max(maxLift, firstLift) - firstLift) * t
    }

    /// azooKey の学習の点から回数 (単位つき) を戻す (点は −1 − 4/読みの字数 − 3(1 − 回数/255)³ に、並びの差の 0.001 ほど)
    public static func units(fromLearnedValue value: Float, rubyCount: Int) -> Float {
        guard rubyCount > 0 else {
            return 0
        }
        let x = max(0, (-1 - 4 / Float(rubyCount) - value) / 3)
        let d = min(1, Float(Foundation.pow(Double(x), 1.0 / 3.0)))
        return max(0, min(255, 255 * (1 - d)))
    }
}
