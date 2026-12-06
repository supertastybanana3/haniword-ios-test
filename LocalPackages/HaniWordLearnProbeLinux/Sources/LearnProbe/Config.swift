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
        switch parts[0] {
        case "old":
            HaniWordLearningLift.enabled = false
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
