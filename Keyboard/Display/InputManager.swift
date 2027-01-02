//
//  InputManager.swift
//  Keyboard
//
//  Created by ensan on 2022/12/30.
//  Copyright © 2022 ensan. All rights reserved.
//

import AzooKeyUtils
import CoreText
import CustardKit
import FoundationModels
import HaniWordDomains
import os
import HaniWordAltInput
import HaniWordAltInputCore
import HaniWordEnglish
import HaniWordLearning
import KanaKanjiConverterModuleWithDefaultDictionary
import KeyboardExtensionUtils
import KeyboardViews
import OrderedCollections
import SwiftUtils
import UIKit

final class InputManager {
    // 入力中の文字列を管理する構造体
    private(set) var composingText = ComposingText()
    // 表示される文字列を管理するクラス
    private(set) var displayedTextManager: DisplayedTextManager
    // TODO: displayedTextManagerとliveConversionManagerを何らかの形で統合したい
    // ライブ変換を管理するクラス
    var liveConversionManager: LiveConversionManager
    // (ゼロクエリの)予測変換を管理するクラス
    var predictionManager = PredictionManager()
    // セレクトされているか否か、現在入力中の文字全体がセレクトされているかどうかである。
    // TODO: isSelectedはdisplayedTextManagerが持っているべき
    var isSelected = false
    /// かな漢字変換を受け持つ変換器。
    /// HaniWord: AI の清書は別の糸で走る (converterWork)。変換器は同時に使えないので、終わりを待ってから渡す
    @MainActor private var kanaKanjiConverter: KanaKanjiConverter {
        self.converterWork.wait()
        return self.converterStorage
    }
    /// 変換器の実体。kanaKanjiConverter を通して使う
    @MainActor private lazy var converterStorage = KanaKanjiConverter.withDefaultDictionary()
    /// HaniWord: 手が止まったあとの AI の清書を、画面と別の糸で走らせる係
    @MainActor private let converterWork = HaniWordConverterWork()
    /// HaniWord: 候補の列を指で送っているか (その間は一覧を替えない)。画面と同じ物を setCandidateScroll で渡す
    @MainActor private var candidateScroll = HaniWordCandidateScroll()
    /// HaniWord: 英字の打ち分け (ローマ字で打っている途中の英単語を英字のまま入れる。判定は Windows 版と同じ Rust)
    private var autoEnglish = HaniWordAutoEnglish()
    /// HaniWord: キーボードを閉じるときの確定 (利用者の選びではないので、英字の打ち分けの学習をしない)
    private var autoEnglishClosing = false
    /// HaniWord: 英字だけを打って空白で確定するとき (英語の文の続きを数えるのに、空白つきの確定と知らせる)
    private var autoEnglishSpacedCommit = false
    /// HaniWord: 直前の確定 (確定した字, 取り消したときに入れ直す字)。KeyboardActionManager が「取り消す」に使う
    private(set) var lastCommitUndo: (committed: String, restore: String)?
    /// HaniWord: ライブ変換の段取り (Windows 版と同じ。打つあいだは辞書だけ、手が止まって 200ms で AI が清書、6 字までは辞書のまま、
    /// 清書した前のほうは戻さない)。false で azooKey のもとの動き (打つたびに AI)。試験で比べるためのもの
    nonisolated(unsafe) static var stagesLiveConversion = true
    /// HaniWord: 手が止まったあとの清書を別の糸で走らせる。false で前の形 (画面の糸)。試験で比べるためのもの
    nonisolated(unsafe) static var refinesInBackground = true
    /// 手が止まったら清書する予約
    private var liveRefineTask: Task<Void, Never>?
    /// AI で変換した読み (同じ読みのあいだは、次候補でもう一度 AI に問い合わせない)
    private var aiConvertedReading: String?
    /// 清書した前のほう (最後の文節を除く)
    private var refinedFront: HaniWordLiveStaging.RefinedFront?
    /// HaniWord: 入力を始めたときの左右の文脈 (語の途中に短い読みを差し込んだときの辞書だけの変換と、同音の字の選び直しに使う。下線を置く前に読む)
    private var insertionContext: (left: String, right: String)?
    /// 打つあいだの辞書だけの候補 (短い入力の次候補で、AI の変換を 2 番目に混ぜる元)
    private var draftResults: [Candidate] = []
    /// HaniWord: 隣のキーの打ち間違いの候補。打鍵ごとの触れた位置 (autoEnglish.typed と同じ並び)、縦か横か
    private var typoTouches: [HaniWordTouchPoint?] = []
    /// 打鍵ごとの時刻 (字のキーを離した時刻。typoTouches と同じ並び。端末の中だけで使う)
    private var typoTimes: [Date?] = []
    private var typoLandscape = false
    private var typoTask: Task<Void, Never>?
    /// 打ち間違いが 2 つある形を比べる仕事 (1 回の変換ごとに打鍵へ譲る)
    private var typoTwoTask: Task<Void, Never>?
    /// 打ち間違いの候補を混ぜる前の一覧 (1 か所の直しを 2 か所の直しに替えるときに、前の直しを残さない)
    private var typoPlainResults: [Candidate] = []
    /// 今の入力で混ぜた打ち間違いの候補 (作った打った列・選び・候補欄に出した候補)
    private var typoChoice: (typed: String, choice: HaniWordTypoChoice, candidate: Candidate)?
    /// 打ち間違いの候補を調べた打った列 (同じ列では調べ直さない)
    private var typoCheckedTyped: String?
    /// HaniWord: (A) キーボードが自分で確定した最後の候補の表記と最後の語の右の品詞 (学習がオンのときだけ。メモリに 1 つ。HaniWordLeftPos)
    private var lastCommittedLeft: (text: String, rcid: Int)?
    /// HaniWord: (B) 左の終わりのひらがなの並び・、， → その右の品詞 (512 まで、メモリだけ)
    private var leftTailRcidMemo: [String: Int?] = [:]
    /// HaniWord: 左の語の品詞からつなぐかの決めの覚え (始点・左の文脈の終わり 16 字・文頭からの最初の語 → 左からの結果を使うか。256 まで、メモリだけ)
    private var leftWordDecisionMemo: [String: Bool] = [:]
    /// HaniWord: 最後の打ち間違いの調べが、手が止まったときに打ちかけの所の替え方を外して調べた物か (次候補のときは外さずに調べ直す)
    private var typoCheckLimited = false
    /// 読みの自然さの調べ (searchByReading) の途中か。途中で次候補を押したら、次候補の側で調べ直す
    private var typoReadingPending = false
    /// 候補欄に今出している一覧 (打ち間違いの候補を混ぜる元)
    private var shownResults: [Candidate] = []
    /// 一覧の 1 番目に、入力欄の字に合わせて足した字 (最後の 1 字の語をひらがなにした形)。足していなければ nil
    private var softenedFirst: String?
    /// 利用者の打鍵への合わせ: 確定したがまだ消されていない打鍵 (次の入力が始まったら足す)
    private var pendingAdaptation: [(key: Character, touch: HaniWordTouchPoint, landscape: Bool)] = []
    /// 同じく、確定した打鍵の間の時間 (ms, 左右の手をまたぐか)
    private var pendingIntervals: [(milliseconds: Int, crossHands: Bool)] = []
    private var touchAdaptationStore: HaniWordTouchAdaptation?
    private var touchAdaptationUnsaved = 0
    /// 候補欄で「直」の印を付ける候補 (打ち間違いの候補)
    nonisolated(unsafe) static var typoMarkedCandidates: [Candidate] = []
    /// そのうち、自信が強いので候補の 1 番目に出している物
    nonisolated(unsafe) static var typoLeadingCandidate: Candidate?
    /// 1 番目に出した直しで確定した打った列 (確定を取り消して入力中に戻したら、その列では 1 番目にしない)
    private var committedLeadingTyped: String?
    /// 直しを 1 番目に出したが、打ったとおりの字などを選ばれた打った列 (この IME の間は、もう 1 番目にしない。メモリだけ)
    private var keptTyped: Set<String> = []
    /// 候補欄で「読」の印と「もしかして: 正しい読み」の注記を付ける候補 (読み間違いの本来の形)。読み (カタカナ) と、表記 → 注記
    nonisolated(unsafe) static var misreadingNotes: (ruby: String, notes: [String: String]) = ("", [:])
    /// HaniWord: 1 段目の左のキーで選ぶ入力の道 (中身は HaniWordAltInput。中身の無い組み立てでは作る物が無い)
    private var altInputHandler: (any AltInputHandler)?
    private var altInputMade = false
    /// OS のユーザ辞書・連絡先の語 (入力の道に渡す)
    private var altInputDynamicWords: [DicdataElement] = []
    /// HaniWord: 変換器に渡した分野辞書の名前 (本体アプリの設定の「分野辞書」から作ったもの。替わったときだけ渡し直す)
    private var appliedDomainIdentifiers: [String]?
    /// HaniWord: 送り仮名の本則の形の、辞書の語の引き (読み・表記・左右の品詞 → 語。変換の間は覚えておく)
    private var okuriganaMemo: [String: DicdataElement?] = [:]
    /// HaniWord: 同音の字の選び直しで引いた、読み・表記 → 辞書の語
    private var collocMemo: [String: DicdataElement?] = [:]
    /// HaniWord: 同音語の全文で引いた読みごとの同音語 (入力を終えるまで覚える。手が止まるたびの AI の清書で同じ読みを引き直さない)
    private var homophoneMemo: [String: [[DicdataElement]]] = [:]
    /// HaniWord: 辞書だけの変換で左の語の品詞からつないだ結果を採ったときの、その始まりの品詞 (文頭からの結果を採ったら nil。辞書に無い語の救いの左に使う)
    private var leftWordStartUsed: Int?
    /// HaniWord: 辞書に無い語の救いで出した候補の表記 (確定しても学習に書かない)
    private var rescuedCandidateTexts: Set<String> = []
    /// HaniWord: 読み (カタカナ) が、左右とも数接続でない接頭詞の辞書の語にあるかの覚え
    private var prefixReadingMemo: [String: Bool] = [:]
    /// HaniWord: 今の一覧に同音語の全文として入れた候補の表記 (大文字小文字のもう一方の形をそのすぐ後ろに置くため)
    private var homophoneAddedTexts: Set<String> = []
    /// HaniWord: キーボードで打って出せる記号の字 (iPad の日本語のキーのスライドの記号と、ローマ字の表の z で始まる規則の記号。表から機械的に作る)
    static let typableSymbolCharacters: Set<Character> = Set((Custard.haniwordPadSlideSymbols + HaniWordRomanSymbols.zPrefixedOutputs).flatMap { Array($0) })
    /// HaniWord: 同音の語の組み合わせの表 (キーボードを出したときに裏で写像して読む。読み終わるまでは選び直さない)
    static let collocLoader = HaniWordColloc.Loader(url: HaniWordColloc.tableURL)

    enum ConversionStage {
        /// 打ったとき (段取りがオンなら辞書だけ)
        case draft
        /// 手が止まったとき・次候補のとき (AI)
        case refine
    }

    /// HaniWord: 段取りの状態を消す (入力を始め直す・確定する)
    @MainActor private func resetLiveStaging() {
        self.converterWork.cancel()
        self.liveRefineTask?.cancel()
        self.liveRefineTask = nil
        self.aiConvertedReading = nil
        self.refinedFront = nil
        self.draftResults = []
    }

    init() {
        @KeyboardSetting(.liveConversion) var liveConversion
        @KeyboardSetting(.markedTextSetting) var markedTextSetting
        HaniWordAutoEnglish.prepare()
        // HaniWord: 同音の語の組み合わせの表を裏で読み始める
        _ = Self.collocLoader
        // HaniWord: 学習の守り (Windows 版の変換サーバーの learn_guard と同じ)。表は裏で読む
        HaniWordLearningGuard.install()

        self.displayedTextManager = DisplayedTextManager(isLiveConversionEnabled: liveConversion, isMarkedTextEnabled: markedTextSetting != .disabled)
        self.liveConversionManager = LiveConversionManager(enabled: liveConversion)
    }
    // キーボードの言語
    private var keyboardLanguage: KeyboardLanguage = .ja_JP
    /// HaniWord: 今の文字入力の言語 (記録のため)
    var currentKeyboardLanguage: KeyboardLanguage {
        self.keyboardLanguage
    }

    /// HaniWord: 文字入力の言語を合わせる (違うときだけ。変換器の言語も替える)
    @MainActor func syncKeyboardLanguage(_ value: KeyboardLanguage) {
        guard self.keyboardLanguage != value else {
            return
        }
        self.setKeyboardLanguage(value)
    }

    @MainActor func setKeyboardLanguage(_ value: KeyboardLanguage) {
        self.keyboardLanguage = value
        self.kanaKanjiConverter.setKeyboardLanguage(value)
    }

    // 再変換機能の提供のために用いる辞書
    private var rubyLog: OrderedDictionary<String, String> = [:]

    // 変換結果の通知用関数
    private var updateResult: (((inout ResultModel) -> Void) -> Void)?

    private var liveConversionEnabled: Bool {
        liveConversionManager.enabled && !self.isSelected
    }

    func getEnterKeyState() -> RoughEnterKeyState {
        if !self.isSelected && !self.composingText.isEmpty {
            return .complete
        } else {
            return .return
        }
    }

    @MainActor func getSurroundingText() -> (leftText: String, center: String, rightText: String) {
        let left = adjustLeftString(self.displayedTextManager.documentContextBeforeInput(ignoreComposition: true) ?? "")
        let center = self.displayedTextManager.selectedText ?? ""
        let right = self.displayedTextManager.documentContextAfterInput ?? ""

        return (left, center, right)
    }

    func getTextChangedCount() -> Int {
        self.displayedTextManager.getTextChangedCount()
    }

    func getComposingText() -> ComposingText {
        self.composingText
    }

    func getCandidate(for forms: [CharacterForm]) -> Candidate {
        var text = self.composingText.convertTarget
        for form in forms {
            switch form {
            case .hiragana:
                text = text.toHiragana()
            case .katakana:
                text = text.toKatakana()
            case .halfwidthKatakana:
                text = text.toKatakana().applyingTransform(.fullwidthToHalfwidth, reverse: false)!
            case .uppercase:
                text = text.uppercased()
            case .lowercase:
                text = text.lowercased()
            }
        }
        return .init(text: text, value: 0, composingCount: .surfaceCount(self.composingText.convertTargetCursorPosition), lastMid: MIDData.一般.mid, data: [])
    }

