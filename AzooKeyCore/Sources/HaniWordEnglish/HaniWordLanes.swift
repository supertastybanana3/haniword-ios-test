//
//  HaniWordLanes.swift
//  HaniWord: 日本語に混ぜて打った韓国語 (2 ボル式) と中国語 (ピンイン) を、その言語の字で見せる。
//  アプリの中の「中国語・韓国語を試す」の画面でだけオンにする。見分けは HaniWordEnglish/src/lanes.rs
//

import Foundation
internal import HaniWordEnglishFFI
import KanaKanjiConverterModule

/// いまの入力の、韓国語・中国語の範囲と候補
public struct HaniWordLanes: Equatable, Sendable {
    public struct Item: Equatable, Sendable {
        public var text: String
        /// 打った列のうち使う字数
        public var used: Int
    }

    /// 入力の中に、韓国語・中国語の範囲がある
    public var hasRange: Bool
    /// 候補の一覧に入れる場所 (0 が 1 番)
    public var place: Int
    public var items: [Item]

    /// Rust が返した行から読む。"L" の行より前は、英字の打ち分けの組み立て方と同じ形。plan が nil なら、入力中の文字列はそのままで候補だけを足す
    static func decode(_ text: String) -> (plan: HaniWordAutoEnglish.Plan?, lanes: HaniWordLanes)? {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard let at = lines.firstIndex(where: { $0.hasPrefix("L") }) else {
            return nil
        }
        let plan = HaniWordAutoEnglish.decode(lines[..<at].joined(separator: "\n"))
        let head = lines[at].dropFirst().split(separator: "\t")
        guard head.count == 2, let place = Int(head[1]) else {
            return nil
        }
        let items = lines[(at + 1)...].compactMap { line -> Item? in
            let parts = line.dropFirst().split(separator: "\t", maxSplits: 1)
            guard line.hasPrefix("Z"), parts.count == 2, let used = Int(parts[0]) else {
                return nil
            }
            return Item(text: String(parts[1]), used: used)
        }
        return (plan, HaniWordLanes(hasRange: head[0] == "1", place: place, items: items))
    }

    static func plan(_ typed: String, finishing: Bool, englishActive: Bool) -> (plan: HaniWordAutoEnglish.Plan?, lanes: HaniWordLanes)? {
        guard let pointer = typed.withCString({ hw_lanes_plan($0, finishing, englishActive) }) else {
            return nil
        }
        defer { hw_english_free(pointer) }
        return Self.decode(String(cString: pointer))
    }

    /// 候補の一覧に入れる。打った列を最後まで使わない候補は、その所までの確定になる
    func insert(into candidates: inout [Candidate], typed: String, composingText: ComposingText) {
        guard !self.items.isEmpty else {
            return
        }
        let count = composingText.input.count
        // 打った列を全部使う候補の読みは、入力中の字と同じにする (ライブ変換が 1 番として選べるように)
        let reading = HaniWordCandidates.katakana(composingText.convertTarget)
        var seen: Set<String> = []
        let added = self.items.filter { seen.insert($0.text).inserted }.map { item in
            let whole = item.used >= typed.utf8.count
            return Candidate(
                text: item.text,
                value: -18,
                composingCount: .inputCount(whole ? count : min(item.used, count)),
                lastMid: MIDData.一般.mid,
                data: [DicdataElement(word: item.text, ruby: whole ? reading : String(typed.prefix(item.used)), cid: CIDData.固有名詞.cid, mid: MIDData.一般.mid, value: -18)],
                isLearningTarget: false
            )
        }
        candidates.removeAll { seen.contains($0.text) }
        candidates.insert(contentsOf: added, at: min(self.place, candidates.count))
    }
}
