//
//  HaniWordAutoEnglish.swift
//  HaniWord: 英字の打ち分け (ローマ字で打っている途中の英単語を、英字のまま入れる)
//
//  判定は HaniWord の Windows 版の Rust (../../../HaniWordEnglish、出どころは HaniWordEnglish/UPSTREAM.txt) を静的ライブラリにしたもの。
//  ここは、キーボードの拡張の InputManager から呼ぶ薄い入口。流れは Windows 版の IME 本体 (composition.rs) と同じ:
//  - 字を打つたび、打ったキーそのままの列 (typed) を Rust に渡し、英字の語があれば、入力中の文字列 (ComposingText) を
//    英字はそのまま (.direct)、ローマ字はローマ字かな変換 (.roman2kana) で入れ直す
//  - BackSpace は、英字が入っているときは最後の 1 単位 (英字 1 字・ローマ字 1 音節) を消して入れ直す
//  - 次候補 (Space) で打ち終えるときは、打ち終えたときの区切り (きょうはとだy → きょうはtoday) で入れ直す
//  - 確定したときに知らせる (学習・今の文に日本語があるか)
//

import Foundation
// C の関数は、このモジュールの中だけで使う (キーボードの拡張の側は C のモジュールを読まなくてよい)
internal import HaniWordEnglishFFI
import KanaKanjiConverterModule

public struct HaniWordAutoEnglish: Sendable {
    /// 入れ直す 1 切れ
    public enum Piece: Equatable, Sendable {
        /// そのまま入れる (英字・語の間の空白・数字の間の . ,)
        case direct(String)
        /// ローマ字かな変換で入れる
        case roman(String)
    }

    /// 小文字で打って英字のまま入れた語の、入れた形と大文字小文字のもう一方の形 (候補の一覧の 2〜3 番に、頭の候補のその語を替えた形を出す。Windows 版 c6dcf49)
    public struct CaseAlternate: Equatable, Sendable {
        public var shown: String
        public var other: String
    }

    /// 打った文字の列からの組み立て方
    public struct Plan: Equatable, Sendable {
        /// 英字の語が入っているか
        public var english: Bool
        public var pieces: [Piece]
        /// 大文字小文字のもう一方の形 (入れた順)
        public var caseAlternates: [CaseAlternate] = []
    }

    /// 打った文字の列 (打ったキーそのまま)
    public private(set) var typed = ""
    /// typed と入力中の文字列の対応が保たれているか (カーソルを動かした・途中に入れたなどで崩れたら、その入力の間は判定しない)
    public private(set) var valid = false
    /// 入力中の文字列に英字の語が入っているか
    public private(set) var englishActive = false
    /// 最後にこちらが見た入力中の文字列。ほかの操作で変わっていたら typed は使わない
    private var expected: ComposingText?
    /// 打った列を、打ち間違いを直した列に替えたか (overrideTyped から確定まで)
    private var typedOverridden = false
    /// 入力を始めたときのキャレットの直前の字 (数字の間の 。 、 の判定。Windows 版の comp.char_before)
    public private(set) var charBefore: Character?
    /// 最後に入れ直したときの、大文字小文字のもう一方の形 (Windows 版の Composition::case_alternates。入れ直すたびに作り直す)
    private var lastCaseAlternates: [CaseAlternate] = []

    /// 韓国語・中国語を使っているか (アプリの中の試し書きの画面でだけオン)
    public private(set) var lanesOn = false
    private var laneLanguages = (korean: false, chinese: false)
    /// いまの入力の、韓国語・中国語の範囲と候補
    private var lastLanes: HaniWordLanes?

    /// いまの入力の、韓国語・中国語の範囲と候補 (打った列と入力中の文字列の対応が崩れたら無し)
    public var lanes: HaniWordLanes? {
        self.valid ? self.lastLanes : nil
    }

    /// 韓国語・中国語を使うかを替える。入力の途中では替えない
    public mutating func setLanes(korean: Bool, chinese: Bool, composingText: ComposingText) {
        let on = korean || chinese
        guard composingText.isEmpty, on != self.lanesOn else {
            return
        }
        self.lanesOn = on
        self.laneLanguages = (korean, chinese)
        self.lastLanes = nil
        hw_lanes_set(korean, chinese)
    }

