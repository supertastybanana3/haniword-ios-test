import CustardKit

public extension Custard {
    /// HaniWord: iPad の日本語のキーで、スライドで出せる記号 (キーの表から作る。候補の並べで使う)
    static var haniwordPadSlideSymbols: [String] {
        DefaultQwertyCustards.padSlideSymbols
    }

    static let qwertyJapanese = DefaultQwertyCustards.japanese
    /// iPad の縦で使う、純正の iPad の日本語ローマ字キーボードに近い並び
    static let qwertyJapanesePad = DefaultQwertyCustards.japanesePad
    /// iPad の縦で使う、純正の iPad の英語（QWERTY）キーボードに近い並び
    static let qwertyEnglishPad = DefaultQwertyCustards.englishPad
    /// iPad の縦で使う、純正の iPad の数字の面に近い並び
    static let qwertyNumbersPad = DefaultQwertyCustards.numbersPad
    /// iPad の縦で使う、純正の iPad の記号の面に近い並び
    static let qwertySymbolsPad = DefaultQwertyCustards.symbolsPad
    /// iPad の横で使う並び（4 段目の幅だけが縦と違う）
    static let qwertyJapanesePadLandscape = DefaultQwertyCustards.japanesePadLandscape
    /// 1 段目の左の切り替えのキーをオンの色にした並び
    static let qwertyJapanesePadModeK = DefaultQwertyCustards.japanesePadModeK
    static let qwertyJapanesePadLandscapeModeK = DefaultQwertyCustards.japanesePadLandscapeModeK
    static let qwertyEnglishPadLandscape = DefaultQwertyCustards.englishPadLandscape
    static let qwertyNumbersPadLandscape = DefaultQwertyCustards.numbersPadLandscape
    static let qwertySymbolsPadLandscape = DefaultQwertyCustards.symbolsPadLandscape
    static let qwertyEnglish = DefaultQwertyCustards.english(
        shiftKeyPlacement: .none
    )
    static let qwertyNumbers = DefaultQwertyCustards.numbers(
        customKeys: .defaultValue
    )
    static let qwertySymbols = DefaultQwertyCustards.symbols

    static func qwertyEnglish(useShiftKey: Bool) -> Custard {
        DefaultQwertyCustards.english(
            shiftKeyPlacement: useShiftKey ? .bottom : .none
        )
    }

    static func qwertyEnglish(
        useShiftKey: Bool,
        useDeprecatedShiftKeyBehavior: Bool
    ) -> Custard {
        let shiftKeyPlacement: DefaultQwertyCustards.ShiftKeyPlacement
        if useShiftKey {
            shiftKeyPlacement = useDeprecatedShiftKeyBehavior ? .left : .bottom
        } else {
            shiftKeyPlacement = .none
        }
        return DefaultQwertyCustards.english(
            shiftKeyPlacement: shiftKeyPlacement
        )
    }

    static func qwertyNumbers(customKeys: QwertyCustomKeysValue) -> Custard {
        DefaultQwertyCustards.numbers(customKeys: customKeys)
    }
}

private enum DefaultQwertyCustards {
    enum ShiftKeyPlacement: Equatable {
        case none
        case left
        case bottom
    }

    private static let layout = CustardInterfaceLayout.gridFit(
        .init(rowCount: 10, columnCount: 4)
    )

    static var japanese: Custard {
        var keys = letterKeys(
            secondRowTrailingKey: inputKey(
                "ー",
                variations: ["ー", "。", "、", "！", "？", "・"]
            )
        )
        keys[position(0, 2, width: 1.4)] = .system(.qwertyLanguageSwitch)
        addThirdRowLetters(to: &keys)
        addBottomRow(
            to: &keys,
            leadingKey: tabKey(
                label: .systemImage("textformat.123"),
                destination: .qwerty_numbers
            )
        )
        return custard(
            identifier: "japanese_qwerty",
            displayName: "日本語QWERTY",
            language: .ja_JP,
            inputStyle: .roman2kana,
            keys: keys
        )
    }

    /// iPad（縦）の純正キーボードの並び。1 列を半分のキーの幅にした 25 列の格子に置く。
    /// 純正の実測（11 インチ、iPadOS 27）の幅をキーの間隔の単位で表すと、
    /// 1 段目 tab 1.25・q〜p・削除 1.25、2 段目 abc 1.6・a〜l・改行 1.9、
    /// 3 段目 shift 2.05・z〜m・「!、」「?。」「ー」・空き、4 段目 地球儀・.?123・マイク 各 1.05・空白 6.35・.?123 1.5・隠す 1.5。
    /// マイクはキーボードの拡張から使えないので、絵文字のタブを置く。
    /// 横（2026-12-04 実測）も 1〜3 段目は同じで、4 段目だけ 地球儀・.?123・マイク 各 1・空白 6.65・.?123 1.425・隠す 1.425。
    static var japanesePad: Custard {
        pad(isJapanese: true, landscape: false)
    }

