/// 英字の続き (Kindle) の途中では、学習の語を使わない。
///
/// 英字は辞書に無くても 1 字ずつの語として格子に入るので、全角の 1 字や、大文字小文字を替えた語を 1 回選ぶと、
/// その語がほかの英単語の途中にも入り込む (「ｋ」を覚えたあとの Kindle → Ｋindle)。
/// 読みが英字で終わる語と英字で始まる語は、どちらかが学習の語なら、つながない。
/// 語を引く所で外すのでなく、つなぐ所で見る。前の打鍵の格子を使い回しても、英字を消して「ｋ」だけに戻しても、そのときの隣の字で決まる。
/// 辞書の語どうしと、続きの全体に当たる学習の語 (Ｋｉｎｄｌｅ) はそのまま。
enum HaniWordLatinRun {
    /// 前後を比べる試験のための切り替え
    nonisolated(unsafe) static var isEnabled = true

    static func isLatin(_ character: Character?) -> Bool {
        guard let character, character.unicodeScalars.count == 1, let scalar = character.unicodeScalars.first else {
            return false
        }
        switch scalar.value {
        case 0x41...0x5A, 0x61...0x7A, 0xFF21...0xFF3A, 0xFF41...0xFF5A: return true
        default: return false
        }
    }

    /// 左の語の側。つなぐ相手が多いので、左の語について 1 回だけ見ておく
    struct Left {
        private let endsInLatin: Bool
        private let isLearned: Bool

        init(_ element: DicdataElement) {
            self.endsInLatin = isEnabled && isLatin(element.ruby.last)
            self.isLearned = element.metadata.contains(.isLearned)
        }

        /// 英字の続きの途中を、学習の語で切るつながりか
        func isCut(before right: DicdataElement) -> Bool {
            self.endsInLatin && (self.isLearned || right.metadata.contains(.isLearned)) && isLatin(right.ruby.first)
        }

        /// すぐ後ろの字が英字のとき、この語だけの候補 (先頭の 1 語だけを確定する候補) を出さないか
        func isCut(before next: Character?) -> Bool {
            self.endsInLatin && self.isLearned && isLatin(next)
        }
    }
}