    private static let memoryDirectoryURL = (try? FileManager.default.url(for: .libraryDirectory, in: .userDomainMask, appropriateFor: nil, create: false)) ?? sharedContainerURL
    private static let sharedContainerURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: SharedStore.appGroupKey)!
    /// HaniWord: zenz の重みの置き場 (試験ではアプリの中のキーボードの部品を指す)
    nonisolated(unsafe) static var zenzDirectoryURL = Bundle.main.bundleURL
    static var zenzSmallWeightURL: URL {
        Self.zenzDirectoryURL.appendingPathComponent("zenz-v3.2-small-gguf/ggml-model-Q5_K_M.gguf", isDirectory: false)
    }
    private static var zenzXsmallWeightURL: URL {
        Self.zenzDirectoryURL.appendingPathComponent("zenz-v3.2-xsmall-gguf/ggml-model-Q5_K_M.gguf", isDirectory: false)
    }

    /// HaniWord: キーボードを出したときに、AI の変換がオンなら zenz の重みを裏のスレッドで読み始める (Windows 版の zenz_preload と同じ考え)。
    /// 前は最初の AI の変換 (手が止まって読みが 7 字以上・次候補) で初めて読んでいたので、短い文をすぐ確定する打ち方では一度も読まれず、「AI」の印も出なかった
    @MainActor func preloadZenzIfEnabled() {
        @KeyboardSetting(.zenzaiEnable) var zenzaiOn
        // HaniWord: AI の計算に ZenzInfer を使うか (設定の「試し」)。読み込みの前に決める
        @KeyboardSetting(.haniwordZenzInfer) var zenzInferOn
        HaniWordZenzInferSwitch.isEnabled = zenzInferOn && HaniWordZenzInferSwitch.isAvailable
        HaniWordAIStatus.shared.preload(
            zenzaiEnabled: zenzaiOn,
            weight: Self.currentZenzWeightURL(),
            load: { url in KanaKanjiConverter.preloadZenz(modelURL: url) }
        )
    }

    /// HaniWord: 設定の重み (AI の精度の設定で small か xsmall)
    @MainActor private static func currentZenzWeightURL() -> URL {
        @KeyboardSetting(.zenzaiEffort) var effort
        return effort == .low ? Self.zenzXsmallWeightURL : Self.zenzSmallWeightURL
    }

    /// HaniWord: AI の変換を今使えるか (設定がオンで、重みを裏で読んでいる最中でも、読めなかったあとでもない)
    @MainActor private func zenzaiUsable() -> Bool {
        @KeyboardSetting(.zenzaiEnable) var zenzaiOn
        return zenzaiOn && HaniWordAIStatus.shared.aiUsable(weight: Self.currentZenzWeightURL())
    }

    /// HaniWord: 分野辞書 (専門語の辞書) の設定を変換器に渡す。入っている分野は既定でオンで、設定でオフにした分野だけ外す (Windows 版と同じ)。
    /// 変換のたびに設定を読み、替わったときだけ変換器が持ち物を捨てて読み直す (本体アプリで替えた設定は次の変換から効く)
    /// いつも読む追加辞書 (活用形・成句・語・名前など。オフにできない) と、設定で選んだ方言・ネットスラングの辞書も同じく渡す (Windows 版の setup_domain_dictionaries と同じ並びと印)
    @MainActor private func applyDomainDictionarySetting() {
        @KeyboardSetting(.haniwordDomainsOff) var domainsOff
        @KeyboardSetting(.haniwordDialects) var dialects
        @KeyboardSetting(.haniwordInternetSlang) var internetSlang
        let identifiers = HaniWordDomainDictionaries.allIdentifiers(off: domainsOff, dialects: dialects, internetSlang: internetSlang)
        guard identifiers != self.appliedDomainIdentifiers else {
            return
        }
        self.appliedDomainIdentifiers = identifiers
        // 本体の辞書の崩れた読みの語 (査/マルサ) を変換に出さない表 (Windows 版の reading_suppress.tsv)。表は変わらないので、同じ値なら変換器は何もしない
        self.kanaKanjiConverter.updateSuppressedReadings(HaniWordDomainDictionaries.suppressedReadings)
        // 本体の辞書にある語の値の上書き (くつわ → 轡。Windows 版の value_adjustments.tsv の、読みの直しの行)
        self.kanaKanjiConverter.updateValueOverrides(HaniWordDomainDictionaries.valueOverrides)
        self.kanaKanjiConverter.updateDomainDictionaries(
            directoryURL: HaniWordDomainDictionaries.directoryURL,
            identifiers: identifiers,
            readingCorrectionIdentifiers: HaniWordDomainDictionaries.readingCorrectionIdentifiers(),
            rareSpellingIdentifiers: HaniWordDomainDictionaries.rareSpellingIdentifiers()
        )
        // 分野辞書の語は、打った読みがその語の読みの 7 割以上のときだけ予測 (読みの続きを補う候補) に出す (読みがちょうど合う変換には今までどおり出る)
        self.kanaKanjiConverter.updateDomainPredictionRestriction(domains: HaniWordDomainDictionaries.predictionRestrictedIdentifiers,
                                                                  minimumRatio: HaniWordDomainDictionaries.predictionMinimumRatio)
    }

    @MainActor private func getConvertRequestOptions(inputStylePreference: InputStyle? = nil, useZenzai: Bool = true) -> ConvertRequestOptions {
        // HaniWord: 学習を消したら、1 段目の左のキーで選ぶ入力の道が覚えた物も消す
        let shouldResetMemory = MemoryResetCondition.shouldReset()
        if shouldResetMemory {
            self.altInputHandler?.forgetLearned()
        }
        self.applyDomainDictionarySetting()
        let requireJapanesePrediction: Bool
        let requireEnglishPrediction: Bool
        switch (isSelected, inputStylePreference ?? .direct) {
        case (true, _):
            requireJapanesePrediction = false
            requireEnglishPrediction = false
        case (false, .direct):
            requireJapanesePrediction = true
            requireEnglishPrediction = true
        case (false, .roman2kana):
            requireJapanesePrediction = keyboardLanguage == .ja_JP
            requireEnglishPrediction = keyboardLanguage == .en_US
        case (false, .mapped):
            requireJapanesePrediction = keyboardLanguage == .ja_JP
            requireEnglishPrediction = false
        }
        @KeyboardSetting(.englishCandidate) var englishCandidateInRoman2KanaInput
        @KeyboardSetting(.learningType) var learningType

        // HaniWord: 装飾英字 (太字・斜体などの飾り文字) の候補は出さない (上流の設定「装飾英字変換」は外した)
        let providers: [any SpecialCandidateProvider] = [.calendar, .commaSeparatedNumber, .emailAddress, .timeExpression, .unicode, .version]

        let zenzaiMode: ConvertRequestOptions.ZenzaiMode
        // HaniWord: 重みを裏で読んでいる間・読めなかったあとは AI を使わない (zenzaiUsable)
        if self.zenzaiUsable() && useZenzai {
            @KeyboardSetting(.zenzaiEffort) var effort
            let (inferenceLimit, weightURL): (Int, URL) = switch effort {
            case .high: (3, Self.zenzSmallWeightURL)
            case .medium: (1, Self.zenzSmallWeightURL)
            case .low: (2, Self.zenzXsmallWeightURL)
            }
            zenzaiMode = .on(
                weight: weightURL,
                inferenceLimit: inferenceLimit,
                personalizationMode: nil,
                versionDependentMode: .v3(.init(leftSideContext: self.getSurroundingText().leftText, maxLeftSideContextLength: 20))
            )
        } else {
            zenzaiMode = .off
        }

        return ConvertRequestOptions(
            N_best: 10,
            requireJapanesePrediction: .autoMix,
            requireEnglishPrediction: .autoMix,
            keyboardLanguage: keyboardLanguage,
            // KeyboardSettingsを注入
            englishCandidateInRoman2KanaInput: englishCandidateInRoman2KanaInput,
            fullWidthRomanCandidate: true,
            halfWidthKanaCandidate: true,
            learningType: learningType,
            maxMemoryCount: 65536,
            shouldResetMemory: shouldResetMemory,
            memoryDirectoryURL: Self.memoryDirectoryURL,
            sharedContainerURL: Self.sharedContainerURL,
            textReplacer: self.textReplacer,
            specialCandidateProviders: providers,
            zenzaiMode: zenzaiMode,
            metadata: .init(versionString: "azooKey version " + (SharedStore.currentAppVersion?.description ?? "Unknown")))
    }

    @MainActor private func getConvertRequestOptionsForPrediction() -> (ConvertRequestOptions, denylist: Set<String>) {
        // 絵文字変換が無効になっている場合、予測変換からも絵文字を抜く
        var options = getConvertRequestOptions()
        @KeyboardSetting(.additionalSystemDictionarySetting) var additionalSystemDictionarySetting
        if additionalSystemDictionarySetting.systemDictionarySettings[.emoji]?.enabled == false {
            options.textReplacer = .empty
        }
        return (options, additionalSystemDictionarySetting.systemDictionarySettings[.emoji]?.denylist ?? [])
    }

    private func updateLog(candidate: Candidate) {
        for data in candidate.data {
            // 「感謝する: カンシャスル」→を「感謝: カンシャ」に置き換える
            var word = data.word.toHiragana()
            var ruby = data.ruby.toHiragana()

            // wordのlastがrubyのlastである時、この文字は仮名なので
            while !word.isEmpty && word.last == ruby.last {
                word.removeLast()
                ruby.removeLast()
            }
            while !word.isEmpty && word.first == ruby.first {
                word.removeFirst()
                ruby.removeFirst()
            }
            if word.isEmpty {
                continue
            }
            // 一度消してから入れる(reorder)
            rubyLog.removeValue(forKey: word)
            rubyLog[word] = ruby
        }
        while rubyLog.count > 100 {  // 最大100個までログを取る
            rubyLog.removeFirst()
        }
        debug("rubyLog", rubyLog)
    }

    /// ルビ(ひらがな)を返す
    private func getRubyIfPossible(text: String) -> String? {
        // TODO: もう少しやりようがありそう、例えばログを見てひたすら置換し、最後にkanaだったらヨシ、とか？
        // ユーザがテキストを選択した場合、というやや強い条件が入っているので、パフォーマンスをあまり気にしなくても大丈夫
        // 長い文章を再変換しない、みたいな仮定も入れられる
        if let ruby = rubyLog[text] {
            return ruby.toHiragana()
        }
        // 長い文章は諦めてもらう
        if text.count > 20 {
            return nil
        }
        // {hiragana}*{known word}のパターンを救う
        do {
            for (word, ruby) in rubyLog where text.hasSuffix(word) {
                if text.dropLast(word.count).isKana {
                    return (text.dropLast(word.count) + ruby).toHiragana()
                }
            }
        }
        // {known word}{hiragana}*のパターンを救う
        do {
            for (word, ruby) in rubyLog where text.hasPrefix(word) {
                if text.dropFirst(word.count).isKana {
                    return (ruby + text.dropFirst(word.count)).toHiragana()
                }
            }
        }
        return nil
    }
    /// 置換機
    private var textReplacer = TextReplacer(emojiDataProvider: {
        // 読み込むファイルはバージョンごとに変更する必要がある
        if #available(iOS 26.4, *) {
            Bundle.main.bundleURL.appendingPathComponent("emoji_all_E17.0.txt", isDirectory: false)
        } else if #available(iOS 18.4, *) {
            Bundle.main.bundleURL.appendingPathComponent("emoji_all_E16.0.txt", isDirectory: false)
        } else {
            // in this case, always satisfies #available(iOS 17.4, *)
            Bundle.main.bundleURL.appendingPathComponent("emoji_all_E15.1.txt", isDirectory: false)
        }
    })

    func setTextDocumentProxy(_ proxy: AnyTextDocumentProxy) {
        self.displayedTextManager.setTextDocumentProxy(proxy)
    }

    func setUpdateResult(_ updateResult: (((inout ResultModel) -> Void) -> Void)?) {
        self.updateResult = updateResult
    }

    @MainActor
    func consumeExpectedEdit(beforeLeft: String, beforeCenter: String, beforeRight: String, afterLeft: String, afterCenter: String, afterRight: String) -> ExpectedEditTracker.Consumption {
        let before = ObservedTextState(left: beforeLeft, center: beforeCenter, right: beforeRight)
        let after = ObservedTextState(left: afterLeft, center: afterCenter, right: afterRight)
        return self.displayedTextManager.consumeExpectedEdit(before: before, after: after)
    }

    /// 結果の更新
    func updateTextReplacementCandidates(left: String, center: String, right: String, target: [ConverterBehaviorSemantics.ReplacementTarget]) {
        let results = self.textReplacer.getReplacementCandidate(left: left, center: center, right: right, target: target)
        if let updateResult {
            updateResult {
                $0.setResults(results)
            }
        }
    }

    /// 検索結果の更新
    func getSearchResult(query: String, target: [ConverterBehaviorSemantics.ReplacementTarget]) -> [any ResultViewItemData] {
        // HaniWord: 検索欄の字に加えて入力中の読み (ライブ変換で漢字になっていても引ける) でも引き、打ちかけの語も前方一致で出す
        let results = self.textReplacer.getHaniWordSearchResult(queries: [query, self.composingText.convertTarget], target: target)
        return results
    }

    /// 絵文字候補のクリーニング
    @MainActor func cleaningEmojiPredictionCandidates(candidates: consuming [PostCompositionPredictionCandidate], denylist: Set<String>) -> [PostCompositionPredictionCandidate] {
        candidates.filter {
            // variation selectorを外す
            let normalized = String($0.text.unicodeScalars.filter { $0.value != 0xFE0F })
            // 1文字でもdenylistに含まれるものがあったらエラー
            return normalized.allSatisfy({!denylist.contains(String($0))})
        }

    }

    /// 確定直後に呼ぶ
    @MainActor func updatePostCompositionPredictionCandidates(candidate: Candidate) {
        let (options, denylist) = getConvertRequestOptionsForPrediction()
        var results = self.kanaKanjiConverter.requestPostCompositionPredictionCandidates(leftSideCandidate: candidate, options: options)
        results = self.cleaningEmojiPredictionCandidates(candidates: results, denylist: denylist)
        predictionManager.updateAfterComplete(candidate: candidate, textChangedCount: self.displayedTextManager.getTextChangedCount())
        if let updateResult {
            updateResult {
                $0.setPredictionResults(results)
            }
        }
    }

    /// 予測変換を選んだ後に呼ぶ
    @MainActor func postCompositionPredictionCandidateSelected(candidate: PostCompositionPredictionCandidate) {
        guard let lastUsedCandidate = predictionManager.getLastCandidate() else {
            return
        }
        // HaniWord: パスワードらしい形・覚えない欄 (HaniWordFieldPolicy) なら覚えない (Windows 版の学習の守り)
        if HaniWordFieldPolicy.currentFieldLearns && HaniWordLearningGuard.admitPrediction(previousText: lastUsedCandidate.text, predictionText: candidate.text) {
            self.kanaKanjiConverter.updateLearningData(lastUsedCandidate, with: candidate)
        } else {
            self.kanaKanjiConverter.updateLearningData(HaniWordLearningGuard.notLearned(lastUsedCandidate))
        }
        let newCandidate = candidate.join(to: lastUsedCandidate)

        // 絵文字変換が無効になっている場合、予測変換からも絵文字を抜く
        let (options, denylist) = getConvertRequestOptionsForPrediction()
        var results = self.kanaKanjiConverter.requestPostCompositionPredictionCandidates(leftSideCandidate: newCandidate, options: options)
        results = self.cleaningEmojiPredictionCandidates(candidates: results, denylist: denylist)
        predictionManager.update(candidate: newCandidate, textChangedCount: self.displayedTextManager.getTextChangedCount())
        if let updateResult {
            updateResult {
                $0.setPredictionResults(results)
            }
        }
    }

    func resetPostCompositionPredictionCandidates() {
        if let updateResult {
            updateResult {
                $0.setPredictionResults([])
            }
        }
    }

    func resetPostCompositionPredictionCandidatesIfNecessary(textChangedCount: Int) {
        if predictionManager.shouldResetPrediction(textChangedCount: textChangedCount) {
            self.resetPostCompositionPredictionCandidates()
        }
    }

    /// `composingText`に入力されていた全体が変換された後に呼ばれる関数
    @MainActor private func conversionCompleted(candidate: Candidate) {
        // 予測変換を更新する
        self.updatePostCompositionPredictionCandidates(candidate: candidate)
    }

    /// HaniWord: 確定した候補を学習に書く。学習の守り (Windows 版の変換サーバーの learn_segments・learnOne と同じ決まり) を通らなければ書かない:
    /// パスワードらしい形・利用者が登録した語を含む候補・記号だけの読みは覚えない。記号だけの語と数字の書き方は 3 回選んで覚える。表を読み終える前は覚えない
    /// - strength: 確定の仕方 (候補を叩いた・空白で選んだ＝ふつう、ライブ変換が自分で確定した頭の文節＝弱め、選び直し＝強め。HaniWordLearningLift)
    /// - Returns: 学習に書いたか
    @MainActor @discardableResult private func updateLearningData(_ candidate: Candidate, strength: HaniWordLearningLift.Strength = .normal) -> Bool {
        // HaniWord: 覚えない欄 (ユーザー名・ワンタイムコード・カードの番号など、HaniWordFieldPolicy) では何も覚えない。中国語・韓国語の試し書きの間も
        guard HaniWordFieldPolicy.currentFieldLearns, !self.autoEnglish.lanesOn else {
            self.kanaKanjiConverter.updateLearningData(HaniWordLearningGuard.notLearned(candidate))
            return false
        }
        self.altInputHandler?.noteCommitted(candidate)
        // 読み間違いの本来の形 (「もしかして」の候補) は、読み間違いの読みで覚えない (読み間違いを強めない)。
        // 辞書に無い語の救いで出した候補 (継ぎはぎを 1 語のかなにした形) も覚えない
        if HaniWordLearningGuard.admit(candidate) && candidate.misreadingNote == nil && !self.rescuedCandidateTexts.contains(candidate.text) {
            self.kanaKanjiConverter.updateLearningData(candidate, strength: strength)
            return true
        } else {
            self.kanaKanjiConverter.updateLearningData(HaniWordLearningGuard.notLearned(candidate))
            return false
        }
    }

    /// HaniWord: 利用者が候補を選んだ直前の確定を、入力中に戻すための控え (頭の文節だけの確定も)
    struct CandidateCommit {
        var committed: String
        /// 確定する前に打っていた列の全部
        var restore: String
        /// 確定のあとに残った入力中の字 (全部を確定したら空)
        var remaining: String
        /// この確定で初めて覚えた候補 (戻すときに覚えも消す。前から覚えていた語は消さない)
        var newlyLearned: Candidate?
    }

    private(set) var lastCandidateCommit: CandidateCommit?

    func clearCandidateCommit() {
        self.lastCandidateCommit = nil
    }

    /// HaniWord: 直前の確定を入力中に戻せるか (確定のあとに何も打たず、カーソルも動かしていない)。
    /// 日本語の面でないときは、打った列がそのまま欄に入ってしまうので戻さない
    @MainActor func canRestore(_ commit: CandidateCommit) -> Bool {
        self.keyboardLanguage == .ja_JP && !self.isSelected && !self.modeKActive && !commit.committed.isEmpty && !commit.restore.isEmpty
            && self.composingText.convertTarget == commit.remaining && self.composingText.isAtEndIndex
            && self.getSurroundingText().center.isEmpty && self.getSurroundingText().leftText.hasSuffix(commit.committed)
    }

    /// HaniWord: 直前の確定を取り消して、確定する前の入力中に戻す (選んだつもりの無い候補なので、覚えも残さない)
    @MainActor func restoreComposition(_ commit: CandidateCommit, requireSetResult: Bool, inputStyle: InputStyle) {
        if let learned = commit.newlyLearned {
            self.kanaKanjiConverter.forgetMemory(learned)
        }
        self.lastCandidateCommit = nil
        self.lastFullCommit = nil
        self.lastCommittedLeft = nil
        self.spacedCommitUndo = nil
        if !self.composingText.isEmpty {
            // 頭の文節だけの確定: 残りの入力中の字を先に欄から外す
            self.displayedTextManager.updateComposingText(composingText: ComposingText(), newLiveConversionText: nil)
            self.stopComposition()
            self.autoEnglish.didEdit(composingText: self.composingText)
        }
        self.deleteBackward(convertTargetCount: commit.committed.count)
        // 削除キーに触れた位置を、入れ直す字の位置として数えない
        _ = HaniWordTouchRecorder.take()
        self.input(text: commit.restore, requireSetResult: requireSetResult, inputStyle: inputStyle)
    }

    /// HaniWord: 入力の全部を確定した直前の確定 (選び直しの見分けに使う。読み・確定した候補・時刻・学習に書いたか)
    private var lastFullCommit: (reading: String, candidate: Candidate, at: Date, learned: Bool, left: String)?

    /// HaniWord: 選び直しか (確定した字を消して同じ読みを打ち直し、別の候補を選んだ)。読みが同じ・前の確定から 60 秒以内・左の文脈の終わりに前の字が残っていない・字が違う
    @MainActor private func rechoiceTarget(reading: String, text: String) -> (candidate: Candidate, learned: Bool)? {
        guard let last = self.lastFullCommit, HaniWordRechoice.isRechoice(
            previousReading: last.reading, previousText: last.candidate.text, previousAt: last.at, previousLeft: last.left,
            reading: reading, text: text, now: Date(), leftText: self.getSurroundingText().leftText
        ) else {
            return nil
        }
        return (last.candidate, last.learned)
    }

    /// 変換を選択した場合に呼ばれる
    /// - parameters:
    ///  - byUser: 利用者が選んだか (ライブ変換が頭の文節を確定したときは false。HaniWord の英字の打ち分けの学習に使う)
    @MainActor func complete(candidate: Candidate, byUser: Bool = true) {
        self.updateLog(candidate: candidate)
        let restore = self.autoEnglish.restoreText(fallback: self.composingText.convertTarget)
        // HaniWord: 入力の全部を確定するときの読みと左の文脈 (選び直しの見分け)
        let fullReading = self.composingText.convertTarget
        let leftBefore = byUser ? self.getSurroundingText().leftText : ""
        self.composingText.prefixComplete(composingCount: candidate.composingCount)
        // HaniWord: 隣のキーの打ち間違いの候補を選んだら、英字の判定の知らせ・利用者の打鍵への合わせも、直した列で
        self.prepareCommitForTypo(candidate: candidate, byUser: byUser, consumesAll: self.composingText.isEmpty)
        self.lastCommitUndo = byUser && self.composingText.isEmpty ? (candidate.text, restore) : nil
        self.noteSpacedCommit(text: candidate.text, restore: byUser && self.composingText.isEmpty ? restore : nil)
        self.resetLiveStaging()
        self.autoEnglish.didComplete(text: candidate.text, remaining: self.composingText, byUser: byUser, selectedCandidate: byUser)
        // HaniWord: 学習の強さ (ライブ変換が自分で確定した頭の文節は弱め、選び直しは強め。選び直しなら前に覚えた字の覚えを消す)
        let rechoice = byUser && self.composingText.isEmpty ? self.rechoiceTarget(reading: fullReading, text: candidate.text) : nil
        if let rechoice, rechoice.learned {
            self.kanaKanjiConverter.forgetMemory(rechoice.candidate)
        }
        let strength: HaniWordLearningLift.Strength = !byUser ? .weak : rechoice != nil ? .strong : .normal
        self.displayedTextManager.updateComposingText(composingText: self.composingText, completedPrefix: candidate.text, isSelected: self.isSelected)
        let learned = self.updateLearningData(candidate, strength: strength)
        // HaniWord: (A) 確定した候補の最後の語の品詞を覚える (次に打ち始めたかなを、その右からつなぐ。学習がオンのときだけ、メモリに 1 つ)
        self.lastCommittedLeft = self.altLearningType == .nothing ? nil : candidate.data.last.map { (text: candidate.text, rcid: $0.rcid) }
        self.lastCandidateCommit = !byUser ? nil : .init(
            committed: candidate.text, restore: restore, remaining: self.composingText.convertTarget,
            newlyLearned: learned && !candidate.data.contains { $0.metadata.contains(.isLearned) } ? candidate : nil
        )
        guard !self.composingText.isEmpty else {
            if byUser {
                self.lastFullCommit = (fullReading, candidate, Date(), learned, leftBefore)
            }
            // ここで入力を停止する
            self.stopComposition()
            self.conversionCompleted(candidate: candidate)
            return
        }
        self.isSelected = false
        self.kanaKanjiConverter.setCompletedData(candidate)
        // 頭の文節を確定した: 残りの左の文脈は、確定した字のあと
        self.insertionContext?.left += candidate.text

        if liveConversionEnabled {
            self.liveConversionManager.updateAfterFirstClauseCompletion()
        }
        self.setResult()
    }

    @MainActor
    func completeAndStartNewComposition(candidate: Candidate, with text: String, simpleInsert: Bool = false, inputStyle: InputStyle) -> Bool {
        guard !self.isSelected, !self.shouldDirectInsert(text: text, simpleInsert: simpleInsert) else {
            return false
        }
        // HaniWord: 記号の形 (input と同じ)
        let keyText = text
        let text = self.keyboardLanguage == .ja_JP && !simpleInsert ? HaniWordAutoEnglish.keySymbolForm(text) : text

        self.updateLog(candidate: candidate)
        var composingText = self.composingText
        composingText.prefixComplete(composingCount: candidate.composingCount)
        self.prepareCommitForTypo(candidate: candidate, byUser: true, consumesAll: composingText.isEmpty)
        self.resetLiveStaging()
        self.autoEnglish.didComplete(text: candidate.text, remaining: composingText, byUser: true)
        self.updateLearningData(candidate)

        if composingText.isEmpty {
            self.liveConversionManager.stopComposition()
            self.kanaKanjiConverter.stopComposition()
            self.conversionCompleted(candidate: candidate)
        } else {
            self.kanaKanjiConverter.setCompletedData(candidate)
            if liveConversionEnabled {
                self.liveConversionManager.updateAfterFirstClauseCompletion()
            }
        }

        self.isSelected = false
        let autoEnglishOn = self.keyboardLanguage == .ja_JP && HaniWordAutoEnglish.isEnabled
        let touch = HaniWordTouchRecorder.take()
        let startsComposition = composingText.isEmpty
        // 確定した字はまだ文書に入っていない (下線の字が残っている) ので、入力を始めたときの左の文脈に確定した字を足す
        if self.insertionContext != nil {
            self.insertionContext?.left += candidate.text
        } else if startsComposition {
            self.captureInsertionContext(committed: candidate.text)
        }
        if autoEnglishOn {
            // 確定した字はまだ文書に入っていないので、キャレットの前の文字列に足して渡す
            let textBefore = composingText.isEmpty ? self.getSurroundingText().leftText + candidate.text : nil
            // HaniWord: 覚えない欄 (ユーザー名・ワンタイムコードなど) では、英字の打ち分けの学習も書かない
            self.updateLanesTrial(composingText: composingText)
            HaniWordAutoEnglish.setPrivateField(!HaniWordFieldPolicy.currentFieldLearns || self.autoEnglish.lanesOn)
            self.autoEnglish.willInput(keyText, inputStyle: inputStyle, composingText: composingText, textBefore: textBefore)
        }
        composingText.insertAtCursorPosition(text, inputStyle: inputStyle)
        if autoEnglishOn {
            self.autoEnglish.didInput(composingText: &composingText)
        }
        self.noteTypoKeystroke(touch: touch, startsComposition: startsComposition)
        self.composingText = composingText
        self.displayedTextManager.updateComposingText(completedPrefix: candidate.text, composingText: composingText, newLiveConversionText: nil)
        self.setResult()
        return true
    }

    /// 入力を停止する。DisplayedTextには特に何もしない。
    @MainActor func stopComposition() {
        self.resetLiveStaging()
        self.insertionContext = nil
        self.homophoneMemo.removeAll()
        self.resetTypoCandidate()
        self.resetModeK()
        self.composingText.stopComposition()
        self.displayedTextManager.stopComposition()
        self.liveConversionManager.stopComposition()
        self.kanaKanjiConverter.stopComposition()

        self.isSelected = false

        if let updateResult {
            updateResult {
                $0.setResults([])
            }
        }

        @KeyboardSetting(.liveConversion) var liveConversion
        @KeyboardSetting(.markedTextSetting) var markedTextSetting

        self.displayedTextManager.updateSettings(isLiveConversionEnabled: liveConversion, isMarkedTextEnabled: markedTextSetting != .disabled)
    }

    /// HaniWord: アプリが入力欄を空にした (チャットのアプリの送信) か。自分で下線の字を書いた直後に控えた hasText が真で、今は偽、かつ左・中・右が空のときだけ
    /// (HaniWordHostClear)。log なら、hasText の値 (書いた直後と今) を記録に書く (知らせのとき)。ほかの所では空にしたとみたときだけ書く
    @MainActor func hostClearedField(at label: String, log: Bool = false) -> Bool {
        let displayed = self.displayedTextManager
        guard displayed.hasOwnMarkedText else {
            return false
        }
        let now = displayed.proxyHasText
        let state = displayed.currentObservedState
        let cleared = HaniWordHostClear.isHostCleared(
            hasOwnMarkedText: displayed.hasOwnMarkedText,
            hasTextAfterOwnWrite: displayed.hasTextAfterOwnMarkedWrite,
            hasTextNow: now,
            left: state?.left ?? "", center: state?.center ?? "", right: state?.right ?? ""
        )
        if log || cleared {
            let show: (Bool?) -> String = { $0.map { $0 ? "1" : "0" } ?? "nil" }
            HaniWordHostEventLog.note("hostClear at=\(label) hasTextAfterWrite=\(show(displayed.hasTextAfterOwnMarkedWrite)) hasTextNow=\(show(now)) left=\(state?.left.count ?? -1) center=\(state?.center.count ?? -1) right=\(state?.right.count ?? -1) cleared=\(cleared ? 1 : 0)")
        }
        return cleared
    }

    /// HaniWord: アプリが入力欄を空にしたあと、確定も欄への書き込みもせずに、入力中の状態 (入力中の字・ライブ変換と清書の段取り・打ち間違いの候補・候補の欄) を捨てる
    @MainActor func discardCompositionAfterHostClear() {
        self.resetLiveStaging()
        self.insertionContext = nil
        self.resetTypoCandidate()
        self.resetModeK()
        self.composingText.stopComposition()
        self.displayedTextManager.forgetCompositionAfterHostClear()
        self.liveConversionManager.stopComposition()
        self.kanaKanjiConverter.stopComposition()
        self.isSelected = false
        if let updateResult {
            updateResult {
                $0.setResults([])
            }
        }
    }

    @MainActor func closeKeyboard() {
        debug("closeKeyboard: キーボードが閉じます")
        // HaniWord: 確定した語の覚え・左の語の見積もり・決めの覚えは、キーボードを閉じたら捨てる (メモリだけ)
        self.lastCommittedLeft = nil
        self.leftTailRcidMemo.removeAll()
        self.leftWordDecisionMemo.removeAll()
        self.kanaKanjiConverter.commitUpdateLearningData()
        self.kanaKanjiConverter.updateUserDictionaryURL(Self.sharedContainerURL, forceReload: true)
        // HaniWord: 今見えている字のまま確定を書く (1 段目の左のキーで選ぶ入力の道は、変換を待たずに。下げたあとに確定がずれないように)
        self.commitShownTextBeforeClosing()
        self.displayedTextManager.closeKeyboard()
        HaniWordAutoEnglish.forgetContext()
        self.saveTouchAdaptation(force: true)
        self.updateHitAreas()
    }

    /// HaniWord: キーボードを下げる前・閉じる時に、今見えている字のまま確定を書く (利用者が選んだ確定としては覚えない)。
    /// 下げたあと (viewWillDisappear) の書き込みは文書に届かないことがあり、下線の字が残って、戻したあとの改行で消えていた。
    /// 1 段目の左のキーの入力の道は、計算を待たずに今見えている字で確定する
    @MainActor func commitShownTextBeforeClosing() {
        if self.modeKActive, !self.composingText.isEmpty, !self.isSelected, let handler = self.altInputHandler {
            handler.commitShown()
            if self.composingText.isEmpty {
                return
            }
        }
        self.autoEnglishClosing = true
        _ = self.enter()
        self.autoEnglishClosing = false
    }

    /// HaniWord: 中に入力中の字が無ければ、文書に残った下線の字を外す (キーボードを出した時・直に字を入れる前だけ)。
    /// 新しい入力の最初の字の前には呼ばない: 外す知らせが入力欄に遅れて届くと、そのすぐあとに置いた最初の字の下線を確定してしまい、
    /// 頭の字が確定したまま残って同じ字から始まる入力が続いた (1 字目の英字が残る・かなが二重になる)
    @MainActor func unmarkStaleMarkedText() {
        guard self.composingText.isEmpty, !self.isSelected else {
            return
        }
        self.displayedTextManager.unmarkStaleMarkedText()
    }

    /// 「現在入力中として表示されている文字列で確定する」というセマンティクスを持った操作である。
    /// - parameters:
    ///  - shouldModifyDisplayedText: DisplayedTextを操作して良いか否か。`textDidChange`などの場合は操作してはいけない。
    @MainActor func enter(shouldModifyDisplayedText: Bool = true, requireSetResult: Bool = true) -> [ActionType] {
        // selectedの場合、単に変換を止める
        if isSelected {
            self.stopComposition()
            return []
        }
        if self.composingText.isEmpty {
            return []
        }
        // HaniWord: 1 段目の左のキーで選ぶ入力の道では、かたまりごとの候補の 1 番目 (選んだかたまりは選んだ表記) をつないで確定する。
        // まだ変換していないかたまりがあれば、変換してから確定する
        if self.modeKActive, shouldModifyDisplayedText, let handler = self.altInputHandler {
            handler.enter()
            return []
        }
        // 入力欄の側で字が替わった (別の所を触った など) ときは、見えている字のまま入力を終える (打った字そのものを確定・学習しない)
        if self.modeKActive, !shouldModifyDisplayedText {
            self.stopComposition()
            return []
        }
        var candidate: Candidate
        if liveConversionEnabled, !self.modeKActive, let _candidate = liveConversionManager.lastUsedCandidate {
            candidate = _candidate
        } else {
            let composingText = self.composingText.prefixToCursorPosition()
            candidate = Candidate(
                text: composingText.convertTarget,
                value: -18,
                composingCount: .inputCount(composingText.input.count),
                lastMid: MIDData.一般.mid,
                data: [
                    DicdataElement(
                        word: composingText.convertTarget,
                        ruby: composingText.convertTarget.toKatakana(),
                        cid: CIDData.固有名詞.cid,
                        mid: MIDData.一般.mid,
                        value: -18
                    ),
                ]
            )
        }
        let actions = self.kanaKanjiConverter.getAppropriateActions(candidate)
        candidate.withActions(actions)
        candidate.parseTemplate()
        self.updateLog(candidate: candidate)
        let restore = self.autoEnglish.restoreText(fallback: self.composingText.convertTarget)
        // HaniWord: 入力の全部を確定するときの読み (選び直しの見分け)
        let enterReading = self.composingText.convertTarget
        let enterLeft = shouldModifyDisplayedText ? self.getSurroundingText().leftText : ""
        if shouldModifyDisplayedText {
            self.composingText.prefixComplete(composingCount: candidate.composingCount)
            self.displayedTextManager.updateComposingText(composingText: self.composingText, completedPrefix: candidate.text, isSelected: self.isSelected)
        }
        let byUser = shouldModifyDisplayedText && !self.autoEnglishClosing
        self.prepareCommitForTypo(candidate: candidate, byUser: byUser, consumesAll: self.composingText.isEmpty)
        self.lastCommitUndo = byUser && self.composingText.isEmpty ? (candidate.text, restore) : nil
        self.noteSpacedCommit(text: candidate.text, restore: byUser && self.composingText.isEmpty ? restore : nil)
        self.autoEnglish.didComplete(
            text: candidate.text,
            remaining: shouldModifyDisplayedText ? self.composingText : ComposingText(),
            byUser: byUser,
            spaced: self.autoEnglishSpacedCommit
        )
        // HaniWord: Enter で 1 番目をそのまま確定したときは新しくは覚えず、覚えている語の最後に使った日だけを新しくする (覚えない欄では何もしない)
        if byUser && self.composingText.isEmpty && HaniWordFieldPolicy.currentFieldLearns {
            self.kanaKanjiConverter.refreshLearningData(candidate)
            self.lastFullCommit = (enterReading, candidate, Date(), false, enterLeft)
        }
        if #available(iOS 27.0, *), !shouldModifyDisplayedText {
            // iOS 27以降では、ホスト側の変更後は表示を再更新せず入力状態だけを終了する。
            self.stopComposition()
        } else if self.displayedTextManager.composingText.isEmpty {
            self.stopComposition()
            self.conversionCompleted(candidate: candidate)
        } else if requireSetResult {
            self.setResult()
        }
        return actions.map(\.action)
    }

    @MainActor func insertMainDisplayText(_ text: String) {
        self.displayedTextManager.insertMainDisplayText(text)
    }

    @MainActor func deleteSelection() {
        // 選択部分を削除する
        self.displayedTextManager.deleteBackward(count: 1)
        // 状態をリセットする
        self.composingText.stopComposition()
        self.kanaKanjiConverter.stopComposition()
        self.isSelected = false
    }

    /// テキスト入力を扱う関数
    /// - Parameters:
    ///   - text: 入力される関数
    ///   - requireSetResult: `View`のアップデートを、この呼び出しで実施するべきか。この後さらに別の呼び出しを行う場合は、`false`にする。
    ///   - simpleInsert: `ComposingText`を作るのではなく、直接文字を入力し、変換候補を表示しない。
    ///   - inputStyle: 入力スタイル
    @MainActor func input(text: String, requireSetResult: Bool = true, simpleInsert: Bool = false, inputStyle: InputStyle) {
        // HaniWord: 空白を入れて確定した直後の「取り消す」(確定した字を消して打った列を入れ直す) なら、この IME の間は同じ並びを分けない
        if let spaced = self.spacedCommitUndo {
            self.spacedCommitUndo = nil
            if self.composingText.isEmpty && text == spaced.restore {
                HaniWordAutoEnglish.declinePhrases(spaced.runs)
            }
        }
        // HaniWord: 1 番目に出した打ち間違いの直しの確定を取り消して、打った列を入れ直したなら、その列では直しを 2 番目に戻す
        if let typed = self.committedLeadingTyped {
            self.committedLeadingTyped = nil
            if text == typed, text.count > 1 {
                self.keepTyped(typed)
            }
        }
        // HaniWord: 知らせの無いままアプリが欄を空にしていたら (送信)、前の入力を捨ててから新しく打ち始める (前の字を下線ごと戻さない)
        if !self.composingText.isEmpty, self.hostClearedField(at: "input") {
            self.discardCompositionAfterHostClear()
        }
        // HaniWord: 日本語の入力では、キーで打った記号を設定の形に (! ? ~ は全角、ほかは半角。Windows 版と同じ決まり)。
        // 打ったキーの列 (英字の打ち分け) には、キーの字のまま渡す
        let keyText = text
        let text = self.keyboardLanguage == .ja_JP && !simpleInsert ? HaniWordAutoEnglish.keySymbolForm(text) : text
        // 直接入力の条件
        if self.shouldDirectInsert(text: text, simpleInsert: simpleInsert) {
            // HaniWord: 中が空なら、文書に残った下線の字を先に外す (改行・空白が下線の字を置き換えて消さないように)
            self.unmarkStaleMarkedText()
            // 必要に応じて確定する
            if !self.isSelected {
                _ = self.enter()
            } else {
                self.stopComposition()
            }
            self.displayedTextManager.insertText(text)
            return
        }
        // 直接入力にならない場合はまず選択部分を削除する
        if self.isSelected {
            // 選択部分を削除する
            self.deleteSelection()
        }
        // HaniWord: 英字の打ち分け。打ったキーの列を覚え、英単語があれば入力中の文字列を英字とかなに入れ直す
        let autoEnglishOn = self.keyboardLanguage == .ja_JP && HaniWordAutoEnglish.isEnabled
        // HaniWord: ^ _ の上付き・下付き (x^2 → x²。Windows 版と同じ決まり)
        if autoEnglishOn {
            let textBefore = self.composingText.isEmpty ? self.getSurroundingText().leftText : nil
            if self.autoEnglish.scriptInput(keyText, composingText: &self.composingText, textBefore: textBefore) {
                if requireSetResult {
                    self.setResult()
                }
                return
            }
        }
        let touch = HaniWordTouchRecorder.take()
        let startsComposition = self.composingText.isEmpty
        if startsComposition {
            self.captureInsertionContext(committed: "")
        }
        if autoEnglishOn {
            let textBefore = self.composingText.isEmpty ? self.getSurroundingText().leftText : nil
            // HaniWord: 覚えない欄 (ユーザー名・ワンタイムコードなど) では、英字の打ち分けの学習も書かない
            self.updateLanesTrial(composingText: self.composingText)
            HaniWordAutoEnglish.setPrivateField(!HaniWordFieldPolicy.currentFieldLearns || self.autoEnglish.lanesOn)
            self.autoEnglish.willInput(keyText, inputStyle: inputStyle, composingText: self.composingText, textBefore: textBefore)
        }
        self.composingText.insertAtCursorPosition(text, inputStyle: inputStyle)
        if autoEnglishOn {
            self.autoEnglish.didInput(composingText: &self.composingText)
        }
        self.noteTypoKeystroke(touch: touch, startsComposition: startsComposition)
        debug("Input Manager input:", composingText)
        if requireSetResult {
            // 変換を実施する
            self.setResult()
        }
    }

    private func shouldDirectInsert(text: String, simpleInsert: Bool) -> Bool {
        simpleInsert
            || text == "\n"
            || text == " " || text == "　" || text == "\t" || text == "\0"
            || self.keyboardLanguage == .none
            // HaniWord: 英語の面で打った字は、入力中 (下線つき) にせず、そのまま入力欄に入れる (純正の英語のキーボードと同じ)
            || self.keyboardLanguage == .en_US
    }

    /// テキストの進行方向に削除する
    /// `ab|c → ab|`のイメージ
    @MainActor func deleteForward(count: Int, requireSetResult: Bool = true) {
        if count < 0 {
            return
        }

        guard !self.composingText.isEmpty else {
            self.displayedTextManager.deleteForward(count: count)
            return
        }

        self.composingText.deleteForwardFromCursorPosition(count: count)
        debug("Input Manager deleteForward: ", composingText)

        if requireSetResult {
            // 変換を実施する
            self.setResult()
        }
    }

    /// テキストの進行方向と逆に削除する
    /// `ab|c → a|c`のイメージ
    /// - Parameters:
    ///   - convertTargetCount: `convertTarget`の文字数。`displayedText`の文字数ではない。
    ///   - requireSetResult: `setResult()`の呼び出しを要求するか。
    @MainActor func deleteBackward(convertTargetCount: Int, requireSetResult: Bool = true) {
        // HaniWord: アプリが欄を空にしていたら (送信)、前の入力を捨てる (消すのは前の入力の字でなく、欄の字)
        if !self.composingText.isEmpty, self.hostClearedField(at: "delete") {
            self.discardCompositionAfterHostClear()
        }
        if convertTargetCount == 0 {
            return
        }
        // 選択状態ではオール削除になる
        if self.isSelected {
            // 選択部分を削除する
            self.displayedTextManager.deleteBackward(count: 1)
            // 変換をリセットする
            self.stopComposition()
            return
        }
        // HaniWord: 1 段目の左のキーで選ぶ入力の道では、打った字をそのまま消す
        if self.modeKActive, convertTargetCount > 0, !self.composingText.isEmpty, let handler = self.altInputHandler {
            handler.deleteBackward(count: convertTargetCount)
            return
        }
        // 条件
        if convertTargetCount < 0 {
            self.deleteForward(count: abs(convertTargetCount), requireSetResult: requireSetResult)
            return
        }
        guard !self.composingText.isEmpty else {
            // HaniWord: 確定した字を消した: その確定の打鍵は利用者の打鍵への合わせに使わない
            self.pendingAdaptation = []
            self.pendingIntervals = []
            self.displayedTextManager.deleteBackward(count: convertTargetCount)
            return
        }

        // HaniWord: 英字が入っているときは、打ったキーの列の最後の 1 単位 (英字 1 字・ローマ字 1 音節) を消して入れ直す
        if self.keyboardLanguage != .ja_JP || !HaniWordAutoEnglish.isEnabled || !self.autoEnglish.deleteBackward(count: convertTargetCount, composingText: &self.composingText) {
            self.composingText.deleteBackwardFromCursorPosition(count: convertTargetCount)
            self.autoEnglish.didEdit(composingText: self.composingText)
        }
        // HaniWord: 消した打鍵の触れた位置も消す (打った列の頭からの並びは変わらない)
        self.typoTouches = Array(self.typoTouches.prefix(self.autoEnglish.typed.count))
        self.typoTimes = Array(self.typoTimes.prefix(self.autoEnglish.typed.count))
        debug("Input Manager deleteBackword: ", composingText)

        if requireSetResult {
            // 変換を実施する
            self.setResult()
        }
    }

    /// 特定の文字まで削除する
    ///  - returns: 削除した文字列
    @MainActor func smoothDelete(to nexts: [Character] = ["、", "。", "！", "？", ".", ",", "．", "，", "\n"], requireSetResult: Bool = true) -> String {
        // 選択状態ではオール削除になる
        if self.isSelected {
            let targetText = self.composingText.convertTarget
            // 選択部分を完全に削除する
            self.displayedTextManager.deleteBackward(count: 1)
            // Compositionをリセットする
            self.stopComposition()
            return targetText
        }
        // 入力中の場合
        if !self.composingText.isEmpty {
            // この実装は、ライブ変換時はカーソルより右に文字列が存在しないことが保証されているために有効になっている。
            let targetText = self.displayedTextManager.displayedLiveConversionText ?? String(self.composingText.convertTargetBeforeCursor)
            // カーソルより前を全部消す
            self.composingText.deleteBackwardFromCursorPosition(count: self.composingText.convertTargetCursorPosition)
            // 文字がもうなかった場合、ここで全て削除して終了
            if self.composingText.isEmpty {
                // 全て削除する
                self.displayedTextManager.updateComposingText(composingText: self.composingText, newLiveConversionText: nil)
                self.stopComposition()
                return targetText
            }
            // カーソルを先頭に移動する
            self.moveCursor(count: self.composingText.convertTarget.count)
            if requireSetResult {
                setResult()
            }
            return targetText
        }

        var deletedCount = 0
        var targetText = ""
        while let last = self.displayedTextManager.documentContextBeforeInput()?.last {
            if nexts.contains(last) {
                break
            } else {
                targetText.insert(last, at: targetText.startIndex)
                self.displayedTextManager.deleteBackward(count: 1)
                deletedCount += 1
            }
        }
        if deletedCount == 0 {
            if let last = self.displayedTextManager.documentContextBeforeInput()?.last {
                targetText.insert(last, at: targetText.startIndex)
            }
            self.displayedTextManager.deleteBackward(count: 1)
        }
        return targetText
    }

    /// テキストの進行方向に、特定の文字まで削除する
    /// 入力中はカーソルから右側を全部消す
    @MainActor func smoothDeleteForward(to nexts: [Character] = ["、", "。", "！", "？", ".", ",", "．", "，", "\n"], requireSetResult: Bool = true) -> String {
        // 選択状態ではオール削除になる
        if self.isSelected {
            let targetText = self.composingText.convertTarget
            // 完全に削除する
            self.displayedTextManager.deleteBackward(count: 1)
            // Compositionをリセットする
            self.stopComposition()
            return targetText
        }
        // 入力中の場合
        if !self.composingText.isEmpty {
            // TODO: Check implementation of `requireSetResult`
            // count文字消せるのは自明なので、返り値は無視できる
            let targetText = self.composingText.convertTarget.suffix(self.composingText.convertTarget.count - self.composingText.convertTargetCursorPosition)
            self.composingText.deleteForwardFromCursorPosition(count: self.composingText.convertTarget.count - self.composingText.convertTargetCursorPosition)
            // 文字がもうなかった場合
            if self.composingText.isEmpty {
                // 全て削除する
                self.displayedTextManager.updateComposingText(composingText: self.composingText, newLiveConversionText: nil)
                self.stopComposition()
            }
            // setResultを呼ばない(カーソル右側の文字列は変換対象にならないため)
            return String(targetText)
        }

        var deletedCount = 0
        var targetText = ""
        while let first = self.displayedTextManager.documentContextAfterInput?.first {
            if nexts.contains(first) {
                break
            } else {
                self.displayedTextManager.deleteForward(count: 1)
                targetText.append(first)
                deletedCount += 1
            }
        }
        if deletedCount == 0 {
            if let first = self.displayedTextManager.documentContextAfterInput?.first {
                targetText.append(first)
            }
            self.displayedTextManager.deleteForward(count: 1)
        }
        return targetText
    }

    /// テキストの進行方向と逆に、特定の文字までカーソルを動かす
    @MainActor func smartMoveCursorBackward(to nexts: [Character] = ["、", "。", "！", "？", ".", ",", "．", "，", "\n"], requireSetResult: Bool = true) {
        // 選択状態では左にカーソルを移動
        if isSelected {
            // 左にカーソルを動かす
            self.displayedTextManager.moveCursor(count: -1)
            self.stopComposition()
            return
        }
        // 入力中の場合
        if !composingText.isEmpty {
            if self.liveConversionEnabled {
                _ = self.enter()
                return
            }
            _ = self.composingText.moveCursorFromCursorPosition(count: -self.composingText.convertTargetCursorPosition)
            if requireSetResult {
                self.setResult()
            }
            return
        }

        var movedCount = 0
        while let last = displayedTextManager.documentContextBeforeInput()?.last {
            if nexts.contains(last) {
                break
            } else {
                self.displayedTextManager.moveCursor(count: -1)
                movedCount += 1
            }
        }
        if movedCount == 0 {
            self.displayedTextManager.moveCursor(count: -1)
        }
    }

    /// テキストの進行方向に、特定の文字までカーソルを動かす
    @MainActor func smartMoveCursorForward(to nexts: [Character] = ["、", "。", "！", "？", ".", ",", "．", "，", "\n"], requireSetResult: Bool = true) {
        // 選択状態では最も右にカーソルを移動
        if isSelected {
            self.displayedTextManager.moveCursor(count: 1)
            self.stopComposition()
            return
        }
        // 入力中の場合
        if !composingText.isEmpty {
            if self.liveConversionEnabled {
                _ = self.enter()
                return
            }
            _ = self.composingText.moveCursorFromCursorPosition(count: self.composingText.convertTarget.count - self.composingText.convertTargetCursorPosition)
            if requireSetResult {
                setResult()
            }
            return
        }

        var movedCount = 0
        while let first = displayedTextManager.documentContextAfterInput?.first {
            if nexts.contains(first) {
                break
            } else {
                self.displayedTextManager.moveCursor(count: 1)
                movedCount += 1
            }
        }
        if movedCount == 0 {
            self.displayedTextManager.moveCursor(count: 1)
        }
    }

    /// iOS16以上の仕様変更に対応するため追加されたAPI
    func adjustLeftString(_ left: String) -> String {
        var newLeft = left.components(separatedBy: "\n").last ?? ""
        if left.contains("\n") && newLeft.isEmpty {
            newLeft = "\n"
        }
        return newLeft
    }

    /// クリップボードの文字列をペーストする
    @MainActor func paste() {
        let text = (UIPasteboard.general.strings ?? []).joined(separator: " ")
        guard !text.isEmpty else {
            return
        }
        if isSelected {
            // 選択部分を削除する
            self.deleteSelection()
        }
        self.input(text: text, simpleInsert: true, inputStyle: .direct)
    }

    /// 文字のreplaceを実施する
    /// `changeCharacter`を`CustardKit`で扱うためのAPI。
    /// キーボード経由でのみ実行される。
    @MainActor func replaceLastCharacters(table: [String: String], requireSetResult: Bool = true, inputStyle: InputStyle) {
        debug(table, composingText, isSelected)
        if isSelected {
            if let replace = table[self.composingText.convertTarget] {
                // 選択部分を削除する
                self.deleteSelection()
                // 入力を実行する
                self.input(text: replace, simpleInsert: true, inputStyle: .direct)
            }
            return
        }
        let counts: (max: Int, min: Int) = table.keys.reduce(into: (max: 0, min: .max)) {
            $0.max = max($0.max, $1.count)
            $0.min = min($0.min, $1.count)
        }
        // 入力状態の場合、入力中のテキストの範囲でreplaceを実施する。
        if !composingText.isEmpty {
            let leftside = composingText.convertTargetBeforeCursor
            var found = false
            for count in (counts.min...counts.max).reversed() where count <= composingText.convertTargetCursorPosition {
                if let replace = table[String(leftside.suffix(count))] {
                    // deleteとinputを効率的に行うため、setResultを要求しない (変換を行わない)
                    self.deleteBackward(convertTargetCount: leftside.suffix(count).count, requireSetResult: false)
                    // ここで変換が行われる。内部的には差分管理システムによって「置換」の場合のキャッシュ変換が呼ばれる。
                    self.input(text: replace, requireSetResult: requireSetResult, inputStyle: inputStyle)
                    found = true
                    break
                }
            }
            if !found && requireSetResult {
                self.setResult()
            }
            return
        }
        // 言語の指定がない場合は、入力中のテキストの範囲でreplaceを実施する。
        // HaniWord: 英語の面も、打った字が入力中にならないので同じ
        if keyboardLanguage == .none || keyboardLanguage == .en_US {
            let leftside = displayedTextManager.documentContextBeforeInput() ?? ""
            for count in (counts.min...counts.max).reversed() where count <= leftside.count {
                if let replace = table[String(leftside.suffix(count))] {
                    self.displayedTextManager.deleteBackward(count: count)
                    self.displayedTextManager.insertText(replace)
                    break
                }
            }
        }
    }

    /// カーソル左側の1文字を変更する関数
    /// ひらがなの場合は小書き・濁点・半濁点化し、英字・ギリシャ文字・キリル文字の場合は大文字・小文字化する
    @MainActor func changeCharacter(behavior: ReplaceBehavior, requireSetResult: Bool = true, inputStyle: InputStyle) {
        if self.isSelected {
            return
        }
        // HaniWord: 英語の面の字はそのまま入力欄に入っているので、大文字・小文字の切り替えは、入力欄のカーソルの左の英字に当てる
        if self.composingText.isEmpty, self.keyboardLanguage == .en_US {
            self.changeCommittedLatin(behavior: behavior)
            return
        }
        guard let char = self.composingText.convertTargetBeforeCursor.last else {
            return
        }
        let changed = ReplaceBehaviorManager.apply(replaceBehavior: behavior, to: char)
        // 同じ文字の場合は無視する
        if Character(changed) == char {
            return
        }
        // deleteとinputを効率的に行うため、setResultを要求しない (変換を行わない)
        self.deleteBackward(convertTargetCount: 1, requireSetResult: false)
        // inputの内部でsetResultが発生する
        self.input(text: changed, requireSetResult: requireSetResult, inputStyle: inputStyle)
    }

    /// HaniWord: 入力欄のカーソルの左の 1 字が英字なら、大文字・小文字を替える (英語の面。ほかの字には何もしない)
    @MainActor private func changeCommittedLatin(behavior: ReplaceBehavior) {
        guard let char = self.displayedTextManager.documentContextBeforeInput()?.last, char.isASCII, char.isLetter else {
            return
        }
        let changed = ReplaceBehaviorManager.apply(replaceBehavior: behavior, to: char)
        guard changed != String(char) else {
            return
        }
        self.displayedTextManager.deleteBackward(count: 1)
        self.displayedTextManager.insertText(changed)
    }

    /// キーボード経由でのカーソル移動
    @MainActor func moveCursor(count: Int, requireSetResult: Bool = true) {
        if self.isSelected {
            // ただ横に動かす(選択解除)
            self.displayedTextManager.moveCursor(count: 1)
            // 解除する
            self.stopComposition()
            return
        }
        if count == 0 {
            return
        }
        // 入力中の文字が空の場合は普通に動かす
        if composingText.isEmpty {
            self.displayedTextManager.moveCursor(count: count)
            return
        }
        // HaniWord: 1 段目の左のキーで選ぶ入力の道では、入力中の並びの中を動かさずに確定する (区切りの字の並びと食い違わないように)
        if self.liveConversionEnabled || self.modeKActive {
            _ = self.enter()
            return
        }

        debug("Input Manager moveCursor:", composingText, count)

        _ = self.composingText.moveCursorFromCursorPosition(count: count)
        if count != 0 && requireSetResult {
            setResult()
        }
    }

    /// ユーザがキーボードを経由せずにカーソルを何かした場合の後処理を行う関数。
    ///  - note: この関数をユーティリティとして用いてはいけない。
    @MainActor func userMovedCursor(count: Int) -> [ActionType] {
        debug("userによるカーソル移動を検知、今の位置は\(composingText.convertTargetCursorPosition)、動かしたオフセットは\(count)")
        // 選択しているテキストがある場合はリザルトバーを表示する
        if self.isSelected {
            // リザルトバーを表示する
            return [.setCursorBar(.off), .setTabBar(.off)]
        }
        @KeyboardSetting(.displayCursorBarAutomatically) var displayCursorBarAutomatically
        // 入力テキストなし
        if self.composingText.isEmpty {
            return displayCursorBarAutomatically ? [.setCursorBar(.on)] : []
        }
        // ライブ変換有効 (HaniWord: 1 段目の左のキーで選ぶ入力の道も、入力中の並びの中を動かさない。入力は入力欄の側の替わりとして終える)
        if liveConversionEnabled || self.modeKActive {
            return displayCursorBarAutomatically ? [.setCursorBar(.on)] : []
        }
        let actualCount = composingText.moveCursorFromCursorPosition(count: count)
        _ = self.displayedTextManager.updateComposingText(composingText: self.composingText, userMovedCount: count, adjustedMovedCount: actualCount)
        setResult()
        return [.setCursorBar(.off), .setTabBar(.off)]
    }

    /// ユーザが行を跨いでカーソルを動かした場合に利用する
    @MainActor func userJumpedCursor() -> [ActionType] {
        if self.composingText.isEmpty {
            @KeyboardSetting(.displayCursorBarAutomatically) var displayCursorBarAutomatically
            return displayCursorBarAutomatically ? [.setCursorBar(.on)] : []
        }
        self.stopComposition()
        return []
    }

    /// ユーザがキーボードを経由せずカットした場合の処理
    @MainActor func userCutText(text: String) {
        self.stopComposition()
    }

    @MainActor func forgetMemory(_ candidate: Candidate) {
        self.kanaKanjiConverter.forgetMemory(candidate)
        HaniWordLearningGuard.forgetDroppedLearned()
    }

    @MainActor func importDynamicUserDictionary(_ userDictionary: [DicdataElement]) {
        // HaniWord: OS のユーザ辞書 (テキスト置換) と連絡先の名前は、利用者が登録した語 (Windows 版の単語登録の語と同じ印)
        self.kanaKanjiConverter.importDynamicUserDictionary(HaniWordLearningGuard.markingUserRegistered(userDictionary))
        self.altInputDynamicWords = userDictionary
    }

    // Reference: https://teratail.com/questions/57039?link=qa_related_pc
    func getReadingFromSystemAPI(_ text: String) -> String {
        let inputText = text as NSString
        let outputText = NSMutableString()

        // トークナイザ
        let tokenizer: CFStringTokenizer = CFStringTokenizerCreate(
            kCFAllocatorDefault,
            inputText as CFString,
            CFRangeMake(0, inputText.length),
            kCFStringTokenizerUnitWordBoundary,
            CFLocaleCopyCurrent()
        )

        // 形態素解析した結果を順に得る
        var tokenType: CFStringTokenizerTokenType = CFStringTokenizerGoToTokenAtIndex(tokenizer, 0)
        while tokenType.rawValue != 0 {
            let range = CFStringTokenizerGetCurrentTokenRange(tokenizer)
            let original = inputText.substring(with: NSRange(location: range.location, length: range.length))
            if original.isEnglishSentence {
                outputText.append(original)
            } else if let romaji = CFStringTokenizerCopyCurrentTokenAttribute(tokenizer, kCFStringTokenizerAttributeLatinTranscription) as? NSString {
                // ローマ字をまず得て、そのあとでカタカナにする
                let reading: NSMutableString = romaji.mutableCopy() as! NSMutableString  // swiftlint:disable:this force_cast
                CFStringTransform(reading as CFMutableString, nil, kCFStringTransformLatinKatakana, false)
                outputText.append(reading as String)
            } else {
                // タイ語の文字など扱えない文字が入ってくるとここに来うる
                outputText.append(original)
            }
            tokenType = CFStringTokenizerAdvanceToNextToken(tokenizer)
        }
        return (outputText as String).toHiragana()
    }

    // ユーザが文章を選択した場合、その部分を入力中であるとみなす(再変換)
    @MainActor func userSelectedText(text: String, lengthLimit: Int) {
        self.composingText.stopComposition()
        // 文字がない場合
        if text.isEmpty
            // 文字数が多すぎる場合
            || text.count > lengthLimit
            // httpで始まる場合
            || text.hasPrefix("http")
            // 扱いにくい文字を含む場合
            || text.contains("\n") || text.contains("\r") || text.contains(" ") || text.contains("\t") {
            self.setResult()
            return
        }
        // 過去のログを見て、再変換に利用する
        let ruby = getReadingFromSystemAPI(self.getRubyIfPossible(text: text) ?? text)
        self.composingText.insertAtCursorPosition(ruby, inputStyle: .direct)

        self.isSelected = true
        self.setResult()
    }

    /// 選択を解除した場合、Compositionをリセットする
    @MainActor func userDeselectedText() {
        self.stopComposition()
    }

    /// HaniWord: 英字だけを打っているときの空白 (次候補) は、確定して半角の空白を入れる (Windows 版の english_only_at_boundary)。入れたら true
    @MainActor func commitEnglishWithSpaceIfNeeded() -> [ActionType]? {
        guard !self.isSelected, self.keyboardLanguage == .ja_JP, HaniWordAutoEnglish.isEnabled,
              self.autoEnglish.englishOnlyAtBoundary(composingText: self.composingText) else {
            return nil
        }
        self.autoEnglishSpacedCommit = true
        let actions = self.enter()
        self.autoEnglishSpacedCommit = false
        self.input(text: " ", simpleInsert: true, inputStyle: .direct)
        return actions
    }

    /// HaniWord: 入力中にふつうの空白キー (次候補キーを使わない設定。iPad の版の既定) を押したとき。打ち終えたときの区切りで英字を入れ直し
    /// (べってr → better)、英字だけなら英字のまま確定して半角の空白を入れ、英語の文の続きと知らせる (次候補キーの道と同じ。Windows 版の Space)。
    /// 入れたら確定の動作を返す。nil なら呼び出し側がふつうに空白を入れる (入れ直した字のライブ変換で確定して空白)。
    /// 前は空白キーがふつうの確定だけで、英単語の打ちかけ (べってr) がそのまま確定され、英文を空白で続けても英語の文と数えなかった
    @MainActor func commitWithSpaceKey() -> [ActionType]? {
        guard !self.isSelected, !self.composingText.isEmpty, self.keyboardLanguage == .ja_JP, HaniWordAutoEnglish.isEnabled else {
            return nil
        }
        let before = self.composingText
        let englishOnly = self.autoEnglish.finishForSpace(composingText: &self.composingText, closesTrailingN: !self.modeKActive)
        if self.composingText != before {
            self.setResult()
        }
        guard englishOnly else {
            return nil
        }
        self.autoEnglishSpacedCommit = true
        let actions = self.enter()
        self.autoEnglishSpacedCommit = false
        self.input(text: " ", simpleInsert: true, inputStyle: .direct)
        return actions
    }

    /// HaniWord: 打ち終えの区切りで空白を入れて確定した (英語の句・製品名) ときの、打った列と、「取り消す」で戻したらこの IME の間は分けない並び
    private var spacedCommitUndo: (restore: String, runs: [String])?

    /// HaniWord: 空白を入れて確定したかを覚える (Windows 版の確定直後の Backspace の UndoAutocorrect と同じく、「取り消す」で戻したら同じ並びを分けない)
    @MainActor private func noteSpacedCommit(text: String, restore: String?) {
        guard let restore, text.contains(" ") else {
            self.spacedCommitUndo = nil
            return
        }
        let runs = HaniWordAutoEnglish.spacedPhraseRuns(text: text, raw: restore)
        self.spacedCommitUndo = runs.isEmpty ? nil : (restore, runs)
    }

    /// HaniWord: 直前の確定を取り出す (「取り消す」を出すため。1 度だけ)
    func takeCommitUndo() -> (committed: String, restore: String)? {
        defer { self.lastCommitUndo = nil }
        return self.lastCommitUndo
    }

    /// HaniWord: 候補を選んでいるときに数字を打ったら、確定せずに入力に戻すか (2。 を次候補で選んでから 5 → 2.5。Windows 版と同じ)
    @MainActor func numberContinuesAfterSelection(_ text: String) -> Bool {
        guard !self.isSelected, self.keyboardLanguage == .ja_JP, text.count == 1, let c = text.first, c.isASCII, c.isNumber else {
            return false
        }
        let reading = self.composingText.prefixToCursorPosition().convertTarget
        return HaniWordAutoEnglish.numberContinues(reading: reading, charBefore: self.autoEnglish.charBefore)
    }

    private static let lanesChineseMemoryMB = 80
    private var lanesChinese = true

    /// HaniWord: 入力を始めるとき、アプリの「中国語・韓国語を試す」の画面が出ているかを見る。出ている間だけ、中国語・韓国語を見分ける
    @MainActor private func updateLanesTrial(composingText: ComposingText) {
        guard composingText.isEmpty else {
            return
        }
        let on = HaniWordLanesTrial.isActive(in: SharedStore.userDefaults)
        if on, !self.autoEnglish.lanesOn {
            // 中国語の表は、読む間だけ余分にメモリを使う。残りが少なければ韓国語だけにする
            let left = HaniWordAIStatus.availableMemoryMB()
            self.lanesChinese = left < 0 || left >= Self.lanesChineseMemoryMB
            HaniWordAIStatus.log("lanes on chinese=\(self.lanesChinese) memory_left=\(left)MB")
        }
        self.autoEnglish.setLanes(korean: on, chinese: on && self.lanesChinese, composingText: composingText)
    }

    /// HaniWord: 次候補 (Space)・確定 (Enter) で打ち終えるとき、打ち終えたときの区切りで英字を入れ直し (きょうはとだy → きょうはtoday)、
    /// 末尾の打ちかけの n を ん にする (さいばn → さいばん)。替えたら変換し直して true
    @MainActor func finishAutoEnglish(enter: Bool = false) -> Bool {
        guard !self.isSelected, self.keyboardLanguage == .ja_JP, HaniWordAutoEnglish.isEnabled else {
            return false
        }
        guard self.autoEnglish.finish(composingText: &self.composingText, enter: enter, closesTrailingN: !self.modeKActive) else {
            return false
        }
        self.setResult()
        return true
    }

    @MainActor func setCandidateScroll(_ scroll: HaniWordCandidateScroll) {
        self.candidateScroll = scroll
    }

    /// HaniWord: キーの操作の前の、別の糸の AI の清書の片づけ方
    enum BackgroundRefineEnding {
        /// 終わりを待って画面に入れる (清書の一覧を使う操作)
        case wait
        /// もう終わっていれば入れ、まだなら途中でやめさせる (字を打つ・消すなど。残りの計算を待たせない)
        case applyIfDone
        /// 捨てて、見えている物のまま進む
        case discard
    }

    /// HaniWord: 別の糸の AI の清書を、キーの操作の前に片づける
    @MainActor func finishBackgroundRefine(_ ending: BackgroundRefineEnding) {
        switch ending {
        case .wait:
            self.converterWork.settle()
        case .applyIfDone:
            self.converterWork.settleIfDone()
        case .discard:
            self.converterWork.cancel()
        }
    }

    /// 変換リクエストを送信し、結果をDisplayed Textにも反映する関数
    @MainActor func setResult() {
        self.setResult(stage: .draft)
    }

    /// HaniWord: 候補の一覧の 1 番目が、入力欄の字に合わせて足した物 (最後の 1 字をひらがなにした形) か。次候補はこれを飛ばして選び始める
    @MainActor var startsSelectionAfterFirst: Bool {
        self.softenedFirst != nil && self.shownResults.first?.text == self.softenedFirst
    }

    /// HaniWord: 次候補 (空白) を初めて押したとき、まだ AI で変換していなければ変換する。長い入力は AI の変換を 1 番目に (清書)、
    /// 6 字までの短い入力は見えている辞書の変換を 1 番目に残して AI の変換を 2 番目に混ぜる (Windows 版の live_short_dictionary)
    @MainActor func prepareCandidatesForSelection() {
        @KeyboardSetting(.zenzaiEnable) var zenzaiOn
        guard Self.stagesLiveConversion, zenzaiOn, self.zenzaiUsable(), !self.isSelected, !self.composingText.isEmpty else {
            return
        }
        // HaniWord: アプリが欄を空にしていたら (送信)、前の入力の候補を作らない
        if self.hostClearedField(at: "select") {
            self.discardCompositionAfterHostClear()
            return
        }
        let inputData = self.composingText.prefixToCursorPosition()
        guard self.aiConvertedReading != inputData.convertTarget else {
            return
        }
        if !HaniWordLiveStaging.isShort(inputData.convertTarget) {
            self.setResult(stage: .refine)
            return
        }
        let options = self.getConvertRequestOptions(inputStylePreference: inputData.input.last?.inputStyle, useZenzai: true)
        let started = Date()
        let ai = self.kanaKanjiConverter.requestCandidates(inputData, options: options).mainResults
        HaniWordAIStatus.shared.observe(zenzaiEnabled: true, status: self.kanaKanjiConverter.zenzStatus, elapsed: Date().timeIntervalSince(started))
        self.aiConvertedReading = inputData.convertTarget
        let aiBest = HaniWordCandidates.firstExactReading(ai, reading: inputData.convertTarget) ?? ai.first
        let mixedAI = HaniWordLiveStaging.mixAIBesideDictionary(self.draftResults, ai: aiBest)
        // HaniWord: 2 番目に AI の変換を混ぜたら、大文字小文字のもう一方の形は 3 番目より後ろ (同音語の全文のすぐ後ろ) に戻す (Windows 版の「遅れて来た候補を足したあとも同じ所に戻す」)
        let aiSecond = mixedAI.count > 1 && aiBest.map { mixedAI[1].text == $0.text && mixedAI[0].text != $0.text } == true
        let mixed = HaniWordKaomoji.movingToEnd(self.placingCaseAlternate(mixedAI, keepSecond: aiSecond))
        self.shownResults = mixed
        if let updateResult {
            updateResult { model in
                model.setResults(mixed)
            }
        }
    }

    /// HaniWord: 清書した前のほうを残した仮表示 (後ろだけを辞書で。前のほうの最後の文節をつなぎにする)。使えなければ nil
    @MainActor private func draftKeepingRefinedFront(_ inputData: ComposingText, options: ConvertRequestOptions) -> Candidate? {
        guard let front = self.refinedFront else {
            return nil
        }
        let reading = HaniWordCandidates.katakana(inputData.convertTarget)
        guard reading.hasPrefix(front.reading) else {
            // 前のほうまで消した・直した: 全体を辞書で
            self.refinedFront = nil
            return nil
        }
        guard reading.count > front.reading.count, HaniWordAutoEnglish.pendingRomanTail(of: inputData).isEmpty else {
            return nil
        }
        let frontCount = front.reading.count
        var anchored = inputData
        anchored.prefixComplete(composingCount: .surfaceCount(frontCount - front.anchorReadingCount))
        let anchoredResults = self.kanaKanjiConverter.requestCandidates(anchored, options: options).mainResults
        if let best = HaniWordCandidates.firstExactReading(anchoredResults, reading: anchored.convertTarget),
           let joined = HaniWordLiveStaging.composite(front: front, joined: best, inputCount: inputData.input.count) {
            return joined
        }
        var restInput = inputData
        restInput.prefixComplete(composingCount: .surfaceCount(frontCount))
        // HaniWord: 後ろだけを変換するときも、文の頭でなく前のほうの最後の語の右からつなぐ (変換が済んだら、入力の左の字から決めた品詞に戻す)
        self.kanaKanjiConverter.updateLeftContext(rcid: front.data.last?.rcid)
        let restResults = self.kanaKanjiConverter.requestCandidates(restInput, options: options).mainResults
        self.kanaKanjiConverter.updateLeftContext(rcid: HaniWordCandidates.leftContextRcid(leftText: self.getSurroundingText().leftText))
        guard let restBest = HaniWordCandidates.firstExactReading(restResults, reading: restInput.convertTarget) else {
            return nil
        }
        return HaniWordLiveStaging.composite(front: front, rest: restBest.data, inputCount: inputData.input.count)
    }

    /// HaniWord: 辞書だけの変換を、左の語の品詞からつないで (HaniWordLeftPos.startRcid)、見分け (HaniWordLeftPos.gate) で文頭からの結果と選ぶ。
    /// Windows 版の requestCandidatesFromLeftWordMemo と同じく文頭からの変換を先にし、同じ最初の語で前に「文頭から」に決めていれば左からは変換しない
    @MainActor private func requestCandidatesFromLeftWord(_ input: ComposingText, options: ConvertRequestOptions, leftText: String) -> ConversionResult {
        let start = HaniWordLeftPos.startRcid(leftText: leftText, committed: self.lastCommittedLeft) { key in
            self.leftTailRcid(key, options: options)
        }
        self.kanaKanjiConverter.updateLeftContext(rcid: nil)
        self.leftWordStartUsed = nil
        let bos = self.kanaKanjiConverter.requestCandidates(input, options: options)
        // HaniWord: 左の文脈の記録 (字数と終わりの字の種類・決めた品詞の番号だけ。字そのものは出さない)
        let leftShape = "leftpos len=\(leftText.count) last=\(HaniWordHostEventLog.characterClass(leftText.last)) committed=\(self.lastCommittedLeft.map { leftText.hasSuffix($0.text) } ?? false) start=\(start.map(String.init) ?? "nil") input=\(input.convertTarget.count)"
        guard let start, let bosFirst = HaniWordCandidates.firstExactReading(bos.mainResults, reading: input.convertTarget)?.data.first else {
            HaniWordHostEventLog.note(leftShape + " -> bos")
            return bos
        }
        let key = "\(start)\u{1}\(leftText.suffix(16))\u{1}\(bosFirst.ruby)\u{1}\(bosFirst.lcid)"
        if self.leftWordDecisionMemo[key] == false {
            HaniWordHostEventLog.note(leftShape + " bosLcid=\(bosFirst.lcid) -> bos (memo)")
            return bos
        }
        self.kanaKanjiConverter.updateLeftContext(rcid: start)
        let converted = self.kanaKanjiConverter.requestCandidates(input, options: options)
        guard let first = HaniWordCandidates.firstExactReading(converted.mainResults, reading: input.convertTarget)?.data.first else {
            self.kanaKanjiConverter.updateLeftContext(rcid: nil)
            return self.kanaKanjiConverter.requestCandidates(input, options: options)
        }
        let useLeft = HaniWordLeftPos.gate(leftFirst: (first.lcid, first.ruby, first.value()),
                                           starterConnection: self.kanaKanjiConverter.connectionValue(CIDData.BOS.cid, first.lcid)) {
            (bosFirst.lcid, bosFirst.ruby, bosFirst.value())
        }
        if self.leftWordDecisionMemo.count >= 256 {
            self.leftWordDecisionMemo.removeAll(keepingCapacity: true)
        }
        self.leftWordDecisionMemo[key] = useLeft
        HaniWordHostEventLog.note(leftShape + " bosLcid=\(bosFirst.lcid) leftLcid=\(first.lcid) -> \(useLeft ? "left" : "bos")")
        if useLeft {
            self.leftWordStartUsed = start
            return converted
        }
        // 文頭からの結果を使う。変換器の格子も文頭からの物に戻す (頭の文節を確定するときに、変換器が今の格子を使う)
        self.kanaKanjiConverter.updateLeftContext(rcid: nil)
        return self.kanaKanjiConverter.requestCandidates(input, options: options)
    }

    /// HaniWord: (B) 左の終わりのひらがなの並び・、， を辞書だけで引き、表記がそのままの候補の最後の語の右の品詞 (引けなければ nil)
    @MainActor private func leftTailRcid(_ key: String, options: ConvertRequestOptions) -> Int? {
        if let hit = self.leftTailRcidMemo[key] {
            return hit
        }
        var composing = ComposingText()
        composing.insertAtCursorPosition(key, inputStyle: .direct)
        self.kanaKanjiConverter.updateLeftContext(rcid: nil)
        let rcid = self.kanaKanjiConverter.requestCandidates(composing, options: options).mainResults.first { $0.text == key }?.data.last?.rcid
        self.kanaKanjiConverter.stopComposition()
        if self.leftTailRcidMemo.count >= 512 {
            self.leftTailRcidMemo.removeAll(keepingCapacity: true)
        }
        self.leftTailRcidMemo[key] = rcid
        return rcid
    }

    /// HaniWord: 1 回の変換の頼み (画面の糸で決めて、変換は別の糸でもできる)
    private struct ConversionJob: Sendable {
        var stage: ConversionStage
        var inputData: ComposingText
        var options: ConvertRequestOptions
        var zenzaiOn: Bool
        var staged: Bool
        var useAI: Bool
        var leftText: String
    }

    @MainActor private func setResult(stage: ConversionStage) {
        self.convertAndApply(self.prepareConversion(stage: stage))
    }

    /// 頼みを画面の糸で変換して入れる
    @MainActor private func convertAndApply(_ job: ConversionJob) {
        let started = Date()
        let conversion: ConversionResult
        if job.useAI {
            conversion = self.kanaKanjiConverter.requestCandidates(job.inputData, options: job.options)
        } else {
            // HaniWord: 辞書だけの変換は、左の文脈が文の区切りで終わっていなければ、新しく打ち始めたかなを左の語の品詞からつなぐ
            // (確定した 紙 のあとの にかく を 仁鶴 にしない。HaniWordLeftPos、Windows 版の left_pos と同じ決まり)
            conversion = self.requestCandidatesFromLeftWord(job.inputData, options: job.options, leftText: job.leftText)
        }
        self.applyConversion(conversion, job: job, elapsed: Date().timeIntervalSince(started))
    }

    /// HaniWord: 手が止まったあとの AI の清書。変換だけを別の糸で走らせ、その間も画面 (候補の列を指で送る動き・キーの描画) を止めない。
    /// 答えは、候補の列を送っている間は入れずに待つ。計算の途中で次の字を打ったら、計算をやめさせて待たせない (finishBackgroundRefine)
    @MainActor private func refineInBackground() {
        guard Self.refinesInBackground else {
            self.setResult(stage: .refine)
            return
        }
        let job = self.prepareConversion(stage: .refine)
        guard job.useAI else {
            // 頼みを作り直さない (学習を消す頼みは 1 回しか読めない)
            self.convertAndApply(job)
            return
        }
        // 打ち間違いの調べは同じ変換器を使う。清書を入れたあとに頼み直すので (scheduleTypoCandidate)、画面の糸で待たせない
        self.typoTask?.cancel()
        self.typoTask = nil
        self.kanaKanjiConverter.prepareForBackgroundRequest(job.inputData, options: job.options)
        nonisolated(unsafe) let converter = self.kanaKanjiConverter
        let snapshot = self.composingText
        let cancellation = HaniWordConversionCancellation()
        self.converterWork.start({
            let started = Date()
            let conversion = converter.requestCandidatesInBackground(job.inputData, options: job.options, cancellation: cancellation)
            return (conversion: conversion, elapsed: Date().timeIntervalSince(started))
        }, stop: {
            cancellation.cancel()
        }, heldWhile: { [weak self] in
            self?.candidateScroll.isHeld == true
        }, apply: { [weak self] output in
            guard let self, let conversion = output.conversion, self.composingText == snapshot, !self.isSelected else {
                return
            }
            if self.hostClearedField(at: "refined") {
                self.discardCompositionAfterHostClear()
                return
            }
            self.applyConversion(conversion, job: job, elapsed: output.elapsed)
        })
    }

    @MainActor private func prepareConversion(stage: ConversionStage) -> ConversionJob {
        self.converterWork.cancel()
        self.liveRefineTask?.cancel()
        self.liveRefineTask = nil
        if stage == .draft {
            // 打ったら新しい一覧を先頭から出す
            self.candidateScroll.reset()
        }
        let inputData = composingText.prefixToCursorPosition()
        debug("InputManager.setResult: value to be input", inputData)
        // HaniWord: 段取りがオンで AI の変換を使う設定なら、打つあいだは辞書だけ (AI は手が止まったときと次候補のとき)
        @KeyboardSetting(.zenzaiEnable) var zenzaiOn
        let staged = Self.stagesLiveConversion && zenzaiOn
        let useAI = zenzaiOn && (!staged || stage == .refine) && self.zenzaiUsable()
        let options = self.getConvertRequestOptions(inputStylePreference: inputData.input.last?.inputStyle, useZenzai: useAI)
        debug("InputManager.setResult: options", options)
        // HaniWord: 学習の守りの表を読み終えた直後は、読み終える前に作った格子 (学習の要素を入れていない) を 1 回捨てる (Windows 版と同じ)
        if HaniWordLearningGuard.consumeTablesJustLoaded() {
            self.kanaKanjiConverter.stopComposition()
        }
        // HaniWord: AI の変換 (zenz) を読めたかを、候補欄の印とログ (HANIWORD_ZENZ) に
        if useAI {
            @KeyboardSetting(.zenzaiEffort) var effort
            HaniWordAIStatus.shared.noteWeight(effort == .low ? Self.zenzXsmallWeightURL : Self.zenzSmallWeightURL)
        }
        let leftText = self.getSurroundingText().leftText
        // HaniWord: 短い入力の文頭の下限 (HaniWordShortInput.headRelax) は、新しく打ち始めた所が文や句の始まりのときだけ (文の途中で文頭の値で比べない)
        self.kanaKanjiConverter.haniwordAtSentenceStart = HaniWordLeftPos.endsSentence(leftText)
        if useAI {
            // HaniWord: AI の清書は、英字の語のすぐ後ろから打ち始めた かな だけを 名詞・一般 (1285) の右からつなぐ (a22488d のまま)
            self.kanaKanjiConverter.updateLeftContext(rcid: HaniWordCandidates.leftContextRcid(leftText: leftText))
            HaniWordHostEventLog.note("aileft len=\(leftText.count) last=\(HaniWordHostEventLog.characterClass(leftText.last)) input=\(inputData.convertTarget.count)")
        }
        return ConversionJob(stage: stage, inputData: inputData, options: options, zenzaiOn: zenzaiOn, staged: staged, useAI: useAI, leftText: leftText)
    }

    /// 変換の答えを並べ直し、入力欄と候補欄に入れる
    @MainActor private func applyConversion(_ converted: ConversionResult, job: ConversionJob, elapsed: TimeInterval) {
        let (stage, inputData, options, staged, useAI) = (job.stage, job.inputData, job.options, job.staged, job.useAI)
        var conversion = converted
        if useAI || !job.zenzaiOn {
            HaniWordAIStatus.shared.observe(zenzaiEnabled: job.zenzaiOn, status: self.kanaKanjiConverter.zenzStatus, elapsed: elapsed)
        }
        if useAI {
            self.aiConvertedReading = inputData.convertTarget
            // HaniWord: どちらの計算で何ミリ秒かかったか (数だけ)
            HaniWordAIStatus.log("convert engine=\(HaniWordZenzInferSwitch.isComputing ? "zenzinfer" : "llama") ms=\(Int(elapsed * 1000)) length=\(inputData.convertTarget.count)")
        }
        // HaniWord: 打ちかけの子音が無いときは、打った読みとちょうど同じ読みの候補を 1 番目に (AI の誤り直し・予測で読みの違う候補が
        // 1 番目に来ても、次候補 (空白) で選ぶのは打った読みの変換。誤り直しの候補は 2 番目以降に残る)
        if LiveConversionManager.prefersExactReading && HaniWordAutoEnglish.pendingRomanTail(of: inputData).isEmpty {
            HaniWordCandidates.preferExactReading(&conversion.mainResults, reading: inputData.convertTarget)
        }
        // HaniWord: 辞書に無い語の読みが 接頭詞の お・ご ＋ 別の語 や短い語の細切れの継ぎはぎになった 1 番を、区間ごとに 1 語のカタカナ・かなに
        // (辞書だけの変換だけ。替えた形を 1 番目に、もう一方の表記を 2 番目に、元の 1 番目をその後ろに残す。Windows 版と同じ決まり)
        self.rescuedCandidateTexts = []
        if !useAI, HaniWordUnknownRescue.isEnabled {
            self.insertingUnknownRescue(&conversion.mainResults, inputData: inputData, options: options)
        }
        // HaniWord: かなで書いた語の途中に短い読みを差し込んだら、辞書だけの変換では左のかなとつなげて引き、語の途中ならかなのまま (Windows 版と同じ)
        if !useAI, let kana = self.insertionJoinKana(inputData, restoring: options) {
            HaniWordInsertionJoin.promote(&conversion.mainResults, kana: kana, reading: inputData.convertTarget, inputCount: inputData.input.count)
        } else if let fixed = self.collocChosen(inputData, results: conversion.mainResults, dictionaryOnly: !useAI) {
            // HaniWord: 前後の語との組み合わせの回数で同音の字を選び直した候補を 1 番目に、元の 1 番目を 2 番目に (Windows 版と同じ表と決まり)
            conversion.mainResults.insert(fixed, at: 0)
        }
        // HaniWord (学習の効きすぎの根の直し): 入力の全体が覚えた要素の読みとちょうど同じとき (同じ並びの打ち直し) は、その字の候補を
        // 同じ並びの持ち上げで比べ直して 1 番目に。別の文の一部として出るときは格子の点 (回数で増える小さい持ち上げ) のまま
        if HaniWordAutoEnglish.pendingRomanTail(of: inputData).isEmpty {
            conversion.mainResults = HaniWordLearningLift.promotingExactLearned(conversion.mainResults, reading: inputData.convertTarget)
        }
        // HaniWord: 打ち分けで英字の部分があれば、英字のままの候補を必ず出す (英字だけなら 1 番目。ライブ変換・Enter もその字)
        if self.keyboardLanguage == .ja_JP && HaniWordAutoEnglish.isEnabled {
            HaniWordAutoEnglish.ensureLiteralCandidate(&conversion.mainResults, composingText: inputData)
            // HaniWord: 英字になった所の「かな」「カタカナ」を、英字のままの候補の次に (Windows 版の無変換・F6・F7 の代わり)
            self.autoEnglish.insertKanaAlternatives(&conversion.mainResults, composingText: inputData)
        }
        // HaniWord: 予測 (読みの続きを補う候補) を、頭の文節の別の候補の 3 つ目のすぐ後ろへ (1 番目は動かさない。全文の候補・頭の候補の順は替えない)。
        // 2 番目・3 番目・4 番目に置く決まり (学習・絵文字・もしかして・英字の形) と、一番下に置く顔文字は、このあとにかける
        conversion.mainResults = HaniWordCandidates.placingPredictionsAfterHeads(conversion.mainResults, reading: inputData.convertTarget)
        // HaniWord: 1 番の全文のうち、同音語に替えたときの辞書の道の点の差がいちばん小さい所 1 か所を、その所の同音語 2 つまでに替えた全文を 2・3 番に
        // (Windows 版と同じ決まり。AI ありの一覧は全文が AI の 1 つだけになり、別の同音語の全文が出なかった。同音語は辞書だけで引き、AI はもう 1 回回さない。
        // 学習・絵文字・もしかして・英字の形の 2〜4 番の決まりは、このあとにかける)
        self.homophoneAddedTexts = []
        if useAI || HaniWordHomophoneList.appliesToDictionaryOnly {
            conversion.mainResults = self.insertingHomophoneVariants(conversion.mainResults, inputData: inputData)
        }
        // HaniWord: AI の清書の一覧から消えていた、辞書だけの変換の全文 (区切りや字の書き方が違う形) を、一覧の頭の全文のすぐ後ろに 2 つまで足す
        // (1 番は替えない。同じ読みの物だけが当たる)
        if useAI {
            let converter = self.kanaKanjiConverter
            conversion.mainResults = HaniWordDraftAlternatives.inserting(conversion.mainResults, draft: self.draftResults, reading: inputData.convertTarget,
                                                                         pathValue: { converter.pathValue($0) })
            // HaniWord: 途中までカタカナの全文があれば、その名詞の並びの終わりまでカタカナにした全文を、そのすぐ前に (辞書に無い生き物の名前など)
            conversion.mainResults = HaniWordKatakanaNoun.inserting(conversion.mainResults, reading: inputData.convertTarget)
        }
        // HaniWord: 学習の守りで格子に入れなかった学習の語 (まれな難読語など) を、一覧の 2 番目に (1 番目は変えない。Windows 版と同じ)
        conversion.mainResults = HaniWordLearningGuard.promotingDroppedLearnedCandidates(conversion.mainResults, reading: inputData.convertTarget)
        // HaniWord: 打った読みにちょうど合う絵文字を一覧の 3 番目に (iPad の純正は 2〜3 番目に絵文字を混ぜる。1 番目・2 番目は変えない)
        HaniWordEmojiCandidates.promote(&conversion.mainResults, reading: inputData.convertTarget)
        // HaniWord: 送り仮名の本則の形 (祭り) を許容の形 (祭) より前に。許容の形はすぐ後ろに残す (独り立ちの語だけ、AI ありの道にも)
        conversion.mainResults = HaniWordOkurigana.reordering(conversion.mainResults, reading: HaniWordCandidates.katakana(inputData.convertTarget)) { ruby, word, lcid, rcid in
            self.okuriganaLookup(ruby: ruby, word: word, lcid: lcid, rcid: rcid)
        }
        // HaniWord: 読み間違いの本来の形 (ごちゅう → 御中) を一覧の 4 番目に「もしかして」の注記つきで、読みのゆれ (せろん → 世論) を後ろに (Windows 版と同じ。
        // 並べ直しをみなかけたあとに足すので、4 番目から動かない)
        conversion.mainResults = self.insertingMisreadings(conversion.mainResults, inputData: inputData)
        // HaniWord: 英字の語の大文字小文字のもう一方の形 (表記直しの表の形と打ったままの小文字の形の、頭でない方) を、語だけの候補にして
        // 同音語の全文のすぐ後ろに (無ければ 2 番目。全文の形のもう一方は出さない。1 番目は替えない)
        conversion.mainResults = self.placingCaseAlternate(conversion.mainResults, keepSecond: false)
        // HaniWord: 顔文字 ((^_^;) など・顔文字の追加辞書の行) を交ぜた候補は一覧の一番下に (1 番目に出さない。絵文字の 3 番目の決まりとは別)。
        // 頭の文節の候補 (ライブ変換で頭を確定するときの元) でも同じ
        conversion.mainResults = HaniWordKaomoji.movingToEnd(conversion.mainResults)
        conversion.firstClauseResults = HaniWordKaomoji.movingToEnd(conversion.firstClauseResults)
        // HaniWord: かなで打った所 (英字の打ち分けがローマ字かなとして読んだ所) を、AI の清書や変換が英字に書き替えた候補 (いん → in) は、
        // 1 番目・ライブ変換・次候補の 1 番目にしない (設定「かなで打った所を英字にする」がオフのとき。既定オフ。一覧の後ろには残す)。
        // 英字の打ち分けで英字に決まった所 (表の英単語・打った英字) は今までどおり
        @KeyboardSetting(.haniwordKanaToLatin) var kanaToLatin
        if !kanaToLatin {
            // AI の清書の一覧に変換した全文が無ければ、辞書だけの変換の一覧 (同じ読みの物だけが当たる) から入れる
            conversion.mainResults = HaniWordKanaLatin.keepingRewritesOutOfFirst(conversion.mainResults, composing: inputData, fallback: useAI ? self.draftResults : [])
        }
        // HaniWord: 半角カナの全文 (打った読み全体を半角カナにした候補) は、一覧の本当の最後へ (顔文字より後ろ。1 番目は動かさない)
        conversion.mainResults = HaniWordCandidates.movingHalfwidthKanaToEnd(conversion.mainResults, reading: inputData.convertTarget)
        // HaniWord: 1 番の候補がキーボードで打って出せる記号だけ (スライドの記号・ローマ字の z の組み合わせの記号) の表記で、同じ読みの語の候補があれば、
        // 頭の文節の候補の後ろへ (かっこ → () を 1 番にしない。打って出せない記号 (× ○ など) と、語の候補が無い読みはそのまま)
        conversion.mainResults = HaniWordCandidates.demotingTypableSymbols(conversion.mainResults, reading: inputData.convertTarget, symbols: Self.typableSymbolCharacters)
        // HaniWord: 中国語・韓国語の試し書きの間は、その言語の候補を (ふだんは何もしない)
        if self.keyboardLanguage == .ja_JP {
            self.autoEnglish.insertLaneCandidates(&conversion.mainResults, composingText: inputData)
        }
        var results = conversion
        self.softenedFirst = nil
        if !useAI {
            self.draftResults = results.mainResults
        }

        // 表示を更新する
        if !self.isSelected {
            if liveConversionEnabled {
                let liveConversionText: String
                if staged && stage == .draft, let draft = self.draftKeepingRefinedFront(inputData, options: options) {
                    // HaniWord: 清書した前のほうは残し、後ろだけ辞書で
                    liveConversionText = self.liveConversionManager.setDraft(draft, convertTarget: inputData.convertTarget, firstClauseCandidates: results.firstClauseResults, candidates: results.mainResults)
                    // HaniWord: 候補の一覧の 1 番目も、入力欄に見せた字に合わせる (清書が済むまで食い違って見えていた)
                    results.mainResults = HaniWordLiveStaging.placingLiveFirst(results.mainResults, live: self.liveConversionManager.lastUsedCandidate ?? draft)
                } else {
                    liveConversionText = self.liveConversionManager.updateWithNewResults(inputData, results.mainResults, firstClauseResults: results.firstClauseResults, convertTargetCursorPosition: inputData.convertTargetCursorPosition, convertTarget: inputData.convertTarget)
                    // HaniWord: 最後の 1 字を入力欄でだけひらがなにしたとき (一覧の 1 番目は 青空絵、入力欄は 青空え) も、一覧の 1 番目を入力欄の字に合わせる。
                    // 次候補を初めて押したときは、もとの 1 番目 (青空絵) から選び始める (押す回数は増やさない)
                    if let live = self.liveConversionManager.lastUsedCandidate, let original = self.liveConversionManager.textBeforeSoftening, results.mainResults.first?.text == original {
                        results.mainResults = HaniWordLiveStaging.placingLiveFirst(results.mainResults, live: live)
                        self.softenedFirst = live.text
                    }
                }
                if staged && stage == .refine {
                    // HaniWord: 清書した前のほう (最後の文節を除く) を覚える
                    self.refinedFront = self.liveConversionManager.lastUsedCandidate.flatMap(HaniWordLiveStaging.front(of:))
                }
                self.displayedTextManager.updateComposingText(composingText: self.composingText, newLiveConversionText: liveConversionText)
            } else {
                self.displayedTextManager.updateComposingText(composingText: self.composingText, newLiveConversionText: nil)
            }
        }

        // HaniWord: 手が止まって 200ms で AI が清書する (6 字までの短い入力・打ちかけの子音があるときはしない)
        if staged && stage == .draft && !self.isSelected && !inputData.isEmpty
            && !HaniWordLiveStaging.isShort(inputData.convertTarget)
            && HaniWordAutoEnglish.pendingRomanTail(of: inputData).isEmpty {
            let snapshot = self.composingText
            self.liveRefineTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: HaniWordLiveStaging.refineDelayNanoseconds)
                // 候補の列を送っている間は始めない (選んだ候補の確定を、清書の終わりまで待たせない)
                await self?.candidateScroll.settled()
                guard let self, !Task.isCancelled, self.composingText == snapshot, !self.isSelected else {
                    return
                }
                // HaniWord: 待つ間にアプリが欄を空にしていたら (送信)、清書を空の欄に書き戻さずに入力を捨てる
                if self.hostClearedField(at: "refine") {
                    self.discardCompositionAfterHostClear()
                    return
                }
                self.refineInBackground()
            }
        }

        self.shownResults = results.mainResults
        // HaniWord: 手が止まったら、隣のキーの打ち間違いの候補を調べる (同じ打った列で一覧を作り直したときは、調べた候補を混ぜ直す)
        self.scheduleTypoCandidate()
        let shown = self.shownResults
        if let updateResult {
            updateResult { model in
                model.setResults(shown)
                model.resetSupplementaryCandidates()
            }
            if inputData.convertTarget == "えもじ", #available(iOS 26, *) {
                self.triggerFoundationModelEmojiSuggestion(for: inputData)
            }
            if liveConversionEnabled, Self.typoLeadingCandidate == nil, let firstClause = self.liveConversionManager.candidateForCompleteFirstClause() {
                debug("InputManager.setResult: Complete first clause", firstClause)
                self.complete(candidate: firstClause, byUser: false)
            }
        }
    }
}