    static var japanesePadLandscape: Custard {
        pad(isJapanese: true, landscape: true)
    }

    static var japanesePadModeK: Custard {
        pad(isJapanese: true, landscape: false, modeK: true)
    }

    static var japanesePadLandscapeModeK: Custard {
        pad(isJapanese: true, landscape: true, modeK: true)
    }

    static var englishPadLandscape: Custard {
        pad(isJapanese: false, landscape: true)
    }

    static var numbersPadLandscape: Custard {
        numbersPad(landscape: true)
    }

    static var symbolsPadLandscape: Custard {
        symbolsPad(landscape: true)
    }

    /// 4 段目の 6 つのキー（地球儀・.?123 か あいう・絵文字・空白・.?123 か あいう・隠す）の、25 列の格子での始まりと幅
    private static func padBottomRow(landscape: Bool) -> [(x: Double, width: Double)] {
        if landscape {
            // 横の純正: 地球儀 163px・.?123 163px・マイク 164px・空白 1243px・.?123 243px・隠す 244px（間 29px、単位 95.56px）
            [(0, 2), (2, 2), (4, 2), (6, 13.3), (19.3, 2.85), (22.15, 2.85)]
        } else {
            [(0, 2.1), (2.1, 2.1), (4.2, 2.1), (6.3, 12.7), (19, 3), (22, 3)]
        }
    }

    /// 英語は 2 段目の左が「あいう」、3 段目の右が「!,」「?.」と、純正の「全角」の場所に右の shift。
    /// キーフリックの字も英語の並び（a〜l は @ # ¥ & * ( ) ' "、z〜m は % - + = / ; :）。
    static var englishPad: Custard {
        pad(isJapanese: false, landscape: false)
    }

    /// 純正の iPad の数字の面（kb_v01_num.png）。キーの上の小さな字は記号の面の同じ場所の字で、キーフリックで入る。
    /// 2 段目の左の「取り消し」は他社のキーボードからホストの取り消しを呼べないので置かない。
    static var numbersPad: Custard {
        numbersPad(landscape: false)
    }

    private static func numbersPad(landscape: Bool) -> Custard {
        padSymbols(
            rows: [
                ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"],
                ["@", "#", "¥", "-", "*", "(", ")", "「", "」"],
                ["^_^", "%", "〜", "…", "/", ";", ":"],
            ],
            flickRows: [
                ["〒", "々", "〆", "※", "{", "}", "'", "\"", ",", "."],
                ["$", "€", "£", "&", "^", "[", "]", "『", "』"],
                ["・", "_", "+", "=", "\\", "<", ">"],
            ],
            switchLabel: "#+=",
            switchDestination: .qwerty_symbols,
            usesPlainPunctuation: false,
            identifier: landscape ? "numbers_qwerty_pad_landscape" : "numbers_qwerty_pad",
            displayName: "数字QWERTY（iPad）",
            landscape: landscape
        )
    }

    /// 純正の iPad の記号の面（kb_v02_sym.png）。2 段目の左の「やり直し」は置かない。
    static var symbolsPad: Custard {
        symbolsPad(landscape: false)
    }

    private static func symbolsPad(landscape: Bool) -> Custard {
        padSymbols(
            rows: [
                ["〒", "々", "〆", "※", "{", "}", "'", "\"", ",", "."],
                ["$", "€", "£", "&", "^", "[", "]", "『", "』"],
                ["・", "_", "+", "=", "\\", "<", ">"],
            ],
            flickRows: nil,
            switchLabel: "123",
            switchDestination: .qwerty_numbers,
            usesPlainPunctuation: true,
            identifier: landscape ? "symbols_qwerty_pad_landscape" : "symbols_qwerty_pad",
            displayName: "記号QWERTY（iPad）",
            landscape: landscape
        )
    }