    /// 打った列の組み立て方。韓国語・中国語を使っていて、その範囲か候補があればそちらを使う
    private mutating func typedPlan(finishing: Bool = false, active: Bool, otherwise: (UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?) -> Plan? {
        self.lastLanes = nil
        if self.lanesOn, let found = HaniWordLanes.plan(self.typed, finishing: finishing, englishActive: active) {
            self.lastLanes = found.lanes
            return found.plan
        }
        return Self.decode(self.typed.withCString { otherwise($0) })
    }

    /// 今の入力中の文字列の、英字の語の大文字小文字のもう一方の形 (打った列と入力中の文字列の対応が崩れたら空)
    public var caseAlternates: [CaseAlternate] {
        self.valid ? self.lastCaseAlternates : []
    }

    public init() {}

    /// 打ち分けを使うか (キーボードの拡張は既定でオン。試験で打ち分けなしと比べるときに切る)
    @MainActor public static var isEnabled = true

    /// iPad の日本語の面・数字と記号の面のキーで打った字の形。設定で選べる記号だけを、Windows 版でかなの入力中に打ったときと同じ形にする
    /// (! ? ~ は全角、( ) @ # などは半角。、。ー「」〜・英数字はそのまま)
    /// 英字の語が、英単語の表・社名と製品名の表・文脈の表・覚えた英字の語のどれかにあるか (表を読み終える前は false)
    public static func isKnownLatinWord(_ word: String) -> Bool {
        word.withCString { hw_english_known_word($0) }
    }

    /// 打ち終えの区切りで空白を入れて確定した text (打った列 raw) を「取り消す」で戻すとき、この IME の間は分けない英字の並び (小文字)。空白を入れていなければ空
    public static func spacedPhraseRuns(text: String, raw: String) -> [String] {
        guard let pointer = text.withCString({ textPointer in raw.withCString { hw_english_spaced_phrase_runs(textPointer, $0) } }) else {
            return []
        }
        defer { hw_english_free(pointer) }
        return String(cString: pointer).split(separator: "\n").map(String.init)
    }

    /// 空白を入れた英語の句・製品名を「取り消す」で戻した。この IME の間は同じ並びを分けない
    public static func declinePhrases(_ runs: [String]) {
        for run in runs {
            run.withCString { hw_english_decline_phrase($0) }
        }
    }

    public static func keySymbolForm(_ text: String) -> String {
        let fullwidthSymbols: ClosedRange<Character> = "\u{FF01}"..."\u{FF5E}"
        let otherSymbols: Set<Character> = ["“", "”", "‘", "’", "￥"]
        let hasSymbol = text.contains { (c: Character) -> Bool in
            if c.isASCII {
                return c.isPunctuation || c.isSymbol
            }
            return fullwidthSymbols.contains(c) || otherSymbols.contains(c)
        }
        guard hasSymbol else {
            return text
        }
        return text.withCString { pointer in
            guard let formed = hw_english_key_symbol_form(pointer) else {
                return text
            }
            defer { hw_english_free(formed) }
            return String(cString: formed)
        }
    }

    /// 候補を選んでいるときに数字を打ったら、確定せずに入力に戻して読みの最後の 。 、 を小数点・桁区切りに直すか
    /// (2。 を次候補で選んでから 5 → 2.5。Windows 版の number_continues_conversion)
    public static func numberContinues(reading: String, charBefore: Character?) -> Bool {
        let code = charBefore?.unicodeScalars.first?.value ?? 0
        return reading.withCString { hw_english_number_continues($0, code) }
    }

    /// 入力中の文字列に、打ち分けでそのまま入れた英字 (.direct の英字) があるとき、入力中の字そのままの候補を候補欄に必ず出す
    /// (打ち分けの判定や変換器の候補が外れたときの逃げ道)。英字と記号だけの入力 (the・iPad) なら 1 番目に (ライブ変換・Enter もその字)、
    /// かなが混ざるなら変換器の 1 番目の次に
    public static func ensureLiteralCandidate(_ candidates: inout [Candidate], composingText: ComposingText) {
        let literal = composingText.convertTarget
        guard !literal.isEmpty, composingText.input.contains(where: { element in
            guard element.inputStyle == .direct, case let .character(c) = element.piece else {
                return false
            }
            return c.isASCII && c.isLetter
        }) else {
            return
        }
        let latinOnly = literal.allSatisfy(\.isASCII)
        let position = latinOnly ? 0 : min(1, candidates.count)
        if let index = candidates.firstIndex(where: { $0.text == literal }) {
            if index > position {
                let found = candidates.remove(at: index)
                candidates.insert(found, at: position)
            }
            return
        }
        let ruby = String(String.UnicodeScalarView(literal.unicodeScalars.map { scalar in
            // ひらがなはカタカナに (読み)
            (0x3041...0x3096).contains(scalar.value) ? Unicode.Scalar(scalar.value + 0x60) ?? scalar : scalar
        }))
        let candidate = Candidate(
            text: literal,
            value: -18,
            composingCount: .inputCount(composingText.input.count),
            lastMid: MIDData.一般.mid,
            data: [DicdataElement(word: literal, ruby: ruby, cid: CIDData.固有名詞.cid, mid: MIDData.一般.mid, value: -18)]
        )
        candidates.insert(candidate, at: position)
    }

    /// iPad のキーの字を、Windows 版の打った列の字 (打ったキー) に写す。「。」「、」「ー」キーは Windows 版の . , - キーに当たる
    /// (英語の文・URL・数字の中では . , - に、日本語では 。 、 ー に、を Windows 版と同じ判定で決めるため)
    static func typedKeys(_ text: String) -> String {
        String(text.map { c -> Character in
            switch c {
            case "。": "."
            case "、": ","
            case "ー": "-"
            default: c
            }
        })
    }

    /// 入力中の文字列の末尾の、まだかなになっていないローマ字 (かk の k・わたsh の sh・pyth)。無ければ空。
    /// ローマ字かな変換 (.roman2kana・.mapped) で入れた英字の要素が末尾に続き、入力中の文字列の末尾も英字のとき、その重なる分。
    /// そのまま入れた英字 (.direct。打ち分けの英単語 iPad) は含めない。Windows 版のライブ変換が、変換する読みから外して後ろに付ける字 (live_refinement_reading) に当たる
    public static func pendingRomanTail(of composingText: ComposingText) -> String {
        let target = composingText.convertTarget
        let letters = target.reversed().prefix { $0.isASCII && $0.isLetter }.count
        guard letters > 0 else {
            return ""
        }
        var roman = 0
        for element in composingText.input.reversed() {
            guard case let .character(c) = element.piece, c.isASCII, c.isLetter, element.inputStyle != .direct else {
                break
            }
            roman += 1
        }
        return String(target.suffix(min(letters, roman)))
    }

    /// 表の置き場と学習の置き場を Rust に渡し、裏で表を読み始める (何度呼んでもよい。読むのは 1 つのプロセスで 1 回)
    public static func prepare(enabled: Bool = true) {
        #if HANIWORD_TABLES_FROM_ENV
        // Linux での試験 (HaniWordEnglish/linux) は、表の置き場を環境変数で渡す
        let tables = ProcessInfo.processInfo.environment["HANIWORD_TABLES"]
        #else
        let tables = Bundle.module.url(forResource: "Tables", withExtension: nil)?.path
        #endif
        // 学習 (english_learned.txt) は拡張の自分の置き場 (Library/HaniWord) に書く。フルアクセスが無くても書ける
        #if HANIWORD_TABLES_FROM_ENV
        // Linux には Library が無いので、書く所まで見る試験だけが環境変数で渡す
        let library = ProcessInfo.processInfo.environment["HANIWORD_LIBRARY"]
        #else
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first?
            .appendingPathComponent("HaniWord", isDirectory: true).path
        #endif
        withOptionalCString(tables) { tablesPointer in
            withOptionalCString(library) { libraryPointer in
                hw_english_init(tablesPointer, libraryPointer, enabled)
            }
        }
    }

    /// 表を読み終えたか
    public static var isReady: Bool {
        hw_english_ready()
    }

    /// 今の入力欄が覚えない欄か (ユーザー名・ワンタイムコードなど。真のあいだは英字の打ち分けの学習を書かない)
    public static func setPrivateField(_ on: Bool) {
        hw_english_set_private_field(on)
    }

    /// 入力欄が変わった (今の文に日本語があるか・英語の文の続きかを忘れる)
    public static func forgetContext() {
        hw_english_forget_context()
    }

    /// 字を入れる前に呼ぶ。新しい入力の始まり (composingText が空) なら、キャレットの前の文字列 (textBefore。読めなければ nil) を Rust に渡す
    public mutating func willInput(_ text: String, inputStyle: InputStyle, composingText: ComposingText, textBefore: String?) {
        if composingText.isEmpty {
            self.typed = ""
            self.typedOverridden = false
            self.valid = true
            self.englishActive = false
            self.lastCaseAlternates = []
            self.lastLanes = nil
            self.charBefore = textBefore?.last
            withOptionalCString(textBefore) { hw_english_begin($0, textBefore?.isEmpty ?? false) }
            hw_script_reset()
        } else if composingText != self.expected {
            self.valid = false
        }
        guard self.valid else {
            return
        }
        // ローマ字かな変換か、数字と記号の面 (そのまま入れる、英字でない字) で、入力中の文字列の終わりに打つときだけ
        // (Windows 版も、キャレットが終わりにないときは判定をやめる)
        let keyInput = inputStyle == .roman2kana || (inputStyle == .direct && !text.contains(where: \.isLetter))
        guard keyInput, composingText.isAtEndIndex, !text.isEmpty, !text.contains(where: \.isNewline) else {
            self.valid = false
            return
        }
        self.typed += Self.typedKeys(text)
    }

    /// ^ _ の上付き・下付き (x^2 → x²、H_2O → H₂O、10^{-3} → 10⁻³、a_n → aₙ。Windows 版の scripts.rs と同じ決まり)。
    /// 1 字を上付き・下付きとして入れたら true (呼び出し側は変換し直すだけ)。false ならふつうに入れる (上付き・下付きの途中なら終える)
    public mutating func scriptInput(_ key: String, composingText: inout ComposingText, textBefore: String?) -> Bool {
        let mapped = Self.typedKeys(key)
        guard mapped.unicodeScalars.count == 1, let scalar = mapped.unicodeScalars.first else {
            return false
        }
        if composingText.isEmpty {
            self.typed = ""
            self.typedOverridden = false
            self.valid = true
            self.englishActive = false
            self.lastCaseAlternates = []
            self.lastLanes = nil
            self.charBefore = textBefore?.last
            withOptionalCString(textBefore) { hw_english_begin($0, textBefore?.isEmpty ?? false) }
            hw_script_reset()
        } else if composingText != self.expected {
            self.valid = false
        }
        guard composingText.isAtEndIndex else {
            hw_script_reset()
            return false
        }
        let reading = composingText.convertTarget
        let typed: String? = self.valid ? self.typed : nil
        let encoded: String? = reading.withCString { readingPointer in
            withOptionalCString(typed) { typedPointer in
                guard let pointer = hw_script_input(scalar.value, readingPointer, typedPointer) else {
                    return nil
                }
                defer { hw_english_free(pointer) }
                return String(cString: pointer)
            }
        }
        guard let encoded, let tag = encoded.first else {
            return false
        }
        let body = String(encoded.dropFirst())
        switch tag {
        case "M":
            // 記号 (^ _) をそのまま入れる
            composingText.insertAtCursorPosition(body, inputStyle: .direct)
            self.typed += body
        case "R":
            // 直前の記号を消して上付き・下付きの字に。戻す英字があれば、記号の直前の かな もその英字に (a_n の あ → a)
            let parts = body.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
            let vowel = parts.first.map(String.init) ?? ""
            let text = parts.count > 1 ? String(parts[1]) : ""
            composingText.deleteBackwardFromCursorPosition(count: 1)
            if !vowel.isEmpty {
                composingText.deleteBackwardFromCursorPosition(count: 1)
                composingText.insertAtCursorPosition(vowel, inputStyle: .direct)
            }
            if !text.isEmpty {
                composingText.insertAtCursorPosition(text, inputStyle: .direct)
            }
            let marker = self.typed.popLast()
            if !vowel.isEmpty || (marker != "^" && marker != "_") {
                self.valid = false
            }
            self.typed += text
        case "I":
            composingText.insertAtCursorPosition(body, inputStyle: .direct)
            self.typed += body
        case "V":
            // 顔文字 (^o^): 上付きにした字を消して入れ直す
            composingText.deleteBackwardFromCursorPosition(count: 1)
            composingText.insertAtCursorPosition(body, inputStyle: .direct)
            _ = self.typed.popLast()
            self.typed += body
        default:
            // "0": 何も入れない ({ } の閉じ)
            break
        }
        self.lastLanes = nil
        self.expected = composingText
        return true
    }

    /// 字を入れたあとに呼ぶ。英字の語があれば、入力中の文字列を入れ直す
    public mutating func didInput(composingText: inout ComposingText) {
        defer { self.expected = composingText }
        guard self.valid else {
            return
        }
        let active = self.englishActive
        guard let plan = self.typedPlan(active: active, otherwise: { hw_english_plan($0, false, active) }) else {
            // 入れ直さない (英字の語が無い) ときは、もう一方の形も無い
            self.lastCaseAlternates = []
            return
        }
        self.apply(plan, to: &composingText)
    }

    /// BackSpace (count 字) の前に呼ぶ。英字が入っているときは、打った文字の列の最後の 1 単位を消して入れ直し、true を返す
    /// (呼び出し側はふつうの削除をしない)。false のときは呼び出し側がふつうに消し、didEdit を呼ぶ
    public mutating func deleteBackward(count: Int, composingText: inout ComposingText) -> Bool {
        if composingText != self.expected {
            self.valid = false
        }
        guard self.valid, count == 1, !composingText.isEmpty, composingText.isAtEndIndex else {
            self.valid = false
            return false
        }
        let active = self.englishActive
        let laneKeep = self.lanesOn ? self.typed.withCString { hw_lanes_backspace($0) } : -2
        let keep = laneKeep == -2 ? self.typed.withCString { hw_english_backspace($0, active) } : laneKeep
        guard keep >= 0, let kept = String(self.typed.utf8.prefix(keep)) else {
            self.valid = false
            return false
        }
        self.typed = kept
        // 消す前の列の候補を残さない
        self.lastLanes = nil
        guard active else {
            // 英字が無ければ、変換器がかなを 1 字消すのに任せる (打った文字の列は Rust が合わせた)
            return false
        }
        if let plan = self.typedPlan(active: true, otherwise: { hw_english_plan($0, false, true) }) {
            self.apply(plan, to: &composingText)
        } else {
            var rebuilt = ComposingText()
            rebuilt.insertAtCursorPosition(self.typed, inputStyle: .roman2kana)
            composingText = rebuilt
            self.englishActive = false
            self.lastCaseAlternates = []
        }
        self.expected = composingText
        return true
    }

    /// ほかの操作 (ふつうの削除など) のあとに、入力中の文字列を覚え直す
    public mutating func didEdit(composingText: ComposingText) {
        self.expected = composingText
    }

    /// 次候補 (Space)・確定 (Enter) で打ち終えるときに呼ぶ。打ち終えたときの区切りで入れ直したか、末尾の打ちかけの n を ん にしたら true。
    /// n は Windows 版と同じく、空白ではいつも ん、Enter では ん を n 1 つで打つ人だけ ん (nn と打つ人は見えているとおり n のまま)
    public mutating func finish(composingText: inout ComposingText, enter: Bool = false, closesTrailingN: Bool = true) -> Bool {
        let replanned = self.finishByPlan(composingText: &composingText)
        // 英字だけの入力 (確定して空白を入れる) の n は英字のまま。中国語・韓国語として見ている入力も替えない
        guard closesTrailingN, self.lanes == nil, !(enter && hw_english_types_nn()), !self.englishOnlyAtBoundary(composingText: composingText) else {
            return replanned
        }
        let inStep = composingText == self.expected
        guard Self.closeTrailingN(of: &composingText) else {
            return replanned
        }
        if inStep {
            self.expected = composingText
        }
        return true
    }

    /// 末尾の打ちかけの n (さいばn) を ん にする (さいばん)。替えたら true。英字のすぐ後ろの n と、英字に決まった語 (pen) の n は替えない。
    /// 要素の数は替えない (打った列と入力中の字の対応を保つ)
    @discardableResult
    public static func closeTrailingN(of composingText: inout ComposingText) -> Bool {
        guard composingText.isAtEndIndex, Self.pendingRomanTail(of: composingText) == "n",
              !(composingText.convertTarget.dropLast().last.map { $0.isASCII && $0.isLetter } ?? false) else {
            return false
        }
        composingText.deleteBackwardFromCursorPosition(count: 1)
        composingText.insertAtCursorPosition("ん", inputStyle: .direct)
        return true
    }

    private mutating func finishByPlan(composingText: inout ComposingText) -> Bool {
        guard self.valid, composingText == self.expected, !composingText.isEmpty, composingText.isAtEndIndex else {
            return false
        }
        let pendingLatin = composingText.convertTarget.last.map { $0.isASCII && $0.isLetter } ?? false
        let active = self.englishActive
        let lanesBefore = self.lastLanes
        guard let plan = self.typedPlan(finishing: true, active: active, otherwise: { hw_english_finish_plan($0, active, pendingLatin) }) else {
            // 入れ直さなくても、中国語・韓国語の候補が替わったら変換し直す
            return self.lastLanes != lanesBefore
        }
        let before = composingText
        self.apply(plan, to: &composingText)
        self.expected = composingText
        return composingText != before || self.lastLanes != lanesBefore
    }

    /// 入力中にふつうの空白キー (次候補キーを使わない設定。iPad の版の既定) を押したとき、確定の前に呼ぶ。
    /// 次候補キーの道 (finish → englishOnlyAtBoundary) と同じく、打ち終えたときの区切りで入れ直し (べってr → better・きょうはとだy → きょうはtoday)、
    /// 英字だけになったら true。true なら呼び出し側は英字のまま確定して didComplete に spaced: true を渡し、半角の空白を入れる
    /// (英語の文の続きと数える。Windows 版の Space と同じ)。false なら呼び出し側はふつうに確定して空白を入れる
    public mutating func finishForSpace(composingText: inout ComposingText, closesTrailingN: Bool = true) -> Bool {
        _ = self.finish(composingText: &composingText, closesTrailingN: closesTrailingN)
        return self.englishOnlyAtBoundary(composingText: composingText)
    }

    /// 候補を選んだ・確定したあとに呼ぶ。remaining は確定のあとに残った入力中の文字列、byUser は利用者の選びによる確定か
    /// (キーボードを閉じた・アプリが書き換えた・ライブ変換が頭の文節を確定したときは false。学習しない)。
    /// selectedCandidate は候補欄の候補を押して選んだか (Enter・空白の確定は false)。
    /// 「利用者が英字を選んだ」は Windows 版の latin_selected (selected_literal_latin) と同じく、候補を選んで、打った列と同じ英字 (大文字・小文字は問わない) にしたときだけ。
    /// 前は Enter・空白の確定もみな選んだ扱いにしていて、英字だけを空白で確定した 1 語で、Windows 版の 2 語分の強さで英語の文と数えていた
    public mutating func didComplete(text: String, remaining: ComposingText, byUser: Bool, spaced: Bool = false, selectedCandidate: Bool = false) {
        if remaining.isEmpty {
            let explicitLatin = byUser && selectedCandidate && self.valid && Self.isLatinText(text) && text.lowercased() == self.typed.lowercased()
            let typed: String? = self.valid ? self.typed : nil
            // ローマ字の打ち方の数えに使う、確定の前の入力中の字 (打ち間違いを直した列での確定では、字と打った列が合わないので渡さない)
            let reading: String? = self.valid && !self.typedOverridden ? self.expected?.convertTarget : nil
            let active = self.englishActive
            withOptionalCString(typed) { typedPointer in
                withOptionalCString(reading) { readingPointer in
                    text.withCString { hw_english_did_commit(typedPointer, $0, readingPointer, active, explicitLatin, byUser, spaced) }
                }
            }
            self.typedOverridden = false
            self.typed = ""
            self.valid = false
            self.englishActive = false
            self.lastCaseAlternates = []
            self.lastLanes = nil
            self.expected = remaining
        } else {
            // 頭の文節だけを確定した。残りの要素から、打った文字の列を作り直す
            self.resync(from: remaining)
        }
    }

    /// 隣のキーの打ち間違いの候補 (打った列の 1 字を隣のキーに替えた列) を選んで確定するとき、確定の前に呼ぶ。
    /// 打った列を替えた列にして、確定の知らせ (学習・英語の文の続き) を直した列で渡す
    public mutating func overrideTyped(_ typed: String) {
        guard self.valid else {
            return
        }
        self.typed = typed
        self.typedOverridden = true
    }

    /// 確定を取り消して入力中に戻すときに入れ直す字 (打ったキーの列。使えなければ fallback = 入力中の字)
    public func restoreText(fallback: String) -> String {
        self.valid && !self.typed.isEmpty ? self.typed : fallback
    }

    /// 空白 (次候補) を押したとき、変換に回さず確定して半角の空白を入れるか (英字だけを打っている。Windows 版の english_only_at_boundary)
    public func englishOnlyAtBoundary(composingText: ComposingText) -> Bool {
        guard !composingText.isEmpty, composingText.isAtEndIndex else {
            return false
        }
        // 韓国語・中国語が 1 番の候補なら、空白は候補を選ぶ
        if let lanes = self.lanes, lanes.place == 0, !lanes.items.isEmpty {
            return false
        }
        let typed: String? = self.valid ? self.typed : nil
        return composingText.convertTarget.withCString { readingPointer in
            withOptionalCString(typed) { hw_english_only_at_boundary(readingPointer, $0) }
        }
    }

    /// 英字になった所を、ローマ字として読んだ「かな」「カタカナ」の候補を、英字のままの候補の次に入れる (Windows 版の無変換・F6・F7 の代わり)。
    /// 打ち分けでそのまま入れた英字があり、打った列がローマ字として最後まで読めるときだけ (the → てぇ・テェ)
    public func insertKanaAlternatives(_ candidates: inout [Candidate], composingText: ComposingText) {
        guard self.valid, !self.typed.isEmpty, composingText.input.contains(where: { element in
            guard element.inputStyle == .direct, case let .character(c) = element.piece else {
                return false
            }
            return c.isASCII && c.isLetter
        }) else {
            return
        }
        let hiragana: String? = self.typed.withCString { pointer in
            guard let kana = hw_english_kana_form(pointer) else {
                return nil
            }
            defer { hw_english_free(kana) }
            return String(cString: kana)
        }
        guard let hiragana, !hiragana.isEmpty else {
            return
        }
        let katakana = HaniWordCandidates.katakana(hiragana)
        let literalIndex = candidates.firstIndex { $0.text == composingText.convertTarget } ?? 0
        var position = min(literalIndex + 1, candidates.count)
        for text in [hiragana, katakana] where !candidates.contains(where: { $0.text == text }) {
            let candidate = Candidate(
                text: text,
                value: -18,
                composingCount: .inputCount(composingText.input.count),
                lastMid: MIDData.一般.mid,
                data: [DicdataElement(word: text, ruby: katakana, cid: CIDData.固有名詞.cid, mid: MIDData.一般.mid, value: -18)]
            )
            candidates.insert(candidate, at: position)
            position += 1
        }
    }

    /// 頭だけ確定したあと、残った要素 (ローマ字かな変換か、そのまま入れた字だけ) を打った文字の列とみなす
    private mutating func resync(from remaining: ComposingText) {
        defer { self.expected = remaining }
        guard self.valid else {
            return
        }
        var typed = ""
        var english = false
        for element in remaining.input {
            guard case let .character(c) = element.piece,
                  element.inputStyle == .roman2kana || element.inputStyle == .direct,
                  c != " ", !c.isNewline else {
                self.valid = false
                return
            }
            if self.lanesOn && c.isLetter && !c.isASCII {
                // ハングル・漢字になった所が残った: 打ったキーには戻せない
                self.valid = false
                return
            }
            if element.inputStyle == .direct && c.isASCII && c.isLetter {
                english = true
            }
            typed.append(c)
        }
        self.typed = typed
        self.englishActive = english
        self.lastLanes = nil
        if self.lanesOn {
            // 残った列を、初めから打った物として見る (入力中の文字列は次の打鍵で入れ直す)
            hw_lanes_set(self.laneLanguages.korean, self.laneLanguages.chinese)
            self.lastLanes = HaniWordLanes.plan(typed, finishing: false, englishActive: english)?.lanes
        }
    }

    /// 韓国語・中国語の候補を一覧に入れる
    public func insertLaneCandidates(_ candidates: inout [Candidate], composingText: ComposingText) {
        guard let lanes = self.lanes, composingText == self.expected else {
            return
        }
        lanes.insert(into: &candidates, typed: self.typed, composingText: composingText)
    }

    private mutating func apply(_ plan: Plan, to composingText: inout ComposingText) {
        var rebuilt = ComposingText()
        for piece in plan.pieces {
            switch piece {
            case let .direct(text):
                rebuilt.insertAtCursorPosition(text, inputStyle: .direct)
            case let .roman(text):
                rebuilt.insertAtCursorPosition(text, inputStyle: .roman2kana)
            }
        }
        composingText = rebuilt
        self.englishActive = plan.english
        self.lastCaseAlternates = plan.caseAlternates
    }

    /// 打ち間違いの候補の替えた列を、打つたびの組み立て方と同じ形で入れた入力 (英字に決まった所は英字の要素のまま)。英字の語が無ければ nil。
    /// 入力を始めたときの文脈 (左の字) は今の入力のものをそのまま使う (Rust の側の文脈を替えない)
    public static func composingThroughPlan(_ keys: String, englishActive: Bool) -> ComposingText? {
        guard let plan = Self.plan(keys, englishActive: englishActive), plan.english else {
            return nil
        }
        var rebuilt = ComposingText()
        for piece in plan.pieces {
            switch piece {
            case let .direct(text):
                rebuilt.insertAtCursorPosition(text, inputStyle: .direct)
            case let .roman(text):
                rebuilt.insertAtCursorPosition(text, inputStyle: .roman2kana)
            }
        }
        return rebuilt
    }

    /// 打った列 keys の組み立て方 (入力を始めたときの文脈は今の入力のもの)
    static func plan(_ keys: String, englishActive: Bool) -> Plan? {
        keys.withCString { Self.decode(hw_english_plan($0, false, englishActive)) }
    }

    /// Rust が返した組み立て方 ("english=0|1" の行と、"D"・"R" で始まる行) を読む。返した文字列はここで放す
    static func decode(_ pointer: UnsafeMutablePointer<CChar>?) -> Plan? {
        guard let pointer else {
            return nil
        }
        defer { hw_english_free(pointer) }
        return Self.decode(String(cString: pointer))
    }

    static func decode(_ text: String) -> Plan? {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard let head = lines.first, head.hasPrefix("english=") else {
            return nil
        }
        var pieces: [Piece] = []
        var alternates: [CaseAlternate] = []
        for line in lines.dropFirst() {
            guard let tag = line.first else {
                continue
            }
            let body = String(line.dropFirst())
            switch tag {
            case "D":
                pieces.append(.direct(body))
            case "R":
                pieces.append(.roman(body))
            case "C":
                // 大文字小文字のもう一方の形 (入れた形 + タブ + もう一方の形)
                let parts = body.split(separator: "\t", omittingEmptySubsequences: false)
                if parts.count == 2 {
                    alternates.append(CaseAlternate(shown: String(parts[0]), other: String(parts[1])))
                }
            default:
                return nil
            }
        }
        return Plan(english: head == "english=1", pieces: pieces, caseAlternates: alternates)
    }

    /// 英字 (と ASCII の記号) だけの字か (Windows 版の latin_commit_text)
    static func isLatinText(_ text: String) -> Bool {
        let latinLetter: (Character) -> Bool = { c in
            c.isLetter && (c.isASCII || c.unicodeScalars.allSatisfy { scalar in (0x00C0...0x024F).contains(scalar.value) })
        }
        let printableASCII: (Character) -> Bool = { c in
            guard let value = c.asciiValue else {
                return false
            }
            return value >= 0x20 && value != 0x7F
        }
        return !text.isEmpty
            && text.allSatisfy { c in printableASCII(c) || latinLetter(c) }
            && text.contains(where: latinLetter)
    }
}

private func withOptionalCString<R>(_ string: String?, _ body: (UnsafePointer<CChar>?) -> R) -> R {
    if let string {
        return string.withCString { body($0) }
    } else {
        return body(nil)
    }
}
