#if HANIWORD_DRAW_COUNT
/// HaniWord: 画面の部品の body が呼ばれた回数 (試験の組み立てだけ。組み立ての条件 HANIWORD_DRAW_COUNT を付けたときだけ入る)
@MainActor
enum HaniWordDrawCount {
    static var keys = 0
    static var candidates = 0

    static func reset() {
        keys = 0
        candidates = 0
    }
}
#endif