    private static func padSymbols(
        rows: [[String]],
        flickRows: [[String]]?,
        switchLabel: String,
        switchDestination: TabData.SystemTab,
        usesPlainPunctuation: Bool,
        identifier: String,
        displayName: String,
        landscape: Bool
    ) -> Custard {
        var keys: [CustardKeyPositionSpecifier: CustardInterfaceKey] = [:]
        let rowStarts: [Double] = [2.5, 3.2, 4.1]
        for (rowIndex, row) in rows.enumerated() {
            var flickCharacters: [String: String] = [:]
            if let flickRows {
                for (character, flickCharacter) in zip(row, flickRows[rowIndex]) {
                    flickCharacters[character] = flickCharacter
                }
            }
            for (index, character) in row.enumerated() {
                keys[padPosition(rowStarts[rowIndex] + 2 * Double(index), rowIndex)] = padLetterKey(character, flickCharacters: flickCharacters)
            }
        }
        // 1 段目
        keys[padPosition(0, 0, width: 2.5)] = padSpecialKey(
            label: .systemImage("arrow.right.to.line"),
            actions: [.directInput("\t")]
        )
        keys[padPosition(22.5, 0, width: 2.5)] = deleteKey
        // 2 段目
        keys[padPosition(21.2, 1, width: 3.8)] = .system(.enter)
        // 3 段目
        keys[padPosition(0, 2, width: 4.1)] = tabKey(label: .text(switchLabel), destination: switchDestination)
        if usesPlainPunctuation {
            // 記号の面は「!」「?」の 1 字のキー
            keys[padPosition(18.1, 2)] = padLetterKey("!", flickCharacters: [:])
            keys[padPosition(20.1, 2)] = padLetterKey("?", flickCharacters: [:])
        } else {
            keys[padPosition(18.1, 2)] = padPunctuationKey(upper: "!", lower: "、", variations: ["、", "!", "！", ","])
            keys[padPosition(20.1, 2)] = padPunctuationKey(upper: "?", lower: "。", variations: ["。", "?", "？", "."])
        }
        keys[padPosition(22.1, 2, width: 2.9)] = tabKey(label: .text(switchLabel), destination: switchDestination)
        // 4 段目（「あいう」は元の言語へ戻る）
        let bottom = padBottomRow(landscape: landscape)
        keys[padPosition(bottom[0].x, 3, width: bottom[0].width)] = .system(.changeKeyboard)
        keys[padPosition(bottom[1].x, 3, width: bottom[1].width)] = .system(.qwertyLanguageSwitch)
        keys[padPosition(bottom[2].x, 3, width: bottom[2].width)] = padSpecialKey(
            label: .systemImage("face.smiling"),
            actions: [.moveTab(.system(.emoji_tab))]
        )
        keys[padPosition(bottom[3].x, 3, width: bottom[3].width)] = .system(.qwertySpace)
        keys[padPosition(bottom[4].x, 3, width: bottom[4].width)] = .system(.qwertyLanguageSwitch)
        keys[padPosition(bottom[5].x, 3, width: bottom[5].width)] = padSpecialKey(
            label: .systemImage("keyboard.chevron.compact.down"),
            actions: [.dismissKeyboard]
        )
        return Custard(
            identifier: identifier,
            // HaniWord: 言語を決めない (前の面の言語のまま)。日本語の面から来たときは、字を確定せずに入力中の字に足す
            // (azooKey の iPhone の数字のタブと同じ。数字の間の 。 、 の打ち分けと記号の形を、数字と記号の面でも効かせるため)
            language: .undefined,
            input_style: .direct,
            metadata: .init(
                custard_version: .v1_2,
                display_name: displayName
            ),
            interface: .init(
                keyStyle: .pcStyle,
                keyLayout: .gridFit(.init(rowCount: 25, columnCount: 4)),
                keys: keys
            )
        )
    }

