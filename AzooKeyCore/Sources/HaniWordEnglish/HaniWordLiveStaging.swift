//
//  HaniWordLiveStaging.swift
//  HaniWord: ライブ変換の段取り (Windows 版の composition.rs と同じ考え方)。
//  - 打っているあいだは辞書だけで変換した仮表示 (速い。AI の誤り直しで読みの違う候補が出ない)
//  - 手が止まって 200ms たったら、AI (Zenzai) で清書する。読みが 6 字までの短い入力は清書しない (次候補で辞書を 1 番目・AI を 2 番目に)
//  - 清書した前のほう (最後の文節を除く) は、そのあと打っても辞書の結果に戻さない。後ろは、前のほうの最後の文節をつなぎにして辞書で変換し、
//    つなぎの読みの長さで切れていれば、その後ろだけを使う (live_keep_refined・convert_rest_after)
//

import Foundation
import KanaKanjiConverterModule

public enum HaniWordLiveStaging {
    /// 手が止まってから清書するまで (Windows 版の LIVE_REFINE_DELAY_MS)
    public static let refineDelayNanoseconds: UInt64 = 200_000_000
    /// これ以下の字数の読みは「短い入力」(清書しない。Windows 版の SHORT_LIVE_CHARS)
    public static let shortLiveChars = 6

    /// 清書した前のほう
    public struct RefinedFront {
        /// 前のほうの要素 (最後の文節を除く)
        public var data: [DicdataElement]
        /// 前のほうの字
        public var text: String
        /// 前のほうの読み (カタカナ)
        public var reading: String
        /// 前のほうの最後の文節の読みの字数 (後ろを辞書で変換するときのつなぎ)
        public var anchorReadingCount: Int
    }

    /// 短い入力か
    public static func isShort(_ reading: String) -> Bool {
        reading.count <= Self.shortLiveChars
    }

    /// 清書した候補から、最後の文節を除いた前のほう。文節が 1 つなら nil
    public static func front(of candidate: Candidate) -> RefinedFront? {
        var clauses: [Candidate] = []
        var data = candidate.data[...]
        while !data.isEmpty {
            let clause = Candidate.makePrefixClauseCandidate(data: data)
            guard !clause.data.isEmpty else {
                break
            }
            clauses.append(clause)
            data = data.dropFirst(clause.data.count)
        }
        guard clauses.count >= 2 else {
            return nil
        }
        let front = clauses.dropLast()
        let frontData = front.flatMap(\.data)
        return RefinedFront(
            data: frontData,
            text: front.map(\.text).joined(),
            reading: frontData.map(\.ruby).joined(),
            anchorReadingCount: front.last.map { $0.data.map(\.ruby).joined().count } ?? 0
        )
    }

    /// 前のほう (清書のまま) に、つなぎ (前のほうの最後の文節) ＋後ろ を辞書で変換した候補 joined の後ろを続けた候補。後ろがなければ nil。
    ///
    /// 語の途中で手が止まると、つなぎは続きの語の切れ端になり (びたみ|ん の ビタ)、joined ではつなぎの終わりを語がまたぐ (ビタミン)。
    /// 前は、またぐときに後ろだけを変換していたので、切れ端が残って続きの字も崩れた (ビタ民)。今は、つなぎと joined の両方で語が切れる
    /// いちばん後ろの所まで清書を残し、その後ろは joined に替える。つなぎの終わりで切れるときは、前と同じく前のほうを全部残す
    public static func composite(front: RefinedFront, joined: Candidate, inputCount: Int) -> Candidate? {
        guard joined.data.reduce(0, { $0 + $1.ruby.count }) > front.anchorReadingCount else {
            return nil
        }
        // つなぎの中の、語の切れ目 (前のほうの終わりから数えた読みの長さ → 残す要素の数)
        var kept = [0: front.data.count]
        var fromEnd = 0
        for index in front.data.indices.reversed() where fromEnd < front.anchorReadingCount {
            fromEnd += front.data[index].ruby.count
            kept[fromEnd] = kept[fromEnd] ?? index
        }
        var cut = (element: 0, kept: kept[front.anchorReadingCount] ?? front.data.count)
        var covered = 0
        for (index, element) in joined.data.enumerated() where covered <= front.anchorReadingCount {
            if let count = kept[front.anchorReadingCount - covered] {
                cut = (index, count)
            }
            covered += element.ruby.count
        }
        let rest = Array(joined.data[cut.element...])
        guard cut.kept < front.data.count else {
            return self.composite(front: front, rest: rest, inputCount: inputCount)
        }
        var shortened = front
        shortened.data = Array(front.data[..<cut.kept])
        shortened.text = shortened.data.map(\.word).joined()
        shortened.reading = shortened.data.map(\.ruby).joined()
        return self.composite(front: shortened, rest: rest, inputCount: inputCount)
    }