struct EmojiTabShortcutCandidate: ResultViewItemData {
    let systemImageName: String
    let accessibilityLabel: String
    var inputable: Bool { true }
    var label: ResultViewItemLabelStyle { .systemImage(name: systemImageName, accessibilityLabel: accessibilityLabel) }
    #if DEBUG
    func getDebugInformation() -> String { "EmojiTabShortcutCandidate" }
    #endif
    init(systemImageName: String = "ellipsis.circle", accessibilityLabel: String = "絵文字キーボードを開く") {
        self.systemImageName = systemImageName
        self.accessibilityLabel = accessibilityLabel
    }
}

@available(iOS 26, *)
private extension InputManager {
    func rendersAsSingleGlyph(_ s: String, font: UIFont = .systemFont(ofSize: 17)) -> Bool {
        let attr = NSAttributedString(string: s, attributes: [.font: font])
        let line = CTLineCreateWithAttributedString(attr as CFAttributedString)
        let runs = CTLineGetGlyphRuns(line) as? [CTRun] ?? []
        var glyphCount = 0
        for run in runs {
            glyphCount += CTRunGetGlyphCount(run)
        }
        return glyphCount == 1
    }

    @Generable
    struct EmojiSuggestion {
        @Guide(description: "Emoji Suggestions for the given context. Give 1-5 suggestions. Each suggestion must be a single character.")
        var emojis: [String]
    }