    private static func pad(isJapanese: Bool, landscape: Bool, modeK: Bool = false) -> Custard {
        let flickCharacters = isJapanese ? padKeyFlickCharacters : padEnglishKeyFlickCharacters
        var keys: [CustardKeyPositionSpecifier: CustardInterfaceKey] = [:]
        // 1 段目 (日本語は、左端を切り替えのキーに。オンのときは選んだ色)
        if isJapanese {
            keys[padPosition(0, 0, width: 2.5)] = .custom(
                .init(
                    design: .init(label: .systemImage("hare"), color: modeK ? .selected : .special),
                    press_actions: [.input(HaniWordModeKKey.text)],
                    longpress_actions: .none,
                    variations: [],
                    shows_tap_bubble: false
                )
            )
        } else {
            keys[padPosition(0, 0, width: 2.5)] = padSpecialKey(
                label: .systemImage("arrow.right.to.line"),
                actions: [.directInput("\t")]
            )
        }
        for (index, letter) in ["q", "w", "e", "r", "t", "y", "u", "i", "o", "p"].enumerated() {
            // 切り替えた入力の道の間は、1〜9 のスライドを「番号の候補を選ぶ (選べなければその数字を入れる)」に
            keys[padPosition(2.5 + 2 * Double(index), 0)] = padLetterKey(letter, flickCharacters: flickCharacters, choosesNumber: modeK)
        }
        keys[padPosition(22.5, 0, width: 2.5)] = deleteKey
        // 2 段目
        keys[padPosition(0, 1, width: 3.2)] = padSpecialKey(
            label: .text(isJapanese ? "abc" : "あいう"),
            actions: [.moveTab(.system(isJapanese ? .user_english : .user_japanese))]
        )
        for (index, letter) in ["a", "s", "d", "f", "g", "h", "j", "k", "l"].enumerated() {
            keys[padPosition(3.2 + 2 * Double(index), 1)] = padLetterKey(letter, flickCharacters: flickCharacters)
        }
        keys[padPosition(21.2, 1, width: 3.8)] = .system(.enter)
        // 3 段目
        keys[padPosition(0, 2, width: 4.1)] = .system(.qwertyShift)
        for (index, letter) in ["z", "x", "c", "v", "b", "n", "m"].enumerated() {
            keys[padPosition(4.1 + 2 * Double(index), 2)] = padLetterKey(letter, flickCharacters: flickCharacters)
        }
        if isJapanese {
            keys[padPosition(18.1, 2)] = padPunctuationKey(upper: "!", lower: "、", variations: ["、", "!", "！", ","])
            keys[padPosition(20.1, 2)] = padPunctuationKey(upper: "?", lower: "。", variations: ["。", "?", "？", "."])
            // HaniWord: 長押しで ^ _ ・ (^ _ は上付き・下付き x^2 → x²)
            keys[padPosition(22.1, 2)] = inputKey("ー", variations: ["ー", "^", "_", "・"], showsTapBubble: false)
        } else {
            keys[padPosition(18.1, 2)] = padPunctuationKey(upper: "!", lower: ",", variations: [",", "!", "、", "！"])
            keys[padPosition(20.1, 2)] = padPunctuationKey(upper: "?", lower: ".", variations: [".", "?", "。", "？"])
            keys[padPosition(22.1, 2, width: 2.9)] = .system(.qwertyShift)
        }
        // 4 段目
        let bottom = padBottomRow(landscape: landscape)
        keys[padPosition(bottom[0].x, 3, width: bottom[0].width)] = .system(.changeKeyboard)
        keys[padPosition(bottom[1].x, 3, width: bottom[1].width)] = padSpecialKey(
            label: .text(".?123"),
            actions: [.moveTab(.system(.qwerty_numbers))]
        )
        keys[padPosition(bottom[2].x, 3, width: bottom[2].width)] = padSpecialKey(
            label: .systemImage("face.smiling"),
            actions: [.moveTab(.system(.emoji_tab))]
        )
        keys[padPosition(bottom[3].x, 3, width: bottom[3].width)] = .system(.qwertySpace)
        keys[padPosition(bottom[4].x, 3, width: bottom[4].width)] = padSpecialKey(
            label: .text(".?123"),
            actions: [.moveTab(.system(.qwerty_numbers))]
        )
        keys[padPosition(bottom[5].x, 3, width: bottom[5].width)] = padSpecialKey(
            label: .systemImage("keyboard.chevron.compact.down"),
            actions: [.dismissKeyboard]
        )
        return Custard(
            identifier: (isJapanese ? "japanese_qwerty_pad" : "english_qwerty_pad") + (landscape ? "_landscape" : "") + (modeK ? "_k" : ""),
            language: isJapanese ? .ja_JP : .en_US,
            input_style: isJapanese ? .roman2kana : .direct,
            metadata: .init(
                custard_version: .v1_2,
                display_name: isJapanese ? "日本語QWERTY（iPad）" : "英語QWERTY（iPad）"
            ),
            interface: .init(
                keyStyle: .pcStyle,
                keyLayout: .gridFit(.init(rowCount: 25, columnCount: 4)),
                keys: keys
            )
        )
    }

