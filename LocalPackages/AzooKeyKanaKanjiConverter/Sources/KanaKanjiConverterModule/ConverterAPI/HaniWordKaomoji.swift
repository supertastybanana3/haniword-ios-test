//
//  HaniWordKaomoji.swift
//  HaniWord (iPad 版だけの足し): 顔文字 (記号でできた顔の表記と、顔文字の追加辞書の行) を 1 番目に出さない。
//  - 格子に入れるときに値を大きく下げ (DicdataStore.lookupDicdata)、文の候補・ライブ変換の道に交ぜない (格子には残すので、一覧には出る)
//  - 候補の一覧では一番下に置く (movingToEnd。キーボードの並べ直しの最後)。読みがちょうど同じ最初の候補を選ぶ所でも飛ばす
//  絵文字 (一覧の 3 番目に上げる決まり。HaniWordEmojiCandidates) とは別。本体の辞書の顔文字は かおもじ・えがお・あせ などの読みにある
//

/// 調べだけ (作業の枝): 英字の 1 字の要素を 名詞・一般 (1285)・値 -10 にする (Windows 版と同じ形)。既定は今までどおり (固有名詞・-14)
public enum HaniWordProbeFlags {
    nonisolated(unsafe) public static var latinCharAsNoun = false
}

public enum HaniWordKaomoji {
    /// 顔文字の決まりを使うか (試験で前の形と比べるときに切る)
    nonisolated(unsafe) public static var isEnabled = true

    /// 格子に入れるときに値に足す数 (変換に出さない語と読みの組と同じ大きさ)
    public static let latticeAdjust: PValue = -20

    /// 顔の部品によく使う字 (目・口・頬・汗・手)。○ ● ◎ は伏せ字 (○○) にも使うので入れない
    static let faceParts: Set<Unicode.Scalar> = Set("^＾´`｀・･∀ДдωεЗ∇▽△◇°゜ﾟ｡;；_＿≧≦∩⊂⊃ヽヾﾉσ◕‿ಠ╹◡˘ᴗ⌒∵≡⊙◉〃ゞ╯╰шШﾛェｪ∪ᐛᗜᵕ◔꒪꒳≖•˙￣ᴥ๑☻өㅁㅂㅎ﹏‸◞◟ꇴ˃˂ᗨԾ◍㉦◠՞ਊρヮ".unicodeScalars)

    /// 字 (ひらがな・カタカナと長音・漢字・英数字。全角を含む)。半角カタカナは数えない (顔文字の後ろに付けた ｱﾁｬｰ のような字)
    static func isWordScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x30 ... 0x39, 0x41 ... 0x5A, 0x61 ... 0x7A,
             0x3041 ... 0x309F, 0x30A1 ... 0x30FA, 0x30FC,
             0x3400 ... 0x4DBF, 0x4E00 ... 0x9FFF, 0xF900 ... 0xFAFF,
             0xFF10 ... 0xFF19, 0xFF21 ... 0xFF3A, 0xFF41 ... 0xFF5A:
            return true
        default:
            return false
        }
    }

    /// 顔文字の表記か。空白を除いて 2 字以上で、次のどちらか (絵文字だけの字は除く):
    /// - 顔の部品の字があり、字 (かな・漢字・英数字) が半分より少ない ((^_^;)・^^;・(´・ω・`)・m(_ _)m)
    /// - 中に字の無い、空でない ( ) の組がある ((..)・(><))。() のような空の組・(笑) のように字の入った組は顔文字にしない
    public static func isKaomoji(_ text: String) -> Bool {
        guard isEnabled else {
            return false
        }
        var count = 0
        var words = 0
        var faces = 0
        var parens = false
        for scalar in text.unicodeScalars where !scalar.properties.isWhitespace {
            count += 1
            if isWordScalar(scalar) {
                words += 1
            }
            if faceParts.contains(scalar) {
                faces += 1
            }
            if scalar == "(" || scalar == "（" {
                parens = true
            }
        }
        guard count >= 2, faces > 0 || parens, !HaniWordEmojiCandidates.isEmoji(text) else {
            return false
        }
        if faces > 0 && words * 2 < count {
            return true
        }
        return parens && Self.hasSymbolParenGroup(text)
    }

    /// 中に字の無い、空でない ( ) の組があるか
    static func hasSymbolParenGroup(_ text: String) -> Bool {
        var inside: [Unicode.Scalar]? = nil
        for scalar in text.unicodeScalars {
            if scalar == "(" || scalar == "（" {
                inside = []
            } else if scalar == ")" || scalar == "）" {
                if let group = inside?.filter({ !$0.properties.isWhitespace }), !group.isEmpty, !group.contains(where: isWordScalar) {
                    return true
                }
                inside = nil
            } else {
                inside?.append(scalar)
            }
        }
        return false
    }

    /// 顔文字の追加辞書 (本体アプリの kaomoji_dict.tsv。利用者辞書に品詞 3・意味 260 で書き出す) の行か
    public static func isKaomojiDictionaryRow(_ element: DicdataElement) -> Bool {
        element.metadata.contains(.isFromUserDictionary) && element.lcid == 3 && element.rcid == 3 && element.mid == 260
    }

    /// 読みが「かおもじ」の行のうち、かな・漢字だけでできていない表記 (><・orz・U^ェ^U・(-人-) のように、表記だけでは顔文字と見分けにくい物も、
    /// この読みの行は顔文字。顔文字・かおもじ のような語そのものは除く)
    public static func isKaomojiReadingRow(_ element: DicdataElement) -> Bool {
        element.ruby == "カオモジ" && element.word.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x3041 ... 0x309F, 0x30A1 ... 0x30FC, 0x3400 ... 0x4DBF, 0x4E00 ... 0x9FFF, 0xF900 ... 0xFAFF:
                return false
            default:
                return true
            }
        }
    }

    /// 顔文字の語か (表記が顔文字・顔文字の追加辞書の行・読みが「かおもじ」の行)
    public static func isKaomoji(_ element: DicdataElement) -> Bool {
        isEnabled && (isKaomojiDictionaryRow(element) || isKaomojiReadingRow(element) || isKaomoji(element.word))
    }

    /// 顔文字を交ぜた候補か (語のどれかが顔文字。語の並びの無い候補は表記で見る)
    public static func containsKaomoji(_ candidate: Candidate) -> Bool {
        guard isEnabled else {
            return false
        }
        if candidate.data.contains(where: { isKaomoji($0) }) {
            return true
        }
        return isKaomoji(candidate.text)
    }

    /// 顔文字を交ぜた候補を、順を保って一覧の一番下へ
    public static func movingToEnd(_ candidates: [Candidate]) -> [Candidate] {
        guard isEnabled else {
            return candidates
        }
        var others: [Candidate] = []
        var kaomoji: [Candidate] = []
        for candidate in candidates {
            if containsKaomoji(candidate) {
                kaomoji.append(candidate)
            } else {
                others.append(candidate)
            }
        }
        return kaomoji.isEmpty ? candidates : others + kaomoji
    }
}