    @MainActor
    private func triggerFoundationModelEmojiSuggestion(for inputData: ComposingText) {
        let leftContext = self.getSurroundingText().leftText.trimmingCharacters(in: .whitespacesAndNewlines)
        let contextSnippet = String(leftContext.suffix(120))
        @KeyboardSetting(.additionalSystemDictionarySetting) var additionalSystemDictionarySetting
        let emojiDenylist = additionalSystemDictionarySetting.systemDictionarySettings[.emoji]?.denylist ?? []
        Task { [weak self] in
            guard let self else { return }
            let model = SystemLanguageModel(useCase: .general)
            guard model.isAvailable else {
                debug("Model is not available in this context.", model.availability)
                return
            }
            let session = LanguageModelSession(
                model: model,
                instructions: "You are an emoji recommendation engine. Read the provided CONTEXT and suggest 1-5 emojis that best match the overall meaning, tone, or sentiment. Reply with only emoji characters separated by spaces."
            )
            guard !contextSnippet.isEmpty else {
                debug("FoundationModels skipped", "empty context")
                return
            }
            let finalPrompt = "context: \(contextSnippet)"
            let response = session.streamResponse(to: finalPrompt, generating: EmojiSuggestion.self)
            do {
                for try await partiallyGenerated in response {
                    debug("FoundationModels partial", partiallyGenerated)
                }
                let collected = try await response.collect()
                let filteredEmojis: [String] = collected.content.emojis
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { emoji in
                        if emoji.count != 1 {
                            return false
                        }
                        if emojiDenylist.contains(emoji) {
                            return false
                        }
                        if emoji.unicodeScalars.contains(where: { scalar in
                            emojiDenylist.contains(String(scalar))
                        }) {
                            return false
                        }
                        if !self.rendersAsSingleGlyph(emoji) {
                            return false
                        }
                        return true
                    }
                guard !filteredEmojis.isEmpty else { return }
                var candidates: [any ResultViewItemData] = filteredEmojis.uniqued().prefix(5).map { Self.makeEmojiCandidate(from: $0, composingCount: .surfaceCount(inputData.convertTargetCursorPosition)) }
                let shortcut = EmojiTabShortcutCandidate()
                candidates.append(shortcut)
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    guard self.composingText.convertTarget == inputData.convertTarget,
                          self.composingText.convertTargetCursorPosition == inputData.convertTargetCursorPosition else {
                        debug("FoundationModels skipped", "stale context")
                        return
                    }
                    self.updateResult? { model in
                        model.setSupplementaryCandidates(candidates)
                    }
                }
            } catch {
                debug("FoundationModels error", error)
            }
        }
    }

    private static func makeEmojiCandidate(from text: String, composingCount: ComposingCount) -> Candidate {
        Candidate(
            text: text,
            value: -1,
            composingCount: composingCount,
            lastMid: MIDData.一般.mid,
            data: [
                DicdataElement(
                    word: text,
                    ruby: "えもじ",
                    cid: CIDData.記号.cid,
                    mid: MIDData.一般.mid,
                    value: -1
                ),
            ],
            actions: [],
            inputable: true,
            isLearningTarget: false
        )
    }
}

