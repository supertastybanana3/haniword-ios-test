import Foundation
import KanaKanjiConverterModule

// HaniWord の Windows 版の変換サーバー (server-swift/Sources/azookey-server) から、学習の守りが使う関数だけを手を加えずに写したもの。
// isLiteralSymbol: literal_symbols.swift の 3〜15 行、isSymbolOnlyWord・isSymbolOnlyElement: azookey_server.swift の 774〜788 行、
// hiraganaToKatakana: azookey_server.swift の 672〜676 行。
// 出どころの commit と blob は ../UPSTREAM.txt

func isLiteralSymbol(_ character: Character) -> Bool {
    // Inspect the base scalar, retaining variation selectors and emoji sequences
    // as one Character. Kana iteration/prolongation marks are letters, not symbols.
    guard let scalar = character.unicodeScalars.first else { return false }
    switch scalar.properties.generalCategory {
    case .mathSymbol, .currencySymbol, .modifierSymbol, .otherSymbol,
         .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation,
         .initialPunctuation, .finalPunctuation, .otherPunctuation:
        return true
    default:
        return false
    }
}

/// 2026-10-20: 記号だけの語 (カッコ→()・ハテナ→(?)・カケル→×・ヤジルシ→→)。かな・漢字・英字・数字が無く、記号を含む語。
/// 前は矢印・図形など (U+2190〜2BFF) と × ÷ ※ 〒 だけを見ていて、かっこ が () になっていた。
/// 〇 だけの語 (レイ→〇・マルマル→〇〇) は漢数字の字だが、○ と同じ形なので記号に数える。絵文字 (U+1F000 以降) は含めない
func isSymbolOnlyWord(_ word: String) -> Bool {
    let scalars = word.unicodeScalars
    if scalars.contains(where: { (0x1F000...0x1FAFF).contains($0.value) }) { return false }
    if !word.isEmpty && word.allSatisfy({ $0 == "〇" }) { return true }
    let hasText = scalars.contains { (0x3041...0x30FA).contains($0.value) || (0x4E00...0x9FFF).contains($0.value) || ($0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains(Character($0)))) }
    return !hasText && word.contains(where: isLiteralSymbol)
}

/// かなの読みに対する、辞書の記号だけの語 (読みが記号そのものの語は除く)
func isSymbolOnlyElement(_ e: DicdataElement) -> Bool {
    e.word != e.ruby && isSymbolOnlyWord(e.word) && e.ruby.unicodeScalars.contains { (0x30A1...0x30FA).contains($0.value) }
}

func hiraganaToKatakana(_ text: String) -> String {
    String(String.UnicodeScalarView(text.unicodeScalars.map { scalar in
        (0x3041...0x3096).contains(scalar.value) ? Unicode.Scalar(scalar.value + 0x60)! : scalar
    }))
}