    /// 文字キーの長押しで出すアクセントの一覧。純正の英語キーボードと同じ形（全角は出さない）。
    /// e は iPadOS 27 の「English & Español」で実測した 9 字、ほかは一般的な iOS の英語キーボードの組。
    private static let padAccentVariations: [String: [String]] = [
        "a": ["à", "á", "â", "ä", "æ", "ã", "å", "ā"],
        "c": ["ç", "ć", "č"],
        "e": ["ė", "ē", "ẽ", "ę", "ě", "ê", "è", "é", "ë"],
        "i": ["î", "ï", "í", "ī", "į", "ì"],
        "l": ["ł"],
        "n": ["ñ", "ń"],
        "o": ["ô", "ö", "ò", "ó", "œ", "ø", "ō", "õ"],
        "s": ["ß", "ś", "š"],
        "u": ["û", "ü", "ù", "ú", "ū"],
        "y": ["ÿ"],
        "z": ["ž", "ź", "ż"],
    ]

    /// キーフリック（キーを下へずらす）で入る字。純正の iPad の日本語ローマ字の、キーの上の小さな字（実測）。
    /// HaniWord: iPad の日本語のキーの、スライドで出せる記号 (キーの上の小さな字のうち記号の物と、句読点のキーの上下の字)。候補の並べで使う
    static var padSlideSymbols: [String] {
        padKeyFlickCharacters.values.filter { !$0.contains(where: { $0.isLetter || $0.isNumber }) }.sorted() + ["!", "、", "?", "。"]
    }

    private static let padKeyFlickCharacters: [String: String] = [
        "q": "1", "w": "2", "e": "3", "r": "4", "t": "5", "y": "6", "u": "7", "i": "8", "o": "9", "p": "0",
        "a": "@", "s": "#", "d": "¥", "f": "-", "g": "*", "h": "(", "j": ")", "k": "「", "l": "」",
        "z": "^_^", "x": "%", "c": "〜", "v": "…", "b": "/", "n": ";", "m": ":",
    ]

    /// 英語のキーフリックの字（純正の iPad の英語 QWERTY–JIS の、キーの上の小さな字。kb_v07_english.png）
    private static let padEnglishKeyFlickCharacters: [String: String] = [
        "q": "1", "w": "2", "e": "3", "r": "4", "t": "5", "y": "6", "u": "7", "i": "8", "o": "9", "p": "0",
        "a": "@", "s": "#", "d": "¥", "f": "&", "g": "*", "h": "(", "j": ")", "k": "'", "l": "\"",
        "z": "%", "x": "-", "c": "+", "v": "=", "b": "/", "n": ";", "m": ":",
    ]

    /// choosesNumber: 下へのスライドの数字 1〜9 を、番号の候補を選ぶ印 (HaniWordModeKKey.numberText) にする
    private static func padLetterKey(_ letter: String, flickCharacters: [String: String], choosesNumber: Bool = false) -> CustardInterfaceKey {
        var variations: [CustardInterfaceVariation] = []
        if let flickCharacter = flickCharacters[letter] {
            let number = choosesNumber ? Int(flickCharacter).flatMap { (1...9).contains($0) ? $0 : nil } : nil
            variations.append(
                .init(
                    type: .flickVariation(.bottom),
                    key: .init(
                        design: .init(label: .text(flickCharacter)),
                        press_actions: [.input(number.map(HaniWordModeKKey.numberText) ?? flickCharacter)],
                        longpress_actions: .none
                    )
                )
            )
        }
        for accent in padAccentVariations[letter] ?? [] {
            variations.append(
                .init(
                    type: .longpressVariation,
                    key: .init(
                        design: .init(label: .text(accent)),
                        press_actions: [.input(accent)],
                        longpress_actions: .none
                    )
                )
            )
        }
        // 純正の iPad は押したときの吹き出しを出さない
        return .custom(
            .init(
                design: .init(label: .text(letter), color: .normal),
                press_actions: [.input(letter)],
                longpress_actions: .none,
                variations: variations,
                shows_tap_bubble: false
            )
        )
    }

    private static func padPunctuationKey(upper: String, lower: String, variations: [String]) -> CustardInterfaceKey {
        // 純正の「!、」「?。」は、押すと下の字、下へずらすと上の字
        var allVariations: [CustardInterfaceVariation] = [
            .init(
                type: .flickVariation(.bottom),
                key: .init(
                    design: .init(label: .text(upper)),
                    press_actions: [.input(upper)],
                    longpress_actions: .none
                )
            ),
        ]
        for variation in variations {
            allVariations.append(
                .init(
                    type: .longpressVariation,
                    key: .init(
                        design: .init(label: .text(variation)),
                        press_actions: [.input(variation)],
                        longpress_actions: .none
                    )
                )
            )
        }
        return .custom(
            .init(
                design: .init(label: .mainAndSub(upper, lower), color: .normal),
                press_actions: [.input(lower)],
                longpress_actions: .none,
                variations: allVariations,
                shows_tap_bubble: false
            )
        )
    }