extension Candidate: @retroactive ResultViewItemData {
    public var label: ResultViewItemLabelStyle { .text(self.text) }
    /// HaniWord: 隣のキーの打ち間違いの候補 (候補欄に「直」の印)
    public var typoMark: Bool { InputManager.typoMarkedCandidates.contains(self) }
    public var typoLeads: Bool { InputManager.typoLeadingCandidate == self }
    /// HaniWord: 読み間違いの本来の形の候補の注記 (「もしかして: 正しい読み」。候補欄に「読」の印、長押しの一覧に全文)
    public var misreadingNote: String? {
        let stored = InputManager.misreadingNotes
        guard !stored.notes.isEmpty, HaniWordCandidates.reading(of: self) == stored.ruby else {
            return nil
        }
        return stored.notes[self.text]
    }
    #if DEBUG
    public func getDebugInformation() -> String {
        "Candidate(text: \(self.text), value: \(self.value), data: \(self.data.debugDescription))"
    }
    #endif
}

extension CompleteAction {
    var action: ActionType {
        switch self {
        case .moveCursor(let value):
            return .moveCursor(value)
        }
    }
}

extension ReplacementCandidate: @retroactive ResultViewItemData {
    public var label: ResultViewItemLabelStyle { .text(self.text) }
}

extension TextReplacer.SearchResultItem: @retroactive ResultViewItemData {
    public var label: ResultViewItemLabelStyle { .text(self.text) }
}

