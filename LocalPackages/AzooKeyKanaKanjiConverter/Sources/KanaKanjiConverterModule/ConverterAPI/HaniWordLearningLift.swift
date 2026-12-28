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

    /// それだけで選んで覚えた (後ろの語が要る形でない) 学習の要素の (読み<TAB>表記)
    nonisolated(unsafe) private static var selectedAlone: Set<String> = []

    /// isDangling: 後ろの語が要る形で覚えた要素か。同じ字をそれだけで選んでもいれば (learnedAsSelected)、そちらの差を使う
    static func noteWithheld(key: String, amount: Float, isDangling: Bool = false) {
        withheldLock.lock(); defer { withheldLock.unlock() }
        if !isDangling {
            if selectedAlone.count >= 4096 {
                selectedAlone.removeAll()
            }
            selectedAlone.insert(key)
        } else if selectedAlone.contains(key) {
            return
        }
        if amount > 0 {
            if withheld.count >= 4096 && withheld[key] == nil {
                withheld.removeAll()
            }
            withheld[key] = amount
        } else if withheld[key] != nil {
            withheld[key] = nil
        }
    }

    /// 後ろに た・ない・ば・う などが要る形 (動詞・形容詞の 連用タ接続・未然形・仮定形 など) で終わる語か。
    /// 「書いた」を確定すると「書い」＋「た」として覚えるが、利用者が選んだのは「書いた」で、「書い」だけで終わる語ではない。
    /// この形の学習の語は、入力の終わりに来たときは持ち上げず (danglingLift)、同じ読みの打ち直しでも 1 番目には置かず (promotingExactLearned)、
    /// 予測にも出さない。後ろに た などが続くときの持ち上げは今までどおり。
    /// 予測の終わりに置けない品詞の表 (DicdataStore.predictionUsable) を使うが、それだけで文が終わる形は入れない:
    /// 助動詞 (「行ったら」の たら・なら・だろ・でしょ は 仮定形・未然形)、動詞・形容詞の 仮定縮約 (「書きゃ」「早けりゃ」) と 命令ｙｏ (「見よ」)
    static func needsFollowingWord(_ element: DicdataElement) -> Bool {
        followingWordNeeded.indices.contains(element.rcid) && followingWordNeeded[element.rcid]
    }

    private static let followingWordNeeded: [Bool] = DicdataStore.predictionUsable.enumerated().map { cid, usable in
        !usable && !(147 ... 554).contains(cid) && !sentenceFinalForms.contains(cid)
    }

    /// 動詞・形容詞の 仮定縮約 と 命令ｙｏ の品詞の番号 (left-id.def から機械的に取った)
    private static let sentenceFinalForms: Set<Int> = [
        // 仮定縮約
        15, 16, 17, 18, 41, 42, 59, 60, 61, 62, 63, 64, 94, 95, 109, 110, 111, 112, 135, 136, 562, 572, 582, 591, 598, 618, 627, 677, 678, 693, 694, 709, 710, 722, 730, 737, 745, 753, 761, 770, 771, 791, 869, 878, 885, 896, 906, 917, 918, 932, 948, 949, 950, 951, 952, 987, 988, 989, 990, 1017, 1018, 1033, 1034, 1035, 1036, 1058, 1078, 1079, 1080, 1081, 1082, 1083, 1084, 1085, 1086, 1087, 1088, 1089, 1090, 1212, 1213, 1214, 1215,
        // 命令ｙｏ
        569, 579, 589, 596, 609, 624, 634, 642, 648, 654, 660, 666, 673, 860, 866, 875, 903, 913, 928, 929, 939
    ]

    /// 覚える前に、選んだ形に合わせて終わりの語の品詞を直す: 動詞には、後ろの語が要る形と、それだけで終わる形の、字も読みも同じ物がある
    /// (五段の「残せ」は 仮定形 と 命令形、一段の「替え」は 未然形 と 連用形)。候補には辞書の値の高い方の品詞が付くが、
    /// その字で終わる候補を選んだなら、選んだのはそれだけで終わる形なので、そちらの品詞で覚える
    /// (前のままだと、後ろの語が要る形とみなして、打ち直しても 1 番目に来ない)。
    /// 替えるのは右 (後ろとのつながり) の品詞だけ。左も替えると、文の頭からのつながりの値が変わり、選んだ字がほかの字に負けることがある
    static func learnedAsSelected(_ data: [DicdataElement]) -> [DicdataElement] {
        guard var last = data.last, let form = selectedForms[last.rcid] else {
            return data
        }
        last.rcid = form
        return data.dropLast() + [last]
    }

    /// 後ろの語が要る形 → 字も読みも同じ、それだけで終わる形の品詞の番号 (left-id.def から機械的に取った)
    private static let selectedForms: [Int: Int] = [
        // 五段など: 仮定形 → 命令ｅ
        611: 615, 675: 685, 676: 686, 691: 701, 692: 702, 707: 717, 708: 718, 721: 726, 729: 734, 736: 741, 744: 749, 752: 757, 760: 765, 768: 784, 769: 785, 790: 796, 800: 808, 801: 809, 814: 826, 815: 827, 816: 828, 835: 838, 840: 843, 845: 848, 850: 853, 877: 882, 884: 892, 943: 968, 944: 969, 945: 970, 946: 971, 947: 972, 983: 1003, 984: 1004, 985: 1005, 986: 1006, 1015: 1025, 1016: 1026, 1029: 1049, 1030: 1050, 1031: 1051, 1032: 1052, 1057: 1062, 1065: 1169, 1066: 1170, 1067: 1171, 1068: 1172, 1069: 1173, 1070: 1174, 1071: 1175, 1072: 1176, 1073: 1177, 1074: 1178, 1075: 1179, 1076: 1180, 1077: 1181, 1208: 1232, 1209: 1233, 1210: 1234, 1211: 1235, 1248: 1264, 1249: 1265, 1250: 1266, 1251: 1267, 1276: 1279,
        // 一段など: 未然形 → 連用形
        606: 610, 622: 625, 630: 635, 641: 643, 647: 649, 653: 655, 659: 661, 665: 667, 672: 674, 859: 861, 865: 867, 873: 876, 925: 930, 935: 940,
        // 一段など: 未然ウ接続 → 命令ｙｏ
        566: 569, 576: 579, 594: 596, 621: 624, 629: 634, 671: 673, 872: 875, 900: 903, 910: 913, 923: 928, 924: 929, 934: 939
    ]

    /// 入力の終わりに来た学習の語の扱いを切るとき (前後を比べる試験用) は false
    nonisolated(unsafe) public static var holdsBackDanglingForms = true

    /// 予測に出さない学習の語か (後ろの語が要る形)
    static func isDanglingForm(_ element: DicdataElement) -> Bool {
        enabled && holdsBackDanglingForms && needsFollowingWord(element)
    }

    /// 後ろの語が要る形の学習の語に、格子で足した持ち上げ ((読み<TAB>表記<TAB>品詞) → 辞書の値との差)
    nonisolated(unsafe) private static var danglingLifts: [String: Float] = [:]

    private static func danglingKey(_ element: DicdataElement) -> String {
        element.ruby + "\t" + element.word + "\t" + String(element.rcid)
    }

    static func noteDanglingLift(_ element: DicdataElement, amount: Float) {
        guard needsFollowingWord(element) else {
            return
        }
        withheldLock.lock(); defer { withheldLock.unlock() }
        if danglingLifts.count >= 4096 {
            danglingLifts.removeAll()
        }
        danglingLifts[danglingKey(element)] = max(0, amount)
    }

    /// 入力の終わりに来た語の点から引く持ち上げ (学習の語でない・後ろの語が要らない形なら 0)
    static func danglingLift(of element: DicdataElement) -> PValue {
        guard enabled, holdsBackDanglingForms, element.metadata.contains(.isLearned), needsFollowingWord(element) else {
            return 0
        }
        withheldLock.lock(); defer { withheldLock.unlock() }
        return PValue(danglingLifts[danglingKey(element)] ?? 0)
    }

    /// 学習を忘れた・空にしたときに呼ぶ
    public static func clearWithheld() {
        withheldLock.lock(); defer { withheldLock.unlock() }
        withheld.removeAll()
        selectedAlone.removeAll()
        danglingLifts.removeAll()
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
    /// 別の文の一部として出るときは格子の点のまま。
    /// 後ろの語が要る形 (needsFollowingWord) で終わる候補は、1 番目には置かない (2 番目まで。それだけで選んで覚えた字は別)
    public static func promotingExactLearned(_ candidates: [Candidate], reading: String) -> [Candidate] {
        guard enabled, candidates.count > 1, let top = candidates.first else {
            return candidates
        }
        let ruby = reading.toKatakana()
        withheldLock.lock()
        let table = withheld
        let alone = selectedAlone
        withheldLock.unlock()
        guard !table.isEmpty else {
            return candidates
        }
        func isDangling(_ candidate: Candidate) -> Bool {
            holdsBackDanglingForms && !alone.contains(ruby + "\t" + candidate.text) && candidate.data.last.map(needsFollowingWord) ?? false
        }
        let topValue = top.value + PValue(isDangling(top) ? 0 : table[ruby + "\t" + top.text] ?? 0)
        var bestIndex: Int? = nil
        var bestValue: PValue = 0
        var danglingIndex: Int? = nil
        for (index, candidate) in candidates.enumerated().dropFirst() {
            guard let amount = table[ruby + "\t" + candidate.text], candidate.data.map(\.ruby).joined() == ruby else {
                continue
            }
            if isDangling(candidate) {
                danglingIndex = danglingIndex ?? index
                continue
            }
            let value = candidate.value + PValue(amount)
            if bestIndex == nil || value > bestValue {
                bestValue = value
                bestIndex = index
            }
        }
        let target = bestIndex != nil && bestValue > topValue ? 0 : 1
        guard let bestIndex = bestIndex ?? danglingIndex else {
            return candidates
        }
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