    private static func padSpecialKey(label: CustardKeyLabelStyle, actions: [CodableActionData]) -> CustardInterfaceKey {
        .custom(
            .init(
                design: .init(label: label, color: .special),
                press_actions: actions,
                longpress_actions: .none,
                variations: [],
                shows_tap_bubble: false
            )
        )
    }

    private static func padPosition(_ x: Double, _ y: Int, width: Double = 2) -> CustardKeyPositionSpecifier {
        .gridFit(.init(x: x, y: Double(y), width: width))
    }

    static func english(shiftKeyPlacement: ShiftKeyPlacement) -> Custard {
        let secondRowTrailingKey: CustardInterfaceKey? = if shiftKeyPlacement == .bottom {
            inputKey(
                ".",
                variations: [".", ",", "!", "?", "'", "\""]
            )
        } else if shiftKeyPlacement == .none {
            .system(.upperLower)
        } else {
            nil
        }
        let secondRowLeadingKey: CustardInterfaceKey? =
            shiftKeyPlacement == .left ? .system(.qwertyShift) : nil
        var keys = letterKeys(
            secondRowLeadingKey: secondRowLeadingKey,
            secondRowTrailingKey: secondRowTrailingKey
        )
        keys[position(0, 2, width: 1.4)] = .system(.qwertyLanguageSwitch)
        addThirdRowLetters(to: &keys)
        addBottomRow(
            to: &keys,
            leadingKey: shiftKeyPlacement == .bottom
                ? .system(.qwertyShift)
                : tabKey(
                    label: .systemImage("textformat.123"),
                    destination: .qwerty_numbers
                )
        )
        return custard(
            identifier: "english_qwerty",
            displayName: "英語QWERTY",
            language: .en_US,
            inputStyle: .direct,
            keys: keys
        )
    }

    static func numbers(customKeys: QwertyCustomKeysValue) -> Custard {
        var keys: [CustardKeyPositionSpecifier: CustardInterfaceKey] = [:]
        let numberVariations = [
            ["1", "１", "一", "①"],
            ["2", "２", "二", "②"],
            ["3", "３", "三", "③"],
            ["4", "４", "四", "④"],
            ["5", "５", "五", "⑤"],
            ["6", "６", "六", "⑥"],
            ["7", "７", "七", "⑦"],
            ["8", "８", "八", "⑧"],
            ["9", "９", "九", "⑨"],
            ["0", "０", "〇", "⓪"],
        ]
        for (index, variations) in numberVariations.enumerated() {
            keys[position(Double(index), 0)] = inputKey(
                variations[0],
                variations: variations
            )
        }

        let secondRow: [(String, [String])] = [
            ("-", []),
            ("/", ["/", "\\"]),
            (":", [":", "：", ";", "；"]),
            ("@", ["@", "＠"]),
            ("(", []),
            (")", []),
            ("「", ["「", "『", "【", "（", "《"]),
            ("」", ["」", "』", "】", "）", "》"]),
            ("¥", ["¥", "￥", "$", "＄", "€", "₿", "£", "¤"]),
            ("&", ["&", "＆"]),
        ]
        for (index, item) in secondRow.enumerated() {
            keys[position(Double(index), 1)] = inputKey(
                item.0,
                variations: item.1
            )
        }

        keys[position(0, 2, width: 1.4)] = tabKey(
            label: .text("#+="),
            destination: .qwerty_symbols
        )
        let middleKeys = customKeys.keys.isEmpty
            ? legacyNumberMiddleKeys
            : customKeys.keys
        let middleKeyWidth = 7.0 / Double(middleKeys.count)
        let middleKeyGeometry = middleKeys.count == punctuationGeometry.count
            ? punctuationGeometry
            : middleKeys.indices.map { index in
                (
                    x: 1.5 + Double(index) * middleKeyWidth,
                    width: middleKeyWidth
                )
            }
        for (key, geometry) in zip(middleKeys, middleKeyGeometry) {
            keys[
                position(
                    geometry.x,
                    2,
                    width: geometry.width
                )
            ] = customInputKey(
                label: key.name,
                actions: key.actions,
                variations: key.longpresses
            )
        }
        keys[position(8.6, 2, width: 1.4)] = deleteKey

        addBottomRow(
            to: &keys,
            leadingKey: .system(.qwertyLanguageSwitch)
        )
        return custard(
            identifier: "numbers_qwerty",
            displayName: "数字QWERTY",
            language: .none,
            inputStyle: .direct,
            keys: keys
        )
    }