// TextReplacerがprintされると非常に長大なログが発生して支障があるため
extension TextReplacer: @retroactive CustomStringConvertible {
    public var description: String {
        "TextReplacer(emojiSearchDict: [...], emojiGroups: [...], nonBaseEmojis: [...])"
    }
}

// MARK: - HaniWord: 隣のキーの打ち間違いの候補と、利用者の打鍵への合わせ
extension InputManager {
    /// 手が止まってから打ち間違いの候補を調べるまで (AI の清書と同じ 200ms の少し後)
    static let typoDelayNanoseconds: UInt64 = HaniWordLiveStaging.refineDelayNanoseconds + 30_000_000

    /// 読めない所を置き換え・入れ替えで直した替え方に 2 番目との差の決まりをかけ、表の英単語に決まった所の字を替える替え方を作らない
    static let typoReadableGuards = true

    @MainActor static var typoCandidatesEnabled: Bool {
        @KeyboardSetting(.haniwordNeighborKeyCandidates) var enabled
        return enabled
    }

    @MainActor static var touchAdaptationEnabled: Bool {
        @KeyboardSetting(.haniwordTouchAdaptation) var enabled
        return enabled
    }

    /// 利用者の打鍵への合わせの置き場 (キーボードの拡張の Library/HaniWord。端末の外へは出さない)
    static var touchAdaptationURL: URL? {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first?
            .appendingPathComponent("HaniWord", isDirectory: true)
            .appendingPathComponent("touch_adaptation.json")
    }

    /// 1 字入れたあとに呼ぶ。打った列 (autoEnglish.typed) に足した打鍵に、触れた位置を結びつける
    @MainActor func noteTypoKeystroke(touch: HaniWordTouchRecorder.Touch?, startsComposition: Bool) {
        if startsComposition {
            // 前の確定の打鍵は消されなかったので、利用者の打鍵への合わせに足す
            self.foldPendingAdaptation()
            self.typoTouches = []
            self.typoTimes = []
        }
        guard self.keyboardLanguage == .ja_JP, self.autoEnglish.valid else {
            self.typoTouches = []
            self.typoTimes = []
            return
        }
        let count = self.autoEnglish.typed.count
        if self.typoTouches.count > count {
            self.typoTouches = Array(self.typoTouches.prefix(count))
        }
        if self.typoTimes.count > count {
            self.typoTimes = Array(self.typoTimes.prefix(count))
        }
        while self.typoTimes.count < count {
            let isLast = self.typoTimes.count == count - 1
            self.typoTimes.append(isLast ? touch?.time : nil)
        }
        if let touch {
            self.typoLandscape = touch.landscape
        }
        while self.typoTouches.count < count {
            let isLast = self.typoTouches.count == count - 1
            self.typoTouches.append(isLast ? touch.map { HaniWordTouchPoint(dx: $0.dx, dy: $0.dy) } : nil)
        }
    }

    /// 確定の前に呼ぶ。打ち間違いの候補を選んだなら、英字の判定に直した列を渡す。利用者の確定で入力を全部確定したなら、
    /// 打鍵の触れた位置を「確定したがまだ消されていない打鍵」として控える (次の入力が始まったら利用者の打鍵への合わせに足す)
    @MainActor func prepareCommitForTypo(candidate: Candidate, byUser: Bool, consumesAll: Bool) {
        var keys = Array(self.autoEnglish.typed)
        // 打鍵の間の時間は、打ち間違いの候補を選ばなかった確定だけ (ふだんの打鍵の分布)
        let intervals = HaniWordKeyTiming.intervals(typed: self.autoEnglish.typed, times: self.typoTimes)
        var usedTypo = false
        var usedDouble = false
        // 直した読みのほかの変換 (同音語など) を選んだときも、直しを使ったのと同じに扱う
        let usesCorrectedReading = self.typoChoice.map { candidate == $0.candidate || $0.choice.others.contains(candidate) } ?? false
        if let typo = self.typoChoice, usesCorrectedReading, self.autoEnglish.typed == typo.typed {
            usedTypo = true
            self.autoEnglish.overrideTyped(typo.choice.alternative.typed)
            // 入れ替えの型は、どの打鍵もそのキーを押していたので、打鍵への合わせは打った列のまま
            if typo.choice.alternative.kind == .substitution {
                keys = Array(typo.choice.alternative.typed)
            }
            usedDouble = typo.choice.alternative.kind == .double
        } else if let typo = self.typoChoice, let second = typo.choice.runnerUp, candidate == second.candidate, self.autoEnglish.typed == typo.typed {
            usedTypo = true
            self.autoEnglish.overrideTyped(second.alternative.typed)
            if second.alternative.kind == .substitution {
                keys = Array(second.alternative.typed)
            }
        }
        // 1 番目に出した直し: 使われたら、確定の取り消しに備えて打った列を控える。ほかの候補で全部を確定したら、その列ではもう 1 番目にしない
        if Self.typoLeadingCandidate != nil, let typo = self.typoChoice, byUser, consumesAll {
            self.committedLeadingTyped = usesCorrectedReading ? typo.typed : nil
            if !usedTypo {
                self.keepTyped(typo.typed)
            }
        }
        guard byUser, consumesAll, !usedDouble, self.autoEnglish.valid, Self.touchAdaptationEnabled, keys.count == self.typoTouches.count else {
            self.pendingAdaptation = []
            self.pendingIntervals = []
            return
        }
        self.pendingIntervals = usedTypo ? [] : intervals
        let landscape = self.typoLandscape
        self.pendingAdaptation = zip(keys, self.typoTouches).compactMap { key, touch in
            guard let touch, key.isASCII, key.isLetter else {
                return nil
            }
            return (key: key, touch: touch, landscape: landscape)
        }
    }

    @MainActor func resetTypoCandidate() {
        self.typoTask?.cancel()
        self.typoTask = nil
        self.typoTwoTask?.cancel()
        self.typoTwoTask = nil
        self.typoPlainResults = []
        self.typoChoice = nil
        self.typoCheckedTyped = nil
        self.typoCheckLimited = false
        self.shownResults = []
        Self.typoMarkedCandidates = []
        Self.typoLeadingCandidate = nil
    }

