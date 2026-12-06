//
//  HaniWordLeftPos.swift
//  HaniWord: 辞書だけの変換で、新しく打ち始めた かな を、文頭からでなく左の語の品詞からつなぐ (Windows 版の変換サーバーの left_pos.swift と同じ決まり)。
//  左の文脈が文の区切り (。！？・半角の !?・改行) で終わっていなければ (空でもなく)、次の順で左の語の右の品詞 (rcid) を決める:
//    (A) キーボードが自分で確定した最後の候補の最後の語 (左の文脈がその表記で終わっているときだけ。学習がオンのときだけ覚え・使う。メモリに 1 つ)
//    (B) 左がひらがなで終わる: 左の終わりのひらがなの並び (6 字まで) を辞書だけで引いた、かなのままの候補の最後の語。、，で終わる: その記号の語
//    それ以外 (漢字・カタカナ・英字・数字など): 名詞・一般 (1285。Windows 版で英字とかなを 1 つの読みで変換するとき英字 1 字ずつに当てる品詞と同じ)
//  見分け (gate、Windows 版の leftWordGate): 左からつないだ結果の最初の語が、文の頭に来ない分け (助詞・助動詞・接尾・非自立) なら左からの結果、
//  文頭からのつながりの点が -6 より良い語 (名詞など、文の頭に来やすい語) なら文頭から変換し直した結果、それ以外は文頭からの最初の語と読み・大きな品詞が
//  同じなら語そのものの点の良いほう
//

import KanaKanjiConverterModule

public enum HaniWordLeftPos {
    /// 文頭からのつながりの点がこれより良い語は、文の頭に来やすい語として文頭から変換し直す
    public static let starterConnection: PValue = -6
    /// 左のひらがなの並びを見る長さ
    public static let tailLength = 6

    /// 左の文脈が文の区切りで終わる (空・。！？・半角の !?・改行) なら真 (文頭から)
    public static func endsSentence(_ leftText: String) -> Bool {
        guard let last = leftText.last else {
            return true
        }
        return "。！？!?\n\r".contains(last)
    }

    /// (B) の鍵: 左の終わりが 、， ならその記号、ひらがな (長音を含む) なら終わりのひらがなの並び (6 字まで)。それ以外は nil
    public static func tailKey(_ leftText: String) -> String? {
        guard let last = leftText.last else {
            return nil
        }
        if "、，,".contains(last) {
            return String(last)
        }
        let isHiragana: (Character) -> Bool = { c in c.unicodeScalars.allSatisfy { (0x3041 ... 0x3096).contains($0.value) || $0.value == 0x30FC } }
        guard isHiragana(last) else {
            return nil
        }
        return String(leftText.reversed().prefix(while: isHiragana).prefix(Self.tailLength).reversed())
    }

    /// 左の文脈から決める、辞書だけの変換の頭をつなぐ左の品詞。nil なら文頭から。
    /// committed は (A) の覚え、tailRcid は (B) の鍵を辞書だけで引く口 (引けなければ nil で、そのときは文頭から)
    public static func startRcid(leftText: String, committed: (text: String, rcid: Int)?, tailRcid: (String) -> Int?) -> Int? {
        guard !Self.endsSentence(leftText) else {
            return nil
        }
        if let committed, !committed.text.isEmpty, leftText.hasSuffix(committed.text) {
            return committed.rcid
        }
        if let key = Self.tailKey(leftText) {
            return tailRcid(key)
        }
        return CIDData.一般名詞.cid
    }

    /// 文の頭に来ない語の品詞の番号 (IPADIC の left-id.def の並び。Windows 版の isNonStarterCID と同じ):
    /// 形容詞の接尾・非自立 53〜146、助詞 147〜368、助動詞 369〜554、動詞の接尾・非自立 868〜1280、名詞の接尾 1297〜1305、名詞の特殊・非自立 1309〜1313
    public static func isNonStarter(_ cid: Int) -> Bool {
        (53 ... 554).contains(cid) || (868 ... 1280).contains(cid) || (1297 ... 1305).contains(cid) || (1309 ... 1313).contains(cid)
    }

    /// 文頭 (左の文脈が文や句の始まりで終わる) で、1 番の候補の最初の語が文の頭に来ない分け (isNonStarter) なら、読みが打った読みとちょうど同じで
    /// 最初の語が文の頭に来る分けの最初の候補を 1 番目に上げる。無ければそのまま (辞書だけの変換の並べ直し)
    public static func keepingNonStarterOutOfFirst(_ candidates: [Candidate], reading: String) -> [Candidate] {
        guard let first = candidates.first?.data.first, Self.isNonStarter(first.lcid) else {
            return candidates
        }
        let target = HaniWordCandidates.katakana(reading)
        guard let index = candidates.firstIndex(where: { candidate in
            guard let head = candidate.data.first else {
                return false
            }
            return !Self.isNonStarter(head.lcid) && HaniWordCandidates.reading(of: candidate) == target
        }) else {
            return candidates
        }
        var result = candidates
        let moved = result.remove(at: index)
        result.insert(moved, at: 0)
        return result
    }

    /// 品詞の大きな分け (Windows 版の majorPOS と同じ)
    public static func majorPOS(_ cid: Int) -> Int {
        for (k, r) in [4 ... 10, 11 ... 146, 147 ... 368, 369 ... 554, 555 ... 556, 557 ... 560, 561 ... 1280, 1281 ... 1282, 1283 ... 1314].enumerated() where r.contains(cid) {
            return -1 - k
        }
        return cid
    }

    /// 見分け: 左からつないだ結果を使うなら真 (Windows 版の leftWordGate と同じ)。leftFirst は左からつないだ結果の最初の語、
    /// starterConnection はその語の文頭からのつながりの点、bosFirst は文頭から変換した結果の最初の語
    public static func gate(leftFirst: (lcid: Int, ruby: String, value: PValue), starterConnection: PValue,
                            bosFirst: () -> (lcid: Int, ruby: String, value: PValue)?) -> Bool {
        if Self.isNonStarter(leftFirst.lcid) {
            return true
        }
        if starterConnection > Self.starterConnection {
            return false
        }
        guard let b = bosFirst() else {
            return true
        }
        if b.ruby == leftFirst.ruby && Self.majorPOS(b.lcid) == Self.majorPOS(leftFirst.lcid) {
            return leftFirst.value >= b.value
        }
        return true
    }
}