    static var symbols: Custard {
        var keys: [CustardKeyPositionSpecifier: CustardInterfaceKey] = [:]
        let firstRow: [(String, [String])] = [
            ("[", ["［"]),
            ("]", ["］"]),
            ("{", ["｛"]),
            ("}", ["｝"]),
            ("#", ["＃"]),
            ("%", ["％"]),
            ("^", ["＾"]),
            ("*", ["＊"]),
            ("+", ["＋", "±"]),
            ("=", ["＝", "≡", "≒", "≠"]),
        ]
        for (index, item) in firstRow.enumerated() {
            keys[position(Double(index), 0)] = inputKey(
                item.0,
                variations: item.1,
                showsTapBubble: !item.1.isEmpty
            )
        }

        let secondRow: [(String, [String])] = [
            ("_", []),
            ("\\", ["/", "\\"]),
            (";", [":", "：", ";", "；"]),
            ("|", ["｜"]),
            ("<", ["＜"]),
            (">", ["＞"]),
            ("\"", ["＂", "“", "”"]),
            ("'", ["`"]),
            ("$", ["＄"]),
            ("€", ["¥", "￥", "$", "＄", "€", "₿", "£", "¤"]),
        ]
        for (index, item) in secondRow.enumerated() {
            keys[position(Double(index), 1)] = inputKey(
                item.0,
                variations: item.1,
                showsTapBubble: !item.1.isEmpty
            )
        }

        keys[position(0, 2, width: 1.4)] = tabKey(
            label: .systemImage("textformat.123"),
            destination: .qwerty_numbers
        )
        let punctuation: [(String, [String])] = [
            (".", ["。", "."]),
            (",", ["、", ","]),
            ("?", ["？", "?"]),
            ("!", ["！", "!"]),
            ("…", []),
        ]
        for (item, geometry) in zip(punctuation, punctuationGeometry) {
            keys[position(geometry.x, 2, width: geometry.width)] = inputKey(
                item.0,
                variations: item.1,
                showsTapBubble: !item.1.isEmpty
            )
        }
        keys[position(8.6, 2, width: 1.4)] = deleteKey

        addBottomRow(
            to: &keys,
            leadingKey: .system(.qwertyLanguageSwitch)
        )
        return custard(
            identifier: "symbols_qwerty",
            displayName: "記号QWERTY",
            language: .none,
            inputStyle: .direct,
            keys: keys
        )
    }

    private static func custard(
        identifier: String,
        displayName: String,
        language: CustardLanguage,
        inputStyle: CustardInputStyle,
        keys: [CustardKeyPositionSpecifier: CustardInterfaceKey]
    ) -> Custard {
        Custard(
            identifier: identifier,
            language: language,
            input_style: inputStyle,
            metadata: .init(
                custard_version: .v1_2,
                display_name: displayName
            ),
            interface: .init(
                keyStyle: .pcStyle,
                keyLayout: layout,
                keys: keys
            )
        )
    }

    private static func letterKeys(
        secondRowLeadingKey: CustardInterfaceKey? = nil,
        secondRowTrailingKey: CustardInterfaceKey? = nil
    ) -> [CustardKeyPositionSpecifier: CustardInterfaceKey] {
        var keys: [CustardKeyPositionSpecifier: CustardInterfaceKey] = [:]
        for (index, letter) in ["q", "w", "e", "r", "t", "y", "u", "i", "o", "p"].enumerated() {
            keys[position(Double(index), 0)] = inputKey(letter)
        }
        if let secondRowLeadingKey {
            keys[position(0, 1)] = secondRowLeadingKey
        }
        let secondRowOffset = secondRowLeadingKey == nil ? 0.0 : 1.0
        for (index, letter) in ["a", "s", "d", "f", "g", "h", "j", "k", "l"].enumerated() {
            keys[position(secondRowOffset + Double(index), 1)] = inputKey(letter)
        }
        if let secondRowTrailingKey {
            keys[position(9, 1)] = secondRowTrailingKey
        }
        return keys
    }