    /// 変換し直したあとに呼ぶ。打った列が替わっていれば、手が止まってから調べる
    @MainActor func scheduleTypoCandidate() {
        self.typoTask?.cancel()
        self.typoTask = nil
        let typed = self.autoEnglish.typed
        if self.typoCheckedTyped != typed {
            self.typoTwoTask?.cancel()
            self.typoTwoTask = nil
            self.typoChoice = nil
            Self.typoMarkedCandidates = []
            Self.typoLeadingCandidate = nil
        } else if let typo = self.typoChoice {
            self.mergeTypo(typo.candidate, update: false)
            return
        }
        guard Self.typoCandidatesEnabled, !self.isSelected, !self.composingText.isEmpty, self.keyboardLanguage == .ja_JP, self.typoCheckedTyped != typed else {
            return
        }
        let snapshot = self.composingText
        self.typoTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.typoDelayNanoseconds)
            // 候補の列を送っている間は調べない (一覧を替えない)
            await self?.candidateScroll.settled()
            guard let self, !Task.isCancelled, self.composingText == snapshot, !self.isSelected else {
                return
            }
            // HaniWord: 待つ間にアプリが欄を空にしていたら (送信)、候補を空の欄の入力に混ぜずに入力を捨てる
            if self.hostClearedField(at: "typo") {
                self.discardCompositionAfterHostClear()
                return
            }
            self.applyTypoCandidate(atSpace: false)
        }
    }

    /// 次候補 (空白) を初めて押したとき、選ぶ前に調べる (手が止まる前に押したとき)
    @MainActor func applyTypoCandidateNow() {
        self.typoTask?.cancel()
        self.typoTask = nil
        // 候補を選び始めたあとに一覧を替えない
        self.typoTwoTask?.cancel()
        self.typoTwoTask = nil
        self.applyTypoCandidate(atSpace: true)
    }

    /// 打った列の 1 字を隣のキーに替えた列を最大 4 つ、辞書だけで変換して比べ、十分よい 1 つを候補欄の 2 番目に「直」の印つきで混ぜる
    /// atSpace: 次候補 (空白) のときか。手が止まったとき (false) は、打ちかけの所を替える・そこに足す替え方を外す
    @MainActor func applyTypoCandidate(atSpace: Bool = false) {
        guard Self.typoCandidatesEnabled, !self.isSelected, self.keyboardLanguage == .ja_JP, HaniWordAutoEnglish.isEnabled,
              self.autoEnglish.valid, self.autoEnglish.lanes == nil, !self.composingText.isEmpty, self.composingText.isAtEndIndex else {
            return
        }
        let typed = self.autoEnglish.typed
        guard typed.count >= 2, typed.count <= 32 else {
            return
        }
        // 手が止まったときに打ちかけの所を外して調べた列は、次候補のときに外さずに調べ直す
        // (読みの自然さの調べが途中だったときも)
        if self.typoCheckedTyped == typed, !(atSpace && (self.typoCheckLimited || self.typoReadingPending)) {
            if let typo = self.typoChoice, atSpace, typo.choice.unrefined != nil {
                self.refineTypo(typo.choice, typed: typed, atSpace: true)
            } else if let typo = self.typoChoice {
                self.mergeTypo(typo.candidate, update: true, live: !atSpace)
            }
            return
        }
        self.typoCheckedTyped = typed
        self.typoReadingPending = false
        self.typoChoice = nil
        // HaniWord: 手が止まったときは、打ちかけの所 (最後の、まだかなにならない子音のまとまり) を替える・そこに足す替え方を作らない
        // (打っている途中の …nik を …にい に崩す直を出さない。1 打抜けの調べ 2 の決まりで選んだ形 P)。次候補のときは今までどおり
        let pendingTail = atSpace ? "" : HaniWordAutoEnglish.pendingRomanTail(of: self.composingText)
        self.typoCheckLimited = !pendingTail.isEmpty
        let bias = Self.touchAdaptationEnabled ? self.loadTouchAdaptation().bias(landscape: self.typoLandscape) : [:]
        let model = HaniWordSpatialModel.standard(landscape: self.typoLandscape, bias: bias)
        let touches = self.typoTouches.count == typed.count ? self.typoTouches : []
        // 1 打抜けた打ち方の替え方: 英字の打ち分けで英字に決まった字の後ろには足さない (入力中の字と打った列が 1 字ずつ合わなければ、英字があるときは足さない)
        let input = self.composingText.input
        let insertable: [Bool]? = input.count == typed.count
            ? input.map { element in
                guard case let .character(c) = element.piece else {
                    return false
                }
                return !(element.inputStyle == .direct && c.isASCII && c.isLetter)
            }
            : nil
        let insertion = !self.modeKActive && (insertable != nil || !self.autoEnglish.englishActive)
        let times = self.typoTimes.count == typed.count ? self.typoTimes : []
        let timing = Self.touchAdaptationEnabled ? self.loadTouchAdaptation().timing : nil
        // 打った 、 も、隣の字のキー (m・k・l) の押し外しの元にする
        var alternatives = HaniWordTypo.alternatives(typed: typed, touches: touches, model: model, insertion: insertion, insertable: insertable, times: times, timing: timing,
                                                     punctuation: true)
        var knownLatin: [Bool]?
        if Self.typoReadableGuards, input.count == typed.count {
            // 表の英単語に決まった所 (python・excel など) の字は替えない
            let elements: [(character: Character?, directLatin: Bool)] = input.map { element in
                guard case let .character(c) = element.piece else {
                    return (nil, false)
                }
                return (c, element.inputStyle == .direct && c.isASCII && c.isLetter)
            }
            let protected = HaniWordTypo.knownLatinMask(elements, known: HaniWordAutoEnglish.isKnownLatinWord)
            alternatives = HaniWordTypo.excludingProtected(alternatives, original: typed, protected: protected)
            knownLatin = protected
        }
        alternatives = HaniWordTypo.excludingPendingTail(alternatives, typedCount: typed.count, tail: pendingTail)
        guard !alternatives.isEmpty || insertion else {
            return
        }
        var options = self.getConvertRequestOptions(inputStylePreference: .roman2kana, useZenzai: false)
        // 変換器の打ち間違いの直し (ぐら → くら など) は重ねない
        options.typoCorrectionMode = .disabled
        let started = Date()
        // 英字の語を含む入力では、替えた列もキーボードと同じく英字の打ち分けに通した入力にして比べる (英字に決まった所は英字の要素のまま。
        // 前はローマ字かなの入力にしていたので英字の語の所が崩れ、どの替え方も「英字が残る」で落ちていた)。英字の語が無い入力は今までどおり
        var composedInputs: [String: ComposingText] = [:]
        // 次候補で ん にした末尾の n は、替えた列でも ん として比べる (読めずに残った字と数えない)
        let englishActive = self.autoEnglish.englishActive
        let closesTrailingN = atSpace && typed.hasSuffix("n") && !self.modeKActive
        let composer: ((String) -> ComposingText)? = englishActive || closesTrailingN ? { keys in
            if let hit = composedInputs[keys] {
                return hit
            }
            var composed = (englishActive ? HaniWordAutoEnglish.composingThroughPlan(keys, englishActive: true) : nil) ?? HaniWordTypo.composing(keys)
            if closesTrailingN {
                HaniWordAutoEnglish.closeTrailingN(of: &composed)
            }
            composedInputs[keys] = composed
            return composed
        } : nil
        // 替えた列ごとの変換の一覧 (自信が強いときに、直した読みの候補だけを並べるのに使う)
        var converted: [String: (reading: String, results: [Candidate])] = [:]
        let convert: (String) -> Candidate? = { keys in
            // ふつうの入力と同じ形で入力中の字にする (- のキーは ー。英字の語を含む入力は英字の打ち分けに通す)
            let composing = composer?(keys) ?? HaniWordTypo.composing(keys)
            let results = self.kanaKanjiConverter.requestCandidates(composing, options: options).mainResults
            converted[keys] = (composing.convertTarget, results)
            return HaniWordCandidates.firstExactReading(results, reading: composing.convertTarget) ?? results.first
        }
        // 調べる時間は 150ms まで (読みの近い替え方から順に調べ、過ぎたら残りはやめる)
        var choice = HaniWordTypo.choose(original: typed, alternatives: alternatives, deadline: started.addingTimeInterval(0.15),
                                         readableMargin: Self.typoReadableGuards ? HaniWordTypo.insertionMargin : nil, composer: composer, convert: convert)
        // 読めずに残った所が 2 か所あり、1 か所の替え方で直らないときは、2 か所に 1 字ずつ足す形も比べる
        if choice == nil, insertion {
            choice = HaniWordTypo.choosePair(original: typed, insertable: insertable, deadline: started.addingTimeInterval(0.3), composer: composer, convert: convert)
            if HaniWordTypo.touchesPendingTail(choice, tail: pendingTail) {
                choice = nil
            }
        }
        // 変換器の格子を今の入力に戻す (頭の文節だけを確定するときに、変換器が今の入力の格子を使う)
        _ = self.kanaKanjiConverter.requestCandidates(self.composingText.prefixToCursorPosition(), options: self.getConvertRequestOptions(inputStylePreference: .roman2kana, useZenzai: false))
        debug("HaniWord typo: \(alternatives.count) alternatives in \(Int(Date().timeIntervalSince(started) * 1000)) ms, chose \(choice != nil)")
        if let chosen = choice, chosen.confident, let list = converted[chosen.alternative.typed] {
            choice?.others = HaniWordTypo.otherConversions(list.results, reading: list.reading, chosen: chosen.candidate)
            // 打っている間に清書しない長さの読みは、直しも辞書の変換のまま出す
            if !self.keptTyped.contains(typed), !HaniWordLiveStaging.isShort(list.reading) {
                choice?.unrefined = composer?(chosen.alternative.typed) ?? HaniWordTypo.composing(chosen.alternative.typed)
            }
        }
        if let choice {
            self.refineTypo(choice, typed: typed, atSpace: atSpace)
        }
        // 1 か所の直しの自信が強ければ、それで決まり (2 つの形の方がよく見えた列でも、正しいのは 1 か所の方だった)
        guard choice?.confident != true else {
            return
        }
        // 読めない字が残っていれば、打ち間違いが 2 つある形も続けて比べる (手が止まったときだけ。次候補では待たせない)
        let searchTwo: @MainActor () -> Void = { [weak self] in
            if !atSpace {
                self?.searchTwoTypos(typed: typed, touches: touches, model: model, knownLatin: knownLatin, one: choice)
            }
        }
        // 辞書の点で決まらない列 (読めてしまう打ち間違い・入れ替わり・打ち忘れ) は、読みの自然さでも比べる
        if !self.searchByReading(typed: typed, touches: touches, model: model, times: times, timing: timing, knownLatin: knownLatin, pendingTail: pendingTail, composer: composer,
                                 one: choice, atSpace: atSpace, otherwise: searchTwo) {
            searchTwo()
        }
    }

    /// 替え方を広く出し、読みの自然さ (HaniWordTypoReading) でよい 1 つがあれば、その読みを AI で変換して 1 番目 (自信が強くなければ 2 番目) に出す。
    /// 手が止まったときは別の糸で計算し (次の字を打ったらやめる)、次候補のときは答えを待つ。無ければ otherwise を呼ぶ。調べない列なら false
    @MainActor private func searchByReading(typed: String, touches: [HaniWordTouchPoint?], model: HaniWordSpatialModel, times: [Date?], timing: HaniWordKeyTiming?, knownLatin: [Bool]?,
                                            pendingTail: String, composer: ((String) -> ComposingText)?, one: HaniWordTypoChoice?, atSpace: Bool, otherwise: @escaping @MainActor () -> Void) -> Bool {
        @KeyboardSetting(.zenzaiEnable) var zenzaiOn
        guard zenzaiOn, self.zenzaiUsable(), !self.keptTyped.contains(typed), HaniWordTypoReading.typedRange.contains(typed.count) else {
            return false
        }
        let candidates = HaniWordTypoReading.alternatives(typed: typed, touches: touches, model: model, times: times, timing: timing, protected: knownLatin, pendingTail: pendingTail)
        guard !candidates.isEmpty else {
            return false
        }
        var list = HaniWordTypoReading.EntryList(original: self.composingText.convertTarget)
        guard !atSpace, Self.refinesInBackground else {
            // 次候補を待たせすぎない (起きやすい順に並んでいるので、残りは比べない)
            let started = Date()
            for candidate in candidates where Date().timeIntervalSince(started) < Self.typoComposingLimit {
                list.add(candidate, input: composer?(candidate.typed) ?? HaniWordTypo.composing(candidate.typed))
            }
            return self.startReadingSearch(list, typed: typed, composer: composer, one: one, atSpace: atSpace, otherwise: otherwise)
        }
        // 替えた列の入力の組み立ては画面の糸でしかできない (英字の打ち分けが入力の左の字を覚えている) ので、数ミリ秒ごとに打鍵と描画へ譲る
        let snapshot = self.composingText
        self.typoReadingPending = true
        self.typoTwoTask?.cancel()
        self.typoTwoTask = Task { @MainActor [weak self] in
            var resumed = Date()
            for candidate in candidates {
                if Date().timeIntervalSince(resumed) > 0.004 {
                    try? await Task.sleep(nanoseconds: 1_000_000)
                    await self?.candidateScroll.settled()
                    guard let self, !Task.isCancelled, self.composingText == snapshot, self.autoEnglish.typed == typed, !self.isSelected else {
                        return
                    }
                    resumed = Date()
                }
                list.add(candidate, input: composer?(candidate.typed) ?? HaniWordTypo.composing(candidate.typed))
            }
            guard let self, !Task.isCancelled, self.composingText == snapshot, self.autoEnglish.typed == typed, !self.isSelected else {
                return
            }
            self.typoReadingPending = false
            if !self.startReadingSearch(list, typed: typed, composer: composer, one: one, atSpace: atSpace, otherwise: otherwise) {
                otherwise()
            }
        }
        return true
    }

    /// 次候補のとき、替えた列の入力を組み立てる時間の上限
    static let typoComposingLimit: TimeInterval = 0.1

    /// 次候補のとき、読みの自然さの計算を待つ時間の上限
    static let typoReadingLimit: TimeInterval = 0.4

    /// 集めた替え方 list の読みの自然さを計算し、よい 1 つを AI で変換して 1 番目か 2 番目に出す。比べる物が無ければ false
    @MainActor private func startReadingSearch(_ list: HaniWordTypoReading.EntryList, typed: String, composer: ((String) -> ComposingText)?, one: HaniWordTypoChoice?, atSpace: Bool,
                                               otherwise: @escaping @MainActor () -> Void) -> Bool {
        let entries = list.entries
        let inputs = list.inputs
        guard !entries.isEmpty else {
            return false
        }
        let alternatives = entries.map { HaniWordReadingAlternative(reading: $0.reading, prior: $0.alternative.spatial + $0.alternative.timing) }
        let reading = self.composingText.convertTarget
        let containsLatin = self.autoEnglish.englishActive
        var options = self.getConvertRequestOptions(inputStylePreference: .roman2kana, useZenzai: true)
        options.typoCorrectionMode = .disabled
        options.requireJapanesePrediction = .disabled
        options.requireEnglishPrediction = .disabled
        self.kanaKanjiConverter.updateLeftContext(rcid: HaniWordCandidates.leftContextRcid(leftText: self.getSurroundingText().leftText))
        nonisolated(unsafe) let converter = self.kanaKanjiConverter
        let request = options
        let search: @Sendable (HaniWordConversionCancellation?) -> (chosen: HaniWordTypoReading.Choice, input: ComposingText, results: [Candidate])? = { cancellation in
            guard let gains = converter.readingGains(typed: reading, alternatives: alternatives, limit: HaniWordTypoReading.evaluated, floor: HaniWordTypoReading.floor, options: request, cancellation: cancellation),
                  let chosen = HaniWordTypoReading.choose(entries, gains: gains, containsLatin: containsLatin),
                  let index = entries.firstIndex(of: chosen.entry),
                  let conversion = converter.requestCandidatesInBackground(inputs[index], options: request, cancellation: cancellation) else {
                return nil
            }
            return (chosen, inputs[index], conversion.mainResults)
        }
        let show: @MainActor ((chosen: HaniWordTypoReading.Choice, input: ComposingText, results: [Candidate])?) -> Void = { [weak self] found in
            guard let self else {
                return
            }
            guard let found else {
                otherwise()
                return
            }
            guard let candidate = HaniWordCandidates.firstExactReading(found.results, reading: found.input.convertTarget),
                  HaniWordTypoReading.accepts(candidate, for: found.chosen, original: typed, composer: composer) else {
                // 変換器の格子を今の入力に戻す (applyTypoCandidate と同じ)
                _ = self.kanaKanjiConverter.requestCandidates(self.composingText.prefixToCursorPosition(), options: self.getConvertRequestOptions(inputStylePreference: .roman2kana, useZenzai: false))
                otherwise()
                return
            }
            // 辞書の点で選んだ直しをもう 2 番目に出していたら、入れる前の一覧に入れ直す
            if one != nil {
                self.shownResults = self.typoPlainResults
            }
            self.showRefinedTypo(found.chosen.typo(candidate), results: found.results, input: found.input, typed: typed, live: !atSpace)
        }
        guard !atSpace, Self.refinesInBackground else {
            // 次候補を待たせすぎない
            let limit = HaniWordConversionCancellation()
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + Self.typoReadingLimit) {
                limit.cancel()
            }
            show(search(limit))
            return true
        }
        let snapshot = self.composingText
        let cancellation = HaniWordConversionCancellation()
        self.typoReadingPending = true
        self.converterWork.start({
            search(cancellation)
        }, stop: {
            cancellation.cancel()
        }, heldWhile: { [weak self] in
            self?.candidateScroll.isHeld == true
        }, apply: { [weak self] found in
            guard let self, self.composingText == snapshot, self.autoEnglish.typed == typed, !self.isSelected else {
                return
            }
            self.typoReadingPending = false
            if self.hostClearedField(at: "typo4") {
                self.discardCompositionAfterHostClear()
                return
            }
            show(found)
        })
        return true
    }

    /// 直しを一覧に入れる。自信が強くて 1 番目に出す直しは、その前に、直した読みを AI でも変換する (設定で AI を使うとき)。
    /// 手が止まったときは別の糸で変換し (清書と同じ。次の字を打ったらやめる)、次候補のときは答えを待つ
    @MainActor private func refineTypo(_ choice: HaniWordTypoChoice, typed: String, atSpace: Bool) {
        @KeyboardSetting(.zenzaiEnable) var zenzaiOn
        guard let input = choice.unrefined, zenzaiOn, self.zenzaiUsable() else {
            self.showTypo(choice, typed: typed, live: !atSpace)
            return
        }
        var options = self.getConvertRequestOptions(inputStylePreference: .roman2kana, useZenzai: true)
        options.typoCorrectionMode = .disabled
        options.requireJapanesePrediction = .disabled
        options.requireEnglishPrediction = .disabled
        self.kanaKanjiConverter.updateLeftContext(rcid: HaniWordCandidates.leftContextRcid(leftText: self.getSurroundingText().leftText))
        guard !atSpace, Self.refinesInBackground else {
            let results = self.kanaKanjiConverter.requestCandidates(input, options: options).mainResults
            self.showRefinedTypo(choice, results: results, input: input, typed: typed, live: !atSpace)
            return
        }
        // 答えが来る前に次候補・確定になっても、直しがあることは分かるようにしておく (一覧にはまだ入れない)
        self.typoChoice = (typed: typed, choice: choice, candidate: choice.candidate)
        self.kanaKanjiConverter.prepareForBackgroundRequest(input, options: options)
        nonisolated(unsafe) let converter = self.kanaKanjiConverter
        let snapshot = self.composingText
        let request = options
        let cancellation = HaniWordConversionCancellation()
        self.converterWork.start({
            converter.requestCandidatesInBackground(input, options: request, cancellation: cancellation)
        }, stop: {
            cancellation.cancel()
        }, heldWhile: { [weak self] in
            self?.candidateScroll.isHeld == true
        }, apply: { [weak self] conversion in
            guard let self, let conversion, self.composingText == snapshot, self.autoEnglish.typed == typed, !self.isSelected else {
                return
            }
            if self.hostClearedField(at: "typo3") {
                self.discardCompositionAfterHostClear()
                return
            }
            self.showRefinedTypo(choice, results: conversion.mainResults, input: input, typed: typed, live: true)
        })
    }

    @MainActor private func showRefinedTypo(_ choice: HaniWordTypoChoice, results: [Candidate], input: ComposingText, typed: String, live: Bool) {
        // 変換器の格子を今の入力に戻す (applyTypoCandidate と同じ)
        _ = self.kanaKanjiConverter.requestCandidates(self.composingText.prefixToCursorPosition(), options: self.getConvertRequestOptions(inputStylePreference: .roman2kana, useZenzai: false))
        // 辞書の変換の直しをもう 1 番目に出していたら、入れる前の一覧に入れ直す
        if Self.typoLeadingCandidate != nil {
            self.shownResults = self.typoPlainResults
        }
        self.showTypo(HaniWordTypo.refining(choice, results: results, reading: input.convertTarget), typed: typed, live: live)
    }

    @MainActor private func showTypo(_ choice: HaniWordTypoChoice, typed: String, live: Bool = true) {
        var candidate = choice.candidate
        candidate.composingCount = .inputCount(self.composingText.input.count)
        var choice = choice
        choice.runnerUp?.candidate.composingCount = candidate.composingCount
        for index in choice.others.indices {
            choice.others[index].composingCount = candidate.composingCount
        }
        self.typoChoice = (typed: typed, choice: choice, candidate: candidate)
        self.mergeTypo(candidate, update: true, live: live)
    }

    /// 打ち間違いが 2 つある形を調べ終えるまでの時間。過ぎたらやめる (遅れて一覧を替えない)
    static let typoTwoLimit: TimeInterval = 1.2

    /// 打ち間違いが 2 つある形 (HaniWordTypoTwo) を比べ、1 か所の直し (one) より十分よければ 2 番目の候補にする。
    /// 約 30 回の変換が要るので、1 回ごとに打鍵と描画へ譲り、打った列が替わる・候補を選び始めるとやめる。
    /// 変換は別の作業場 (ConversionSession) でして、今の入力の格子に触らない
    @MainActor private func searchTwoTypos(typed: String, touches: [HaniWordTouchPoint?], model: HaniWordSpatialModel, knownLatin: [Bool]?, one: HaniWordTypoChoice?) {
        self.typoTwoTask?.cancel()
        self.typoTwoTask = nil
        // 正しく打てた入力では読めない字が残らないので、ここで終わる
        guard HaniWordTypoTwoSearch.isNeeded(typed, protected: knownLatin) else {
            return
        }
        let snapshot = self.composingText
        let englishActive = self.autoEnglish.englishActive
        self.typoTwoTask = Task { @MainActor [weak self] in
            guard let converter = self?.kanaKanjiConverter, var options = self?.getConvertRequestOptions(inputStylePreference: .roman2kana, useZenzai: false) else {
                return
            }
            options.typoCorrectionMode = .disabled
            options.requireJapanesePrediction = .disabled
            options.requireEnglishPrediction = .disabled
            // 次候補で ん にした末尾の n は、替えた列でも ん として比べる (applyTypoCandidate と同じ)
            let closesTrailingN = typed.hasSuffix("n") && !typed.hasSuffix("nn") && snapshot.convertTarget.hasSuffix("ん")
            let composer: ((String) -> ComposingText)? = englishActive || closesTrailingN ? { keys in
                var composed = (englishActive ? HaniWordAutoEnglish.composingThroughPlan(keys, englishActive: true) : nil) ?? HaniWordTypo.composing(keys)
                if closesTrailingN {
                    HaniWordAutoEnglish.closeTrailingN(of: &composed)
                }
                return composed
            } : nil
            guard var search = HaniWordTypoTwoSearch(original: typed, touches: touches, model: model, protected: knownLatin, composer: composer) else {
                return
            }
            let session = converter.createSession()
            defer {
                // 清書が別の糸で走っていれば、終わりを待つ
                self?.converterWork.wait()
                converter.removeSession(session)
            }
            var started = Date()
            var more = true
            while more {
                try? await Task.sleep(nanoseconds: 2_000_000)
                // 候補の列を送っている間と、清書が別の糸で同じ変換器を使っている間は休む (休んだ時間は数えない)
                let paused = Date()
                await self?.candidateScroll.settled()
                while self?.converterWork.isRunning == true, !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 20_000_000)
                }
                started += Date().timeIntervalSince(paused)
                guard let self, !Task.isCancelled, self.composingText == snapshot, self.autoEnglish.typed == typed, !self.isSelected,
                      Date().timeIntervalSince(started) < Self.typoTwoLimit else {
                    return
                }
                more = search.step { keys in
                    let composing = composer?(keys) ?? HaniWordTypo.composing(keys)
                    guard let results = try? converter.withSession(session, operation: { converter.requestCandidates(composing, options: options).mainResults }) else {
                        return nil
                    }
                    return HaniWordCandidates.firstExactReading(results, reading: composing.convertTarget) ?? results.first
                }
            }
            debug("HaniWord typo 2: \(search.evaluations) conversions in \(Int(Date().timeIntervalSince(started) * 1000)) ms")
            guard let self, let choice = search.choice(over: one) else {
                return
            }
            // 調べる間にアプリが欄を空にしていたら (送信)、候補を空の欄の入力に混ぜずに入力を捨てる
            if self.hostClearedField(at: "typo2") {
                self.discardCompositionAfterHostClear()
                return
            }
            if one != nil {
                self.shownResults = self.typoPlainResults
            }
            self.showTypo(choice, typed: typed)
        }
    }

    /// 打ったとおりの字を選ばれた列を控える (多くなったら古い物ごと忘れる)
    private func keepTyped(_ typed: String) {
        if self.keptTyped.count >= 32 {
            self.keptTyped = []
        }
        self.keptTyped.insert(typed)
    }

    /// 打ち間違いの直しを一覧に混ぜる。自信が強ければ 1 番目 (打ったとおりの字は 2 番目)、そうでなければ 2 番目。
    /// live: 1 番目に出すとき、ライブ変換の入力欄の字も合わせるか (空白のときは、すぐ候補を選ぶので合わせない)
    @MainActor func mergeTypo(_ candidate: Candidate, update: Bool, live: Bool = true) {
        // もう 1 番目に入れてある一覧は、入れる前の一覧として控えない
        if self.shownResults.first?.text != candidate.text {
            self.typoPlainResults = self.shownResults
        }
        if let typo = self.typoChoice, typo.candidate == candidate, typo.choice.confident, !self.keptTyped.contains(typo.typed) {
            self.leadWithTypo(typo.choice, candidate: candidate, update: update, live: live)
            return
        }
        Self.typoLeadingCandidate = nil
        guard let mergedTypo = HaniWordTypo.merge(self.shownResults, typo: candidate) else {
            return
        }
        // HaniWord: 2 番目に「直」の候補を入れたら、大文字小文字のもう一方の形は 3 番目より後ろ (同音語の全文のすぐ後ろ) に戻す
        let merged = HaniWordKaomoji.movingToEnd(self.placingCaseAlternate(mergedTypo, keepSecond: mergedTypo.count > 1 && mergedTypo[1] == candidate))
        Self.typoMarkedCandidates = [candidate]
        self.shownResults = merged
        if update, let updateResult {
            updateResult { model in
                model.setResults(merged)
            }
        }
    }

    @MainActor private func leadWithTypo(_ choice: HaniWordTypoChoice, candidate: Candidate, update: Bool, live: Bool) {
        let typed = HaniWordCandidates.firstExactReading(self.shownResults, reading: self.composingText.convertTarget)
        guard let merged = HaniWordTypo.mergeFirst(self.shownResults, typo: candidate, typed: typed, runnerUp: choice.runnerUp?.candidate,
                                                    others: choice.others, typedKeys: self.autoEnglish.typed) else {
            return
        }
        // 直した読みのほかの変換には印を付けない (次候補で順に選べる)
        Self.typoMarkedCandidates = [candidate] + (choice.others.isEmpty ? choice.runnerUp.map { [$0.candidate] } ?? [] : [])
        Self.typoLeadingCandidate = candidate
        self.shownResults = merged
        // 入力欄の字と候補の 1 番目を食い違わせない
        if live, self.liveConversionEnabled {
            let text = self.liveConversionManager.showCorrection(candidate)
            self.displayedTextManager.updateComposingText(composingText: self.composingText, newLiveConversionText: text)
        }
        if update, let updateResult {
            updateResult { model in
                model.setResults(merged)
            }
        }
    }

    @MainActor func loadTouchAdaptation() -> HaniWordTouchAdaptation {
        if let store = self.touchAdaptationStore {
            return store
        }
        let store = Self.touchAdaptationURL.map(HaniWordTouchAdaptation.load(from:)) ?? HaniWordTouchAdaptation()
        self.touchAdaptationStore = store
        return store
    }

    /// 覚えた押した位置のくせから、字のキーの押せる範囲のずらす量を作り直す (キーボードを出すときと閉じるとき)
    @MainActor func updateHitAreas() {
        @KeyboardSetting(.haniwordHitArea) var enabled
        guard enabled, Self.touchAdaptationEnabled else {
            HaniWordHitAreaStore.portrait = nil
            HaniWordHitAreaStore.landscape = nil
            return
        }
        let store = self.loadTouchAdaptation()
        func areas(landscape: Bool) -> HaniWordHitAreas? {
            // キーごとの平均だけがたまった段では使わない (段の平均が片寄る)
            guard (landscape ? store.landscape : store.portrait).count >= HaniWordTouchAdaptation.overallMinimum else {
                return nil
            }
            return HaniWordHitAreas(bias: store.bias(landscape: landscape).mapValues { CGPoint(x: $0.dx, y: $0.dy) })
        }
        HaniWordHitAreaStore.portrait = areas(landscape: false)
        HaniWordHitAreaStore.landscape = areas(landscape: true)
    }

    /// 確定したがまだ消されていない打鍵を、利用者の打鍵への合わせに足す
    @MainActor func foldPendingAdaptation() {
        defer {
            self.pendingAdaptation = []
            self.pendingIntervals = []
        }
        guard Self.touchAdaptationEnabled else {
            self.clearTouchAdaptationIfNeeded()
            return
        }
        guard !self.pendingAdaptation.isEmpty || !self.pendingIntervals.isEmpty else {
            return
        }
        var store = self.loadTouchAdaptation()
        for sample in self.pendingAdaptation {
            store.add(key: sample.key, touch: sample.touch, landscape: sample.landscape)
        }
        for interval in self.pendingIntervals {
            store.addInterval(milliseconds: interval.milliseconds, crossHands: interval.crossHands)
        }
        self.touchAdaptationStore = store
        self.touchAdaptationUnsaved += self.pendingAdaptation.count + self.pendingIntervals.count
        self.saveTouchAdaptation(force: false)
    }

    /// 足した打鍵を置き場に書く (40 打鍵ごとと、キーボードを閉じたとき)
    @MainActor func saveTouchAdaptation(force: Bool) {
        guard Self.touchAdaptationEnabled else {
            self.clearTouchAdaptationIfNeeded()
            return
        }
        guard let store = self.touchAdaptationStore, let url = Self.touchAdaptationURL, self.touchAdaptationUnsaved > 0,
              force || self.touchAdaptationUnsaved >= 40 else {
            return
        }
        store.save(to: url)
        self.touchAdaptationUnsaved = 0
    }

    /// 設定で「押した位置のくせを覚える」を切ったら、覚えた位置を消す
    @MainActor func clearTouchAdaptationIfNeeded() {
        self.touchAdaptationStore = HaniWordTouchAdaptation()
        self.touchAdaptationUnsaved = 0
        if let url = Self.touchAdaptationURL, FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.removeItem(at: url)
        }
    }
}

