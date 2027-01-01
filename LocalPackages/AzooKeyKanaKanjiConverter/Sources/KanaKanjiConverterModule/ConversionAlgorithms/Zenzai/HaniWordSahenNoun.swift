//
//  HaniWordSahenNoun.swift
//  HaniWord: AI (zenz) が「する」の前の語を、「する」の付かない同音の名詞に選び替えた所を、辞書だけの変換の語に戻す。
//
//  zenz は前後の字の続きやすさで同音の語を選ぶので、辞書の 1 番が サ変接続の名詞＋する (凌駕している) でも、する の付かない名詞 (量が＋している) や
//  固有名詞に替えることがある。1 字ごとの選びの結果なので、区切りを比べ直す HaniWordZenzFusion では戻らない (同じ区切りの語は AI の字を残す)。
//
//  戻すのは次の全部に当てはまる所だけ。語ごとの例外は持たない:
//  - 辞書だけの変換の 1 番が、その読みを サ変接続の漢字の名詞＋する (活用した形も) と読んでいる
//  - AI の答えも、同じ読みの所で語が切れていて、すぐ後ろの字が辞書と同じ する の形 (AI の字で引き直した道では、後ろが すると・したら のような別の語のことがある)
//  - AI の語が 2 字以上の、漢字だけかカタカナだけの名詞 (数・副詞になる名詞・接尾は除く) で、同じ読み・同じ字の サ変接続の登録が辞書に無い
//  - AI の語が、利用者の覚えた語・単語登録の語ではない
//  - AI の語が、「する」がふつうに付く語 (退所・再戦 など、辞書に サ変接続 の登録が無いだけの語。HaniWordSuruNouns) ではない
//

import Foundation

enum HaniWordSahenNoun {
    /// 戻すか。切るときは false (AI の答えのまま、前の動き)
    nonisolated(unsafe) static var isEnabled = azkDevEnvironment["AZK_SAHEN_NOUN"] != "0"

    /// 名詞,サ変接続
    static let sahenCID = 1283
    /// 動詞,自立,サ変・スル (仮定形〜連用形)
    static let suruCIDs = 597...610
    /// する の付かない名詞として戻す対象: 一般・引用文字列・形容動詞語幹・固有名詞 (サ変接続 1283 と 数 1295 は入らない)
    static let nounCIDs = 1285...1294

    /// best (AI の答え) の中の、する の付かない同音の名詞を dictionary (辞書だけの変換の 1 番) の語に戻した並び。戻す所が無ければ nil
    /// - hasSahenEntry: 同じ読み・同じ字の サ変接続の登録が辞書にあるか
    static func restoring<T>(
        from dictionary: [T],
        in best: [T],
        element: (T) -> DicdataElement,
        hasSahenEntry: (DicdataElement) -> Bool
    ) -> [T]? {
        // 読みの中での始まりの位置 → サ変接続＋する と読んでいる語と、その する の字
        var nouns: [Int: (noun: T, suru: String)] = [:]
        var position = 0
        for (i, item) in dictionary.enumerated() {
            let data = element(item)
            if i + 1 < dictionary.count, data.lcid == sahenCID, data.rcid == sahenCID, Self.isKanji(data.word), suruCIDs.contains(element(dictionary[i + 1]).lcid) {
                nouns[position] = (item, element(dictionary[i + 1]).word)
            }
            position += data.ruby.count
        }
        guard !nouns.isEmpty else {
            return nil
        }
        var result = best
        var changed = false
        position = 0
        for (i, item) in best.enumerated() {
            let data = element(item)
            if let (noun, suru) = nouns[position], best[(i + 1)...].map({ element($0).word }).joined().hasPrefix(suru),
               element(noun).ruby == data.ruby, element(noun).word != data.word,
               nounCIDs.contains(data.lcid), nounCIDs.contains(data.rcid),
               data.word.count >= 2, Self.isKanji(data.word) || Self.isKatakana(data.word),
               data.metadata.isDisjoint(with: [.isLearned, .isFromUserDictionary, .isUserRegistered]),
               !HaniWordSuruNouns.words.contains(data.word), !hasSahenEntry(data) {
                result[i] = noun
                changed = true
            }
            position += data.ruby.count
        }
        return changed ? result : nil
    }

    /// する の活用した形の始まりの字か (戻す所があるかを、辞書だけの変換をする前に見るため)
    static func mayBeSuru(_ word: String) -> Bool {
        word.first.map("すしさせ".contains) ?? false
    }

    private static func isKanji(_ word: String) -> Bool {
        !word.isEmpty && word.unicodeScalars.allSatisfy { (0x4E00...0x9FFF).contains($0.value) || (0x3400...0x4DBF).contains($0.value) || $0.value == 0x3005 }
    }

    private static func isKatakana(_ word: String) -> Bool {
        !word.isEmpty && word.unicodeScalars.allSatisfy { (0x30A1...0x30FC).contains($0.value) && $0.value != 0x30FB }
    }
}
