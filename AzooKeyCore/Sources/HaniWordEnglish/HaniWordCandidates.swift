//
//  HaniWordCandidates.swift
//  HaniWord: 候補の並べ方。打った読みとちょうど同じ読みの候補を 1 番目に (変換器の 1 番目が、AI の誤り直しや予測で読みの違う候補のとき)。
//  純正の iPad も、打ちかけの子音が無いときの 1 番目は「打った読み全体」の変換 (probe/ipad/report_1203.md の観察)
//

import Foundation
import KanaKanjiConverterModule

public enum HaniWordCandidates {
    /// 読みの形 (ひらがなをカタカナに。候補の読み (ruby) と比べる)
    public static func katakana(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.map { scalar in
            (0x3041...0x3096).contains(scalar.value) ? Unicode.Scalar(scalar.value + 0x60) ?? scalar : scalar
        }))
    }

    /// 候補の読み (カタカナ)
    public static func reading(of candidate: Candidate) -> String {
        candidate.data.map(\.ruby).joined()
    }

    /// 新しく打ち始めた所のすぐ左の字 (確定済みの字) から決める、辞書の変換の頭をつなぐ左の品詞。
    /// 英字なら 名詞・一般 (Windows 版が英字の 1 字に当てる品詞と同じ。英字の語＋は・する・な が、文の頭でなくその右からつながる)。
    /// それ以外 (空白・改行・数字・かな・漢字・記号の後ろ、文の頭) は nil (今までどおり文の頭から)
    public static func leftContextRcid(leftText: String) -> Int? {
        guard let last = leftText.last, last.isASCII, last.isLetter else {
            return nil
        }
        return CIDData.一般名詞.cid
    }

    /// 打った読み (reading) とちょうど同じ読みの最初の候補 (顔文字を交ぜた候補は飛ばす。ライブ変換・AI の変換の 1 つ目・仮表示に出さない)
    public static func firstExactReading(_ candidates: [Candidate], reading: String) -> Candidate? {
        let target = Self.katakana(reading)
        return candidates.first { Self.reading(of: $0) == target && !HaniWordKaomoji.containsKaomoji($0) }
    }

    /// 1 番目の候補の読みが打った読みと違えば (誤り直し・予測)、読みがちょうど同じ最初の候補を 1 番目に上げる。
    /// 上げた候補の前にあったものは 1 つずつ後ろへ (誤り直しの候補も 2 番目以降に残る)
    public static func preferExactReading(_ candidates: inout [Candidate], reading: String) {
        guard let first = candidates.first else {
            return
        }
        let target = Self.katakana(reading)
        guard Self.reading(of: first) != target,
              let index = candidates.firstIndex(where: { Self.reading(of: $0) == target && !HaniWordKaomoji.containsKaomoji($0) }) else {
            return
        }
        let exact = candidates.remove(at: index)
        candidates.insert(exact, at: 0)
    }
}