// MARK: - HaniWord: 送り仮名の本則の形の、辞書の語の引き
extension InputManager {
    /// 読み (カタカナ) 全体を辞書だけで変換して 1 語になる、その表記・左右の品詞の語。無ければ nil
    /// HaniWord: 一覧の頭の候補の英字の語を、大文字小文字のもう一方の形 (HaniWordAutoEnglish.caseAlternates。表の表記と打ったままの小文字の、頭でない方) に
    /// 替えた候補を 2 番目 (keepSecond なら 3 番目) に置く。もう 3 番以内にあれば動かさない。1 番目は替えない (Windows 版 c6dcf49)
    @MainActor private func placingCaseAlternate(_ candidates: [Candidate], keepSecond: Bool) -> [Candidate] {
        guard self.keyboardLanguage == .ja_JP, HaniWordAutoEnglish.isEnabled, let head = candidates.first else {
            return candidates
        }
        let alternates = self.autoEnglish.caseAlternates
        guard !alternates.isEmpty, let data = HaniWordCaseAlternate.wordOnly(data: head.data, text: head.text, alternates: alternates) else {
            return candidates
        }
        // 語だけの候補 (語が入力の頭なら語だけ、途中なら頭から語まで)。選ぶと確定はその語まで、残りは入力のまま
        let alternate = Candidate(text: data.map(\.word).joined(), value: head.value, composingCount: .surfaceCount(data.map(\.ruby).joined().count),
                                  lastMid: data.last?.mid ?? head.lastMid, data: data)
        return HaniWordCaseAlternate.placing(candidates, alternate: alternate, homophones: self.homophoneAddedTexts, keepSecond: keepSecond, text: \.text)
    }

    /// HaniWord: 辞書に無い語の救い (HaniWordUnknownRescue) を 1 番目の候補 (読みが打った読みとちょうど同じとき) に当て、替わったら一覧の頭に入れる
    @MainActor private func insertingUnknownRescue(_ candidates: inout [Candidate], inputData: ComposingText, options: ConvertRequestOptions) {
        guard let first = candidates.first, HaniWordCandidates.reading(of: first) == HaniWordCandidates.katakana(inputData.convertTarget) else {
            return
        }
        let converter = self.kanaKanjiConverter
        let isPrefixReading = { (reading: String) -> Bool in
            if let hit = self.prefixReadingMemo[reading] {
                return hit
            }
            var composing = ComposingText()
            composing.insertAtCursorPosition(reading.toHiragana(), inputStyle: .direct)
            let found = converter.dictionaryWordCandidates(composing, options: options).contains {
                $0.ruby == reading && $0.lcid == $0.rcid && HaniWordUnknownRescue.prefixCids.contains($0.lcid)
            }
            if self.prefixReadingMemo.count >= 256 {
                self.prefixReadingMemo.removeAll()
            }
            self.prefixReadingMemo[reading] = found
            return found
        }
        let connection = { (left: Int, right: Int) in converter.connectionValue(left, right) }
        guard let katakana = HaniWordUnknownRescue.rescue(first.data, leftRcid: self.leftWordStartUsed, plain: .katakana, connection: connection, isPrefixReading: isPrefixReading),
              let hiragana = HaniWordUnknownRescue.rescue(first.data, leftRcid: self.leftWordStartUsed, plain: .hiragana, connection: connection, isPrefixReading: isPrefixReading) else {
            return
        }
        @KeyboardSetting(.haniwordUnknownRescueKatakana) var katakanaFirst
        let make = { (rescue: HaniWordUnknownRescue.Rescue) in
            Candidate(text: rescue.text, value: first.value, composingCount: first.composingCount, lastMid: first.lastMid, data: rescue.data)
        }
        var inserted = katakanaFirst ? [make(katakana), make(hiragana)] : [make(hiragana), make(katakana)]
        if inserted[0].text == inserted[1].text {
            inserted.removeLast()
        }
        candidates.removeAll { candidate in inserted.contains { $0.text == candidate.text } }
        candidates.insert(contentsOf: inserted, at: 0)
        self.rescuedCandidateTexts = Set(inserted.map(\.text))
    }

    /// HaniWord: 読み間違いの「もしかして」と読みのゆれの形を一覧に足し、注記を覚える (HaniWordMisreadings。表に当たらない読みでは何もしない)
    @MainActor private func insertingMisreadings(_ candidates: [Candidate], inputData: ComposingText) -> [Candidate] {
        let reading = inputData.convertTarget
        guard HaniWordMisreadings.matches(reading: reading) else {
            Self.misreadingNotes = ("", [:])
            return candidates
        }
        let ruby = HaniWordCandidates.katakana(reading)
        let count = ComposingCount.inputCount(inputData.input.count)
        let result = HaniWordMisreadings.inserting(candidates, reading: reading, text: \.text) { form in
            let data = DicdataElement(word: form, ruby: ruby, cid: CIDData.固有名詞.cid, mid: MIDData.一般.mid, value: -20)
            return Candidate(text: form, value: -20, composingCount: count, lastMid: MIDData.一般.mid, data: [data])
        }
        var notes: [String: String] = [:]
        for candidate in result where HaniWordCandidates.reading(of: candidate) == ruby {
            if let note = HaniWordMisreadings.note(for: candidate.text, reading: reading) {
                notes[candidate.text] = note
            }
        }
        Self.misreadingNotes = (ruby, notes)
        return result
    }

    /// HaniWord: 入力を始めたときの左右の文脈を覚える (左は今の行だけ、右は最初の改行まで 20 字)
    @MainActor private func captureInsertionContext(committed: String) {
        let surrounding = self.getSurroundingText()
        self.insertionContext = (left: surrounding.leftText + committed, right: HaniWordInsertionJoin.trimmedRight(surrounding.rightText))
    }

    /// HaniWord: 語の途中に差し込んだ短い読みのかなの表記 (条件に合わなければ nil)。引き直したら、変換器の格子を今の入力に戻す
    @MainActor private func insertionJoinKana(_ inputData: ComposingText, restoring options: ConvertRequestOptions) -> String? {
        guard self.keyboardLanguage == .ja_JP, !self.isSelected, !self.modeKActive, let context = self.insertionContext,
              self.composingText.convertTargetCursorPosition == self.composingText.convertTarget.count,
              inputData.convertTarget.count <= HaniWordInsertionJoin.maxReading,
              HaniWordAutoEnglish.pendingRomanTail(of: inputData).isEmpty else {
            return nil
        }
        let sideOptions = self.getConvertRequestOptions(inputStylePreference: .direct, useZenzai: false)
        var converted = false
        let kana = HaniWordInsertionJoin.insertedKana(reading: inputData.convertTarget, left: context.left, right: context.right) { reading in
            converted = true
            var composing = ComposingText()
            composing.insertAtCursorPosition(reading, inputStyle: .direct)
            let results = self.kanaKanjiConverter.requestCandidates(composing, options: sideOptions).mainResults
            guard let best = HaniWordInsertionJoin.dictionaryBest(results, reading: reading), let last = best.data.last else {
                return nil
            }
            return HaniWordInsertionJoin.Converted(text: best.text, lastRightID: last.rcid)
        }
        if converted {
            _ = self.kanaKanjiConverter.requestCandidates(inputData, options: options)
        }
        return kana
    }

    /// HaniWord: 1 番目の候補 (読み全体) の同音の語を、組み合わせの表で選び直した候補 (替える所が無ければ nil)。
    /// 辞書だけの変換では、入力を始めたときの左の字の終わりの語と、設定がオンならカーソルの右の字の頭の語も見る。
    /// 語は今の入力の格子を替えない口 (dictionaryWordCandidates) で引く (前は同じ変換器に N_best 50 で引いてから今の入力を N_best 10 で引き直し、
    /// 使い回した格子の前の道が N_best より多いまま残って変換器が落ちることがあった)
    @MainActor private func collocChosen(_ inputData: ComposingText, results: [Candidate], dictionaryOnly: Bool) -> Candidate? {
        guard self.keyboardLanguage == .ja_JP, !self.isSelected, !self.modeKActive, let first = results.first,
              HaniWordCandidates.reading(of: first) == HaniWordCandidates.katakana(inputData.convertTarget),
              let table = Self.collocLoader.tableIfReady(), !table.isEmpty else {
            return nil
        }
        @KeyboardSetting(.haniwordRightContext) var rightContext
        let context = self.insertionContext ?? (left: "", right: "")
        let outer = HaniWordColloc.outerContexts(left: context.left, right: context.right, useLeft: true, useRight: rightContext)
        var lookupOptions: ConvertRequestOptions?
        return HaniWordColloc.chosen(first, table: table, dictionaryOnly: dictionaryOnly, outer: outer) { ruby, word in
            let key = "\(ruby)\t\(word)"
            if let hit = self.collocMemo[key] {
                return hit
            }
            var composing = ComposingText()
            composing.insertAtCursorPosition(ruby.toHiragana(), inputStyle: .direct)
            if lookupOptions == nil {
                lookupOptions = self.getConvertRequestOptions(inputStylePreference: .direct, useZenzai: false)
                lookupOptions?.N_best = 50
            }
            let found = lookupOptions.flatMap { options in
                self.kanaKanjiConverter.dictionaryWordCandidates(composing, options: options).first { $0.word == word && $0.ruby == ruby }
            }
            if self.collocMemo.count >= 512 {
                self.collocMemo.removeAll()
            }
            self.collocMemo[key] = found
            return found
        }
    }

    /// HaniWord: 同音語の全文を 1 番のすぐ後ろに (HaniWordHomophoneList)。同音語は辞書だけで引き、入力を終えるまで読みごとに覚える。
    /// 引くのは変換器の格子を替えない口 (dictionaryWordCandidates) なので、今の入力の格子は戻さなくてよい
    @MainActor private func insertingHomophoneVariants(_ candidates: [Candidate], inputData: ComposingText) -> [Candidate] {
        guard self.keyboardLanguage == .ja_JP, !self.modeKActive else {
            return candidates
        }
        var lookupOptions: ConvertRequestOptions?
        let converter = self.kanaKanjiConverter
        let lookup = { (element: DicdataElement, spans: Bool) -> [[DicdataElement]] in
            let maxWords = spans ? 3 : 2
            let key = "\(element.ruby)\t\(maxWords)"
            if let hit = self.homophoneMemo[key] {
                return hit
            }
            var composing = ComposingText()
            composing.insertAtCursorPosition(element.ruby.toHiragana(), inputStyle: .direct)
            if lookupOptions == nil {
                lookupOptions = self.getConvertRequestOptions(inputStylePreference: .direct, useZenzai: false)
                lookupOptions?.N_best = 20
            }
            let found = lookupOptions.map { converter.dictionaryCoverCandidates(composing, options: $0, maxWords: maxWords) } ?? []
            if self.homophoneMemo.count >= 256 {
                self.homophoneMemo.removeAll()
            }
            self.homophoneMemo[key] = found
            return found
        }
        let reading = inputData.convertTarget
        let margin = HaniWordHomophoneList.defaultMargin
        if !HaniWordHomophoneList.replacesSpans && HaniWordHomophoneList.fallsBackToSpans {
            let found = HaniWordHomophoneList.insertingWithFallback(candidates, reading: reading, margin: margin, alternatives: lookup,
                                                                    pathValue: { converter.pathValue($0) })
            self.homophoneAddedTexts = Set(found.added.keys)
            return found.candidates
        }
        let spans = HaniWordHomophoneList.replacesSpans
        let found = HaniWordHomophoneList.inserting(candidates, reading: reading, margin: margin, spans: spans, alternatives: { lookup($0, spans) },
                                                    pathValue: { converter.pathValue($0) })
        self.homophoneAddedTexts = Set(found.added.keys)
        return found.candidates
    }

    @MainActor func okuriganaLookup(ruby: String, word: String, lcid: Int, rcid: Int) -> DicdataElement? {
        let key = "\(ruby)\t\(word)\t\(lcid)\t\(rcid)"
        if let hit = self.okuriganaMemo[key] {
            return hit
        }
        var composing = ComposingText()
        composing.insertAtCursorPosition(ruby.toHiragana(), inputStyle: .direct)
        let found = self.kanaKanjiConverter.requestCandidates(composing, options: self.getConvertRequestOptions(inputStylePreference: .direct, useZenzai: false)).mainResults
            .first { $0.data.count == 1 && $0.data[0].ruby == ruby && $0.data[0].word == word && $0.data[0].lcid == lcid && $0.data[0].rcid == rcid }?.data.first
        if self.okuriganaMemo.count >= 256 {
            self.okuriganaMemo.removeAll()
        }
        self.okuriganaMemo[key] = found
        return found
    }
}

// MARK: - HaniWord: 1 段目の左のキーで選ぶ入力の道 (中身は HaniWordAltInput。ここは呼び出しと、中身に貸す口だけ)
extension InputManager {
    /// 入力の道 (はじめて使うときに作る。中身の無い組み立てでは nil)
    @MainActor private var altInput: (any AltInputHandler)? {
        if !self.altInputMade {
            self.altInputMade = true
            self.altInputHandler = HaniWordAltInputFactory.make(host: self)
        }
        return self.altInputHandler
    }

    @MainActor var modeKActive: Bool {
        self.altInputHandler?.isActive ?? false
    }

    /// 入力の道を切り替える。使えないときは false
    @MainActor func setModeK(_ on: Bool) -> Bool {
        self.altInput?.setActive(on) ?? false
    }

    @MainActor func resetModeK() {
        self.altInputHandler?.reset()
    }

    @MainActor func modeKAccepts(_ text: String) -> Bool {
        self.altInputHandler?.accepts(text) ?? false
    }

    @MainActor func modeKInput(_ text: String) {
        self.altInputHandler?.type(text)
    }

    @MainActor func modeKPunctuate(_ text: String, choice: String?) {
        if let handler = self.altInputHandler {
            handler.punctuate(text, choice: choice)
        } else {
            self.displayedTextManager.insertText(HaniWordAutoEnglish.keySymbolForm(text))
        }
    }

    @MainActor func modeKHandleSpace() -> Bool {
        self.altInputHandler?.space() ?? false
    }

    @MainActor func modeKIsHead(_ candidate: Candidate) -> Bool {
        self.altInputHandler?.isHead(candidate) ?? false
    }

    /// 候補を選んで確定するとき。この道で入力中でなければ false
    @MainActor func modeKSelect(_ candidate: Candidate) -> Bool {
        self.altInputHandler?.select(candidate) ?? false
    }
}

@MainActor extension InputManager: AltInputHost {
    var altComposingText: ComposingText {
        get { self.composingText }
        set { self.composingText = newValue }
    }

    var altIsSelected: Bool {
        self.isSelected
    }

    func altDeleteSelection() {
        self.deleteSelection()
    }

    var altConverter: KanaKanjiConverter {
        self.kanaKanjiConverter
    }

    func altRequestOptions(zenzai: Bool) -> ConvertRequestOptions {
        self.getConvertRequestOptions(inputStylePreference: .direct, useZenzai: zenzai)
    }

    func altZenzaiUsable() -> Bool {
        self.zenzaiUsable()
    }

    var altLeftText: String {
        self.getSurroundingText().leftText
    }

    func altShow(liveText: String?) {
        self.displayedTextManager.updateComposingText(composingText: self.composingText, newLiveConversionText: liveText)
    }

    func altShowCompleted(prefix: String) {
        self.displayedTextManager.updateComposingText(composingText: self.composingText, completedPrefix: prefix, isSelected: false)
    }

    func altInsert(_ text: String) {
        self.displayedTextManager.insertText(text)
    }

    func altSetCandidates(_ candidates: [Candidate], selectFirst: Bool) {
        guard let updateResult else {
            return
        }
        updateResult { model in
            model.setResults(candidates)
            if selectFirst {
                model.setSelectionRequest(.first)
            }
        }
    }

    func altCommit(_ candidate: Candidate) {
        self.complete(candidate: candidate)
    }

    func altEndComposition() {
        self.stopComposition()
    }

    func altEnter() {
        _ = self.enter()
    }

    var altLearningType: LearningType {
        @KeyboardSetting(.learningType) var learningType
        return learningType
    }

    var altUsesContext: Bool {
        @KeyboardSetting(.haniwordModeKContext) var useContext
        return useContext
    }

    var altDynamicWords: [DicdataElement] {
        self.altInputDynamicWords
    }

    var altWeightURL: URL {
        Self.zenzSmallWeightURL
    }

    var altStoreDirectory: URL? {
        Self.touchAdaptationURL?.deletingLastPathComponent()
    }

    var altDialects: [String] {
        @KeyboardSetting(.haniwordDialects) var dialects
        return dialects
    }

    var altWideSearch: Bool {
        @KeyboardSetting(.haniwordModeKWideSearch) var wide
        return wide
    }

    var altEnglishWords: Bool {
        @KeyboardSetting(.haniwordModeKEnglish) var english
        return english
    }

    var altDomainsOff: [String] {
        @KeyboardSetting(.haniwordDomainsOff) var off
        return off
    }
}
