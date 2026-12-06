import KanaKanjiConverterModule

/// 設定の名前 → 学習の点の決め方。
///   old: azooKey の学習の点そのまま / lift4: hw/learnlift の初期値 (辞書の値＋4、つないだ要素は固定の点のまま)
///   ctx_<L1>_<Lmax>_<N>: 文脈なしの持ち上げは 1 回目 L1・N 回で Lmax、同じ並びの打ち直しは 4、つないだ要素も切り分けた道の値から (例 ctx_1_4_4。5 つ目に同じ並びの打ち直しの上限、無ければ上限なし)
///   ctxu_…: 同じ持ち上げで、つないだ要素は固定の点のまま (比べ用)
enum HaniWordLearnProbeConfig {
    nonisolated(unsafe) static var promoteExact = false
    static func apply(_ name: String) {
        HaniWordLearningLift.clearWithheld()
        HaniWordLearningLift.exactLift = .infinity
        HaniWordLearningLift.selectionsToMax = 4
        promoteExact = false
        let parts = name.split(separator: "_").map(String.init)
        HaniWordLoneWord.enabled = false
        HaniWordShortInput.headRelax = false
        HaniWordShortInput.okuriRule = false
        HaniWordShortInput.stemTail = false
        HaniWordShortInput.singleKatakana = false
        HaniWordShortInput.headFloor = -3.5
        HaniWordShortInput.okuriVerbGap = 4.5
        switch parts[0] {
        case "old":
            HaniWordLearningLift.enabled = false
        case "t7":
            // 型 7 の試し (学習の点は old のまま)。2 つ目は入れるつまみの字の並び: h = 文頭の下限・o = 送り仮名の決まり・s = 語幹の文末・k = 1 字のカタカナ。
            // 3 つ目は文頭の下限 (例 t7_hk_3.5 は −3.5)、4 つ目は動詞の組の差 (okuriVerbGap)
            HaniWordLearningLift.enabled = false
            let flags = parts.count > 1 ? parts[1] : ""
            HaniWordShortInput.headRelax = flags.contains("h")
            // o = 送り仮名の決まりの全部。a・b・c = その 1・2・3 の場合だけ
            HaniWordShortInput.okuriRule = flags.contains("o") || flags.contains("a") || flags.contains("b") || flags.contains("c")
            HaniWordShortInput.okuriCases = flags.contains("o") ? [1, 2, 3] : Set([flags.contains("a") ? 1 : 0, flags.contains("b") ? 2 : 0, flags.contains("c") ? 3 : 0])
            HaniWordShortInput.stemTail = flags.contains("s")
            HaniWordShortInput.singleKatakana = flags.contains("k")
            if parts.count > 2, let floor = Float(parts[2]) {
                HaniWordShortInput.headFloor = PValue(-abs(floor))
            }
            if parts.count > 3, let gap = Float(parts[3]) {
                HaniWordShortInput.okuriVerbGap = PValue(gap)
            }
        case "lone":
            // 型 7 の試し: 学習の点は old のまま、1 語だけの入力の候補を文頭のつながりの値を引いて比べ直す
            HaniWordLearningLift.enabled = false
            HaniWordLoneWord.enabled = true
            HaniWordLoneWord.margin = parts.count > 1 ? PValue(Float(parts[1]) ?? 0.5) : 0.5
        case "lift4":
            HaniWordLearningLift.enabled = true
            HaniWordLearningLift.firstLift = 4
            HaniWordLearningLift.maxLift = 4
            HaniWordLearningLift.capsComposedElements = false
        case "ctx", "ctxu":
            HaniWordLearningLift.enabled = true
            HaniWordLearningLift.firstLift = Float(parts[1]) ?? 1
            HaniWordLearningLift.maxLift = Float(parts[2]) ?? 4
            HaniWordLearningLift.selectionsToMax = Float(parts[3]) ?? 4
            HaniWordLearningLift.capsComposedElements = parts[0] == "ctx"
            if parts.count > 4, let exact = Float(parts[4]) {
                HaniWordLearningLift.exactLift = exact
            }
            promoteExact = true
        default:
            fatalError("unknown config \(name)")
        }
    }
}