    private static func addThirdRowLetters(
        to keys: inout [CustardKeyPositionSpecifier: CustardInterfaceKey]
    ) {
        for (index, letter) in ["z", "x", "c", "v", "b", "n", "m"].enumerated() {
            keys[position(1.5 + Double(index), 2)] = inputKey(letter)
        }
        keys[position(8.6, 2, width: 1.4)] = deleteKey
    }

    private static func addBottomRow(
        to keys: inout [CustardKeyPositionSpecifier: CustardInterfaceKey],
        leadingKey: CustardInterfaceKey
    ) {
        keys[position(0, 3, width: 1.4)] = leadingKey
        keys[position(1.4, 3, width: 1.4)] = .system(.qwertyDynamicChange)
        keys[position(2.8, 3, width: 4.4)] = .system(.qwertySpace)
        keys[position(7.2, 3, width: 2.8)] = .system(.enter)
    }

    private static func inputKey(
        _ input: String,
        variations: [String] = [],
        showsTapBubble: Bool = true
    ) -> CustardInterfaceKey {
        .custom(
            .init(
                design: .init(label: .text(input), color: .normal),
                press_actions: [.input(input)],
                longpress_actions: .none,
                variations: variations.map { variation in
                    .init(
                        type: .longpressVariation,
                        key: .init(
                            design: .init(label: .text(variation)),
                            press_actions: [.input(variation)],
                            longpress_actions: .none
                        )
                    )
                },
                shows_tap_bubble: showsTapBubble
            )
        )
    }

    private static func customInputKey(
        label: String,
        actions: [CodableActionData],
        variations: [QwertyVariationKey]
    ) -> CustardInterfaceKey {
        .custom(
            .init(
                design: .init(label: .text(label), color: .normal),
                press_actions: actions,
                longpress_actions: .none,
                variations: variations.map { variation in
                    .init(
                        type: .longpressVariation,
                        key: .init(
                            design: .init(label: .text(variation.name)),
                            press_actions: variation.actions,
                            longpress_actions: .none
                        )
                    )
                },
                shows_tap_bubble: !variations.isEmpty
            )
        )
    }

    private static func tabKey(
        label: CustardKeyLabelStyle,
        destination: TabData.SystemTab
    ) -> CustardInterfaceKey {
        .custom(
            .init(
                design: .init(label: label, color: .special),
                press_actions: [.moveTab(.system(destination))],
                longpress_actions: .init(start: [.toggleTabBar]),
                variations: [],
                shows_tap_bubble: false
            )
        )
    }

    private static var deleteKey: CustardInterfaceKey {
        .custom(
            .init(
                design: .init(
                    label: .systemImage("delete.left"),
                    color: .special
                ),
                press_actions: [.delete(1)],
                longpress_actions: .init(repeat: [.delete(1)]),
                variations: [],
                shows_tap_bubble: false
            )
        )
    }

    private static let legacyNumberMiddleKeys: [QwertyCustomKey] = [
        .init(
            name: ".",
            actions: [.input(".")],
            longpresses: [".", ",", "!", "?", "'", "\""].map {
                .init(name: $0, actions: [.input($0)])
            }
        ),
        .init(name: ",", actions: [.input(",")], longpresses: []),
        .init(name: "?", actions: [.input("?")], longpresses: []),
        .init(name: "!", actions: [.input("!")], longpresses: []),
        .init(name: "…", actions: [.input("…")], longpresses: []),
    ]

    private static let punctuationGeometry: [(x: Double, width: Double)] = [
        (1.5, 1.4),
        (2.9, 1.4),
        (4.3, 1.4),
        (5.7, 1.4),
        (7.1, 1.4),
    ]

    private static func position(
        _ x: Double,
        _ y: Int,
        width: Double = 1
    ) -> CustardKeyPositionSpecifier {
        .gridFit(
            .init(
                x: x,
                y: Double(y),
                width: width
            )
        )
    }
}

/// 1 段目の左の切り替えのキーが入れる印 (キーボードの動作の側で受け取り、字としては入れない)
public enum HaniWordModeKKey {
    public static let text = "\u{F8F0}"
    /// 番号の候補を選ぶキーの印 (後ろに 1〜9 の数字)。選べないときは、その数字を字として入れる
    private static let numberMark: Character = "\u{F8F1}"

    public static func numberText(_ number: Int) -> String {
        String(numberMark) + String(number)
    }

    /// 番号の候補を選ぶキーの印なら、その番号
    public static func number(of text: String) -> Int? {
        guard text.count == 2, text.first == numberMark, let number = text.last?.wholeNumberValue, (1...9).contains(number) else {
            return nil
        }
        return number
    }
}