    /// 前のほう (清書のまま) と後ろ (辞書) を合わせた候補
    public static func composite(front: RefinedFront, rest: [DicdataElement], inputCount: Int) -> Candidate {
        let all = front.data + rest
        return Candidate(
            text: front.text + rest.map(\.word).joined(),
            value: 0,
            composingCount: .inputCount(inputCount),
            lastMid: rest.last?.mid ?? MIDData.一般.mid,
            data: all
        )
    }

    /// 候補の一覧の 1 番目を、入力欄に見せているライブ変換 live と同じ字にする。
    /// 清書した前のほうを残した仮表示は「清書の前のほう＋辞書の後ろ」で、全体を辞書で変換した一覧の 1 番目とは違うことがある。
    /// Enter で入るのは入力欄の字なので、一覧の 1 番目も同じにする (元の 1 番目は 2 番目に残る)
    public static func placingLiveFirst(_ results: [Candidate], live: Candidate) -> [Candidate] {
        guard !live.text.isEmpty, results.first?.text != live.text else {
            return results
        }
        var placed = results.filter { $0.text != live.text }
        placed.insert(live, at: 0)
        return placed
    }

    /// 入力欄に見せるとき、最後の 1 字の語 (カタカナ) をひらがなに直さず、そのまま残すか。
    /// 1 字ずつのカタカナの語がつながった並び (エ + モ) の最後だけを直すと、候補の一覧のどこにも無い字 (エも) が入力欄に出て、
    /// 一覧の 1 番目 (エモ) とも食い違う。すぐ前もカタカナなら、直した形で終わる候補 (ケーキ + ト に対する ケーキと) が
    /// 一覧にあるときだけ直す
    public static func keepsLastKatakana(_ data: [DicdataElement], candidates: [Candidate]) -> Bool {
        guard let last = data.last, HaniWordKatakanaNoun.isKatakana(last.word) else {
            return false
        }
        let front = data.dropLast().map(\.word).joined()
        let run = String(front.reversed().prefix { HaniWordKatakanaNoun.isKatakana(String($0)) }.reversed())
        guard !run.isEmpty else {
            return false
        }
        let softened = run + String(String.UnicodeScalarView(last.word.unicodeScalars.map { scalar in
            (0x30A1...0x30F6).contains(scalar.value) ? Unicode.Scalar(scalar.value - 0x60) ?? scalar : scalar
        }))
        return !candidates.contains { $0.text.hasSuffix(softened) }
    }

    /// 短い入力の次候補: 見えている辞書の変換を 1 番目に残し、AI の変換の 1 番目を 2 番目に混ぜる (違うときだけ。Windows 版の offer_ai_beside_dictionary)
    public static func mixAIBesideDictionary(_ dictionary: [Candidate], ai: Candidate?) -> [Candidate] {
        guard let ai, let first = dictionary.first, first.text != ai.text else {
            return dictionary
        }
        var mixed = dictionary.filter { $0.text != ai.text }
        mixed.insert(ai, at: min(1, mixed.count))
        return mixed
    }
}
