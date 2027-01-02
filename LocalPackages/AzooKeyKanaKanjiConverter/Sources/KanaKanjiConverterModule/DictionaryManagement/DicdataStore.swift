//
//  DicdataStore.swift
//  Keyboard
//
//  Created by ensan on 2020/09/17.
//  Copyright © 2020 ensan. All rights reserved.
//

import Algorithms
public import Foundation
import SwiftUtils

public final class DicdataStore {
    public init(dictionaryURL: URL, preloadDictionary: Bool = false) {
        self.dictionaryURL = dictionaryURL
        self.setup(preloadDictionary: preloadDictionary)
    }

    private var ccParsed: [Bool] = .init(repeating: false, count: 1319)
    private var ccLines: [Int: [PValue]] = [:]
    private var mmValue: [PValue] = []

    private var loudses: [String: LOUDS] = [:]
    private var loudstxts: [String: Data] = [:]
    private var importedLoudses: Set<String> = []
    private var charsID: [Character: UInt8] = [:]

    /// azooKey-Windows (2026-11-20、学習の効きすぎ): 学習の場所 (memory) から引いた要素のうち、使わないものを決める。真を返した要素は格子に入れない。
    /// 2 つ目の引数は「読み (カタカナ) と字が、本体の辞書に 1 語で載っているか」を引く関数。変換サーバーが起動のときに置く。nil なら全部使う (上流と同じ)
    nonisolated(unsafe) public static var learnedElementGuard: (@Sendable (DicdataElement, (String, String) -> Bool) -> Bool)? = nil

    /// 辞書のエントリの最大長さ
    ///  - TODO: make this value as an option
    public let maxlength: Int = 20
    /// この値以下のスコアを持つエントリは積極的に無視する
    ///  - TODO: make this value as an option
    public let threshold: PValue = -17
    private let midCount = 502
    private let cidCount = 1319

    private let dictionaryURL: URL

    private let numberFormatter = NumberFormatter()
    /// 初期化時のセットアップ用の関数。プロパティリストを読み込み、連接確率リストを読み込んで行分割し保存しておく。
    private func setup(preloadDictionary: Bool) {
        numberFormatter.numberStyle = .spellOut
        numberFormatter.locale = .init(identifier: "ja-JP")

        do {
            let string = try String(contentsOf: self.dictionaryURL.appendingPathComponent("louds/charID.chid", isDirectory: false), encoding: String.Encoding.utf8)
            charsID = [Character: UInt8].init(uniqueKeysWithValues: string.enumerated().map {($0.element, UInt8($0.offset))})
        } catch {
            debug("Error: louds/charID.chidが存在しません。このエラーは深刻ですが、テスト時には無視できる場合があります。Description: \(error)")
        }
        do {
            let url = self.dictionaryURL.appendingPathComponent("mm.binary", isDirectory: false)
            do {
                let binaryData = try Data(contentsOf: url, options: [.uncached])
                let raw = binaryData.toArray(of: Float.self)
                self.mmValue = Self.centeredMMValues(raw, midCount: self.midCount, ratio: Self.semanticCenteringRatio).map {PValue($0)}
            } catch {
                debug("Error: mm.binaryが存在しません。このエラーは深刻ですが、テスト時には無視できる場合があります。Description: \(error)")
                self.mmValue = [PValue].init(repeating: .zero, count: self.midCount * self.midCount)
            }
        }
        if preloadDictionary {
            self.preloadDictionary()
        }
    }

    /// HaniWord (iPad、既定は 0 = 今までどおり。数えるためのつまみ): 意味の連接 mm(a → b) から、後ろの意味の分け b の出やすさの対数 × この割合を引く。
    /// mm の行は log P(b | a) (和がほぼ 1、平均 -6 ほど) なので、内容語の文節を 1 つ作るたびに -6 ほど払うが、意味の分けが無い文節
    /// (接頭の語だけ・助詞だけ。mid 500) は 0 のまま払わない。1 にすると mm が log P(b | a) − log P(b) (出やすさで割った比) になり、
    /// 関係のない組が 0 のまわり・分からない組の 0 と釣り合う。P(b) は a を等分に見た平均 (a の出やすさは辞書に無い)。変換器を作る前に置く
    nonisolated(unsafe) public static var semanticCenteringRatio: Float = 0

    static func centeredMMValues(_ values: [Float], midCount: Int, ratio: Float) -> [Float] {
        guard ratio > 0, values.count >= midCount * midCount else {
            return values
        }
        let contentCount = MIDData.BOS.mid   // 0 ..< 500 が意味の分け (500 は文頭・文末、501 は一般)
        var result = values
        for latter in 0 ..< midCount {
            var sum: Float = 0
            for former in 0 ..< contentCount {
                sum += exp(values[former * midCount + latter])
            }
            let logProbability = log(max(sum / Float(contentCount), 1e-12))
            for former in 0 ..< midCount {
                result[former * midCount + latter] -= ratio * logProbability
            }
        }
        return result
    }

    /// ファイルI/Oの遅延を減らすために、辞書を事前に読み込む関数。
    private func preloadDictionary() {
        guard let fileURLs = try? FileManager.default.contentsOfDirectory(
            at: self.dictionaryURL.appendingPathComponent("louds", isDirectory: true),
            includingPropertiesForKeys: nil
        ) else { return }

        for url in fileURLs {
            let identifier = url.deletingPathExtension().lastPathComponent
            let pathExt = url.pathExtension

            switch pathExt {
            case "louds":
                // userやmemoryは実行中に更新される場合があるため、キャッシュから除外
                if identifier == "user" || identifier == "memory" {
                    continue
                }
                loudses[identifier] = LOUDS.load(identifier, dictionaryURL: self.dictionaryURL)
            case "loudstxt3":
                if let data = try? Data(contentsOf: url) {
                    loudstxts[identifier] = data
                } else {
                    debug("Error: Could not load loudstxt3 file at \(url)")
                }
            default:
                continue
            }
        }
    }

    package func prepareState() -> DicdataStoreState {
        .init(dictionaryURL: self.dictionaryURL)
    }

    func character2charId(_ character: Character) -> UInt8 {
        self.charsID[character, default: .max]
    }

    private func reloadMemory() {
        self.loudses.removeValue(forKey: "memory")
        self.importedLoudses.remove("memory")
    }

    private func reloadUser() {
        self.loudses.removeValue(forKey: "user")
        self.importedLoudses.remove("user")
    }

    /// ペナルティ関数。文字数で決める。
    @inlinable static func getPenalty(data: borrowing DicdataElement) -> PValue {
        -2.0 / PValue(data.word.count)
    }

    /// 計算時に利用。無視すべきデータかどうか。
    private func shouldBeRemoved(value: PValue, wordCount: Int) -> Bool {
        let d = value - self.threshold
        if d < 0 {
            return true
        }
        // dは正
        return -2.0 / PValue(wordCount) < -d
    }

    /// 計算時に利用。無視すべきデータかどうか。
    @inlinable func shouldBeRemoved(data: borrowing DicdataElement) -> Bool {
        let d = data.value() - self.threshold
        if d < 0 {
            return true
        }
        return Self.getPenalty(data: data) < -d
    }

    func loadLOUDS(query: String, state: DicdataStoreState) -> LOUDS? {
        // HaniWord (iPad): 分野辞書 (domain_<名前>) は状態の置き場から読む (本体の辞書の置き場は見ない)
        if query.hasPrefix("domain_") {
            return state.domainLOUDS(query)
        }
        if query == "user" {
            if state.userDictionaryHasLoaded {
                return state.userDictionaryLOUDS
            } else if let userDictionaryURL = state.userDictionaryURL,
                      let louds = LOUDS.loadUserDictionary(userDictionaryURL: userDictionaryURL) {
                state.updateUserDictionaryLOUDS(louds)
                return louds
            } else {
                state.updateUserDictionaryLOUDS(nil)
                debug("Error: ユーザ辞書のloudsファイルの読み込みに失敗しましたが、このエラーは深刻ではありません。")
            }
        }
        if query == "user_shortcuts" {
            if state.userShortcutsHasLoaded {
                return state.userShortcutsLOUDS
            } else if let userDictionaryURL = state.userDictionaryURL,
                      let louds = LOUDS.loadUserShortcuts(userDictionaryURL: userDictionaryURL) {
                state.updateUserShortcutsLOUDS(louds)
                return louds
            } else {
                state.updateUserShortcutsLOUDS(nil)
                debug("Error: ユーザショートカット辞書のloudsファイルの読み込みに失敗しましたが、このエラーは深刻ではありません。")
            }
        }
        if query == "memory" {
            if state.memoryHasLoaded {
                return state.memoryLOUDS
            } else if let memoryURL = state.memoryURL,
                      let louds = LOUDS.loadMemory(memoryURL: memoryURL) {
                state.updateMemoryLOUDS(louds)
                return louds
            } else {
                state.updateMemoryLOUDS(nil)
                debug("Error: ユーザ辞書のloudsファイルの読み込みに失敗しましたが、このエラーは深刻ではありません。")
            }
        }

        if self.importedLoudses.contains(query) {
            return self.loudses[query]
        }

        // 一部のASCII文字は共通のエスケープ関数で処理する
        let identifier = DictionaryBuilder.escapedIdentifier(query)

        if let louds = LOUDS.load(identifier, dictionaryURL: self.dictionaryURL) {
            self.loudses[query] = louds
            self.importedLoudses.insert(query)
            return louds
        } else {
            // このケースでもinsertは行う
            self.importedLoudses.insert(query)
            debug("Error: IDが「\(identifier) (query: \(query))」のloudsファイルの読み込みに失敗しました。IDに対する辞書データが存在しないことが想定される場合はこのエラーは深刻ではありませんが、そうでない場合は深刻なエラーの可能性があります。")
            return nil
        }
    }

    /// 完全一致検索を行う関数。
    /// - Parameters:
    ///   - query: 対象とするLOUDS辞書の識別子（通常は先頭1文字や"user"など）。
    ///   - charIDs: 検索する語を表す文字ID列。
    /// - Returns: 与えられた文字ID列と完全に一致するノードインデックスの配列（存在すれば1件、存在しなければ空配列）。
    ///
    /// 入力の文字ID列がLOUDS内のノードと完全一致する場合、そのノードのインデックスを返す。
    /// 一致しない場合は空の配列を返す。
    func perfectMatchingSearch(query: String, charIDs: [UInt8], state: DicdataStoreState) -> [Int] {
        guard let louds = self.loadLOUDS(query: query, state: state) else {
            return []
        }
        return [louds.searchNodeIndex(chars: charIDs)].compactMap {$0}
    }

    /// ユーザショートカット辞書から、rubyと完全一致するエントリを抽出して`DicdataElement`列を返す
    /// - Parameters:
    ///   - ruby: カタカナの読み（入力全文）
    ///   - state: ストア状態
    /// - Returns: 完全一致の`DicdataElement`配列
    func getPerfectMatchedUserShortcutsDicdata(ruby: some StringProtocol, state: DicdataStoreState) -> [DicdataElement] {
        let rubyString = String(ruby)
        var results = state.dynamicUserShortcuts.filter { $0.ruby == rubyString }
        let charIDs = rubyString.map(self.character2charId(_:))
        let indices = self.perfectMatchingSearch(query: "user_shortcuts", charIDs: charIDs, state: state)
        guard !indices.isEmpty else { return results }
        results.append(contentsOf: self.getDicdataFromLoudstxt3(identifier: "user_shortcuts", indices: indices, state: state))
        return results
    }

    private struct UnifiedGenerator {
        struct SurfaceGenerator {
            var surface: [Character] = []
            var range: TypoCorrectionGenerator.ProcessRange
            var currentIndex: Int

            init(surface: [Character], range: TypoCorrectionGenerator.ProcessRange) {
                self.surface = surface
                self.range = range
                self.currentIndex = range.rightIndexRange.lowerBound
            }

            mutating func setUnreachablePath<C: Collection<Character>>(target: C) where C.Indices == Range<Int> {
                // Compare manually to avoid generic hasPrefix overhead
                let suffix = self.surface[self.range.leftIndex...]
                var it = target.makeIterator()
                var idx = suffix.startIndex
                var matched = 0
                while let t = it.next() {
                    guard idx != suffix.endIndex else { break }
                    if suffix[idx] != t { return }
                    matched += 1
                    idx = suffix.index(after: idx)
                }
                if matched == target.count {
                    // new upper boundを計算
                    let currentLowerBound = self.range.rightIndexRange.lowerBound
                    let currentUpperBound = self.range.rightIndexRange.upperBound
                    let targetUpperBound = self.range.leftIndex + target.indices.upperBound
                    self.range.rightIndexRange = min(currentLowerBound, targetUpperBound) ..< min(currentUpperBound, targetUpperBound)
                }
            }

            mutating func next() -> ([Character], (endIndex: Lattice.LatticeIndex, penalty: PValue))? {
                if self.surface.indices.contains(self.currentIndex), self.currentIndex < self.range.rightIndexRange.upperBound {
                    defer {
                        self.currentIndex += 1
                    }
                    let characters = Array(self.surface[self.range.leftIndex ... self.currentIndex])
                    return (characters, (.surface(self.currentIndex), 0))
                }
                return nil
            }
        }

        var typoCorrectionGenerator: TypoCorrectionGenerator?
        var surfaceGenerator: SurfaceGenerator?

        mutating func register(_ generator: TypoCorrectionGenerator) {
            self.typoCorrectionGenerator = generator
        }
        mutating func register(_ generator: SurfaceGenerator) {
            self.surfaceGenerator = generator
        }
        mutating func setUnreachablePath<C: Collection<Character>>(target: C) where C.Indices == Range<Int> {
            self.typoCorrectionGenerator?.setUnreachablePath(target: target)
            self.surfaceGenerator?.setUnreachablePath(target: target)
        }
        mutating func next() -> ([Character], (endIndex: Lattice.LatticeIndex, penalty: PValue))? {
            if let next = self.surfaceGenerator?.next() {
                return next
            }
            if let next = self.typoCorrectionGenerator?.next() {
                return next
            }
            return nil
        }
    }

    func movingTowardPrefixSearch(
        composingText: ComposingText,
        inputProcessRange: TypoCorrectionGenerator.ProcessRange?,
        surfaceProcessRange: TypoCorrectionGenerator.ProcessRange?,
        useMemory: Bool,
        needTypoCorrection: Bool,
        state: DicdataStoreState
    ) -> (
        stringToInfo: [[Character]: (endIndex: Lattice.LatticeIndex, penalty: PValue)],
        indices: [(key: String, indices: [Int])],
        temporaryMemoryDicdata: [DicdataElement]
    ) {
        var generator = UnifiedGenerator()
        if let surfaceProcessRange {
            let surfaceGenerator = UnifiedGenerator.SurfaceGenerator(
                surface: Array(composingText.convertTarget.toKatakana()),
                range: surfaceProcessRange
            )
            generator.register(surfaceGenerator)
        }
        // Register TypoCorrectionGenerator only when typo correction is enabled
        if let inputProcessRange, needTypoCorrection {
            let typoCorrectionGenerator = TypoCorrectionGenerator(
                inputs: composingText.input,
                range: inputProcessRange
            )
            generator.register(typoCorrectionGenerator)
        }
        var targetLOUDS: [String: LOUDS.MovingTowardPrefixSearchHelper] = [:]
        var stringToInfo: [([Character], (endIndex: Lattice.LatticeIndex, penalty: PValue))] = []
        // 動的辞書（一時学習データ、動的ユーザ辞書）から取り出されたデータ
        var dynamicDicdata: [Int: [DicdataElement]] = [:]
        // ジェネレータを舐める
        while let (characters, info) = generator.next() {
            guard let firstCharacter = characters.first else {
                continue
            }
            let charIDs = characters.map(self.character2charId(_:))
            // HaniWord (iPad): 分野辞書 (オンの分野) も同じく引く (Windows 版の getLOUDSDataInRange の domainIdentifiers と同じ)
            var keys: [String] = [String(firstCharacter), "user"] + state.domainIdentifiers
            if useMemory {
                keys.append("memory")
            }
            var updated = false
            var availableMaxIndex = 0
            for key in keys {
                withMutableValue(&targetLOUDS[key]) { helper in
                    if helper == nil, let louds = self.loadLOUDS(query: key, state: state) {
                        helper = LOUDS.MovingTowardPrefixSearchHelper(louds: louds)
                    }
                    guard helper != nil else {
                        return
                    }
                    let result = helper!.update(target: charIDs)
                    updated = updated || result.updated
                    availableMaxIndex = max(availableMaxIndex, result.availableMaxIndex)
                }
            }
            // 短期記憶についてはこの位置で処理する
            let result = state.learningMemoryManager.movingTowardPrefixSearchOnTemporaryMemory(charIDs: consume charIDs)
            updated = updated || !(result.dicdata.isEmpty)
            availableMaxIndex = max(availableMaxIndex, result.availableMaxIndex)
            for (depth, dicdata) in result.dicdata {
                // azooKey-Windows (2026-11-20、学習の効きすぎ): 使わない学習の要素を外す (learnedElementGuard)
                for data in self.filterLearned(dicdata, state: state) {
                    if info.penalty.isZero {
                        dynamicDicdata[depth, default: []].append(data)
                    }
                    let ratio = Self.penaltyRatio[data.lcid]
                    let pUnit: PValue = Self.getPenalty(data: data) / 2   // 負の値
                    let adjust = pUnit * info.penalty * ratio
                    if self.shouldBeRemoved(value: data.value() + adjust, wordCount: data.ruby.count) {
                        continue
                    }
                    dynamicDicdata[depth, default: []].append(data.adjustedData(adjust))
                }
            }
            if !state.dynamicUserDictionary.isEmpty {
                // 動的ユーザ辞書にデータがある場合、この位置で処理する
                let katakanaString = String(characters).toKatakana()
                let dynamicUserDictResult = self.getMatchDynamicUserDict(katakanaString, state: state)
                updated = updated || !dynamicUserDictResult.isEmpty
                // 辞書の前方一致が途切れた先まで読みが続く単語がある場合、探索を打ち切らない
                if state.dynamicUserDictionary.contains(where: { $0.ruby.count > katakanaString.count && $0.ruby.hasPrefix(katakanaString) }) {
                    updated = true
                    availableMaxIndex = max(availableMaxIndex, characters.endIndex - 1)
                }
                for data in dynamicUserDictResult {
                    let depth = characters.endIndex
                    if info.penalty.isZero {
                        dynamicDicdata[depth, default: []].append(data)
                    } else {
                        let ratio = Self.penaltyRatio[data.lcid]
                        let pUnit: PValue = Self.getPenalty(data: data) / 2   // 負の値
                        let adjust = pUnit * info.penalty * ratio
                        if self.shouldBeRemoved(value: data.value() + adjust, wordCount: Array(data.ruby).count) {
                            continue
                        }
                        dynamicDicdata[depth, default: []].append(data.adjustedData(adjust))
                    }
                }
            }
            if availableMaxIndex < characters.endIndex - 1 {
                // 到達不可能だったパスを通知
                generator.setUnreachablePath(target: characters[...(availableMaxIndex + 1)])
            }
            if updated {
                stringToInfo.append((characters, info))
            }
        }
        let minCount = stringToInfo.map {$0.0.count}.min() ?? 0
        return (
            Dictionary(
                stringToInfo,
                uniquingKeysWith: { (lhs, rhs) in
                    if lhs.penalty < rhs.penalty {
                        return lhs
                    } else if lhs.penalty == rhs.penalty {
                        return switch (lhs.endIndex, rhs.endIndex) {
                        case (.input, .input), (.surface, .surface): lhs // どっちでもいい
                        case (.surface, .input): lhs  // surfaceIndexを優先
                        case (.input, .surface): rhs  // surfaceIndexを優先
                        }
                    } else {
                        return rhs
                    }
                }
            ),
            // HaniWord (iPad): 辞書の口を決まった順 (頭の字 → user → 分野辞書 (名前の順) → memory) に、動的な語を深さの順に返す
            // (Dictionary の並びは実行ごとに替わり、格子に入る語の順が替わって N_best の同点の崩しが揺れ、同じ入力の 1 番が替わっていた)
            targetLOUDS.sorted { Self.lookupKeyOrder($0.key) < Self.lookupKeyOrder($1.key) }.map {
                ($0.key, $0.value.indicesInDepth(depth: minCount - 1 ..< .max))
            },
            // 一時の学習の深さは 0 から (長さ n の語が n - 1)、動的ユーザ辞書の深さは 1 から (長さ n の語が n) なので、小さいほうに合わせて残す。
            // 前は minCount < key + 1 で、1 字ずつ打ち足すとき (引く長さが 1 つだけのとき)、まだ保存していない学習の語が 1 つも格子に入らなかった
            // (「咲いた」を覚えたすぐあとに「にわにさいた」と打っても出ない)。余分に残った短い語は、呼ぶ側が stringToInfo で外す
            dynamicDicdata.sorted { $0.key < $1.key }.flatMap {
                minCount <= $0.key + 1 ? $0.value : []
            }
        )
    }
    /// HaniWord (iPad): 引く辞書の口の決まった順 (頭の字 → user → 分野辞書 → memory。同じ組の中は名前の順)
    static func lookupKeyOrder(_ key: String) -> (Int, String) {
        switch key {
        case "user": (1, key)
        case "memory": (3, key)
        default: key.hasPrefix("domain_") ? (2, key) : (0, key)
        }
    }

    /// prefixを起点として、それに続く語（prefix match）をLOUDS上で探索する関数。
    /// - Parameters:
    ///   - query: 辞書ファイルの識別子（通常は先頭1文字や"user"など）。
    ///   - charIDs: 接頭辞を構成する文字ID列。
    ///   - depth: 接頭辞から何文字先まで探索するかの上限。
    ///   - maxCount: 最大取得件数。多すぎると性能劣化につながるため制限できる。
    /// - Returns: 与えられたprefixで始まる語のノードインデックスのリスト。
    ///
    /// 入力のprefixにマッチする語をLOUDSから最大`maxCount`件、最大`depth`文字先まで探索する。
    /// 「ABC」→「ABC」「ABCD」「ABCDE」などを対象とする検索。
    private func startingFromPrefixSearch(query: String, charIDs: [UInt8], depth: Int = .max, maxCount: Int = .max, state: DicdataStoreState) -> [Int] {
        guard let louds = self.loadLOUDS(query: query, state: state) else {
            return []
        }
        return louds.prefixNodeIndices(chars: charIDs, maxDepth: depth, maxCount: maxCount)
    }

    /// HaniWord (iPad): 学習の覚え ("memory"。学習を使う設定のときだけ、まだ書き込んでいない覚えも) と利用者辞書 ("user") の語を、頭から上限まで
    package func haniwordStoredEntries(identifier: String, maxCount: Int, state: DicdataStoreState) -> [DicdataElement] {
        var data: [DicdataElement] = []
        if identifier == "memory" {
            guard state.learningMemoryManager.enabled else {
                return []
            }
            data = state.learningMemoryManager.temporaryPrefixMatch(charIDs: [])
        }
        if let louds = self.loadLOUDS(query: identifier, state: state) {
            let indices = louds.prefixNodeIndices(nodeIndex: 1, maxDepth: 64, maxCount: maxCount)
            data.append(contentsOf: self.getDicdataFromLoudstxt3(identifier: identifier, indices: Set(indices), state: state))
        }
        return Array(data.prefix(maxCount))
    }

    package func getDicdataFromLoudstxt3(identifier: String, indices: some Sequence<Int>, state: DicdataStoreState) -> [DicdataElement] {
        // Group indices by shard
        // HaniWord (iPad): 分けた束を番号の順に引く (Dictionary の並びは実行ごとに替わり、格子に入る語の順が替わって N_best の同点の崩しが揺れていた)
        let dict = [Int: [Int]].init(grouping: indices, by: { $0 >> DictionaryBuilder.shardShift }).sorted { $0.key < $1.key }
        var data: [DicdataElement] = []
        // HaniWord (iPad): 分野辞書は状態の置き場の .loudstxt3 (写像して持つ) から引き、本体の辞書の置き場は見ない
        if identifier.hasPrefix("domain_") {
            for (key, value) in dict {
                guard let binary = state.domainLoudstxt(identifier, shard: key) else {
                    continue
                }
                data.append(contentsOf: LOUDS.parseLoudstxt3Binary(binary: binary, indices: value.map { $0 & DictionaryBuilder.localMask }))
            }
            // 読み間違いの本来の形・常用外の字の表記の辞書の語には印を付ける (Windows 版の getDicdataFromLoudstxt3 と同じ)
            if state.readingCorrectionDomains.contains(identifier) {
                data.mutatingForEach {
                    $0.metadata.insert(.isReadingCorrection)
                }
            }
            if state.rareSpellingDomains.contains(identifier) {
                data.mutatingForEach {
                    $0.metadata.insert(.isRareSpelling)
                }
            }
            self.applyValueOverrides(&data, state: state)
            return data
        }
        if identifier == "user", let userDictionaryURL = state.userDictionaryURL {
            for (key, value) in dict {
                let fileID = "\(identifier)\(key)"
                data.append(contentsOf: LOUDS.getUserDictionaryDataForLoudstxt3(
                    fileID,
                    indices: value.map { $0 & DictionaryBuilder.localMask },
                    cache: self.loudstxts[fileID],
                    userDictionaryURL: userDictionaryURL
                ))
            }
            data.mutatingForEach {
                $0.metadata = .isFromUserDictionary
            }
        }
        if identifier == "user_shortcuts", let userDictionaryURL = state.userDictionaryURL {
            for (key, value) in dict {
                let fileID = "\(identifier)\(key)"
                data.append(contentsOf: LOUDS.getUserShortcutsDataForLoudstxt3(
                    fileID,
                    indices: value.map { $0 & DictionaryBuilder.localMask },
                    cache: self.loudstxts[fileID],
                    userDictionaryURL: userDictionaryURL
                ))
            }
            data.mutatingForEach {
                $0.metadata = .isFromUserDictionary
            }
        }
        if identifier == "memory", let memoryURL = state.memoryURL {
            var memoryData: [DicdataElement] = []
            for (key, value) in dict {
                let fileID = "\(identifier)\(key)"
                memoryData.append(contentsOf: LOUDS.getMemoryDataForLoudstxt3(
                    fileID,
                    indices: value.map { $0 & DictionaryBuilder.localMask },
                    cache: self.loudstxts[fileID],
                    memoryURL: memoryURL
                ))
            }
            memoryData.mutatingForEach {
                $0.metadata = .isLearned
            }
            // azooKey-Windows (2026-11-20、学習の効きすぎ): 使わない学習の要素を外す (learnedElementGuard)
            data.append(contentsOf: self.filterLearned(memoryData, state: state))
        }
        for (key, value) in dict {
            // Default dictionary shards are stored under escaped identifiers with concatenated shard suffix
            let escaped = DictionaryBuilder.escapedIdentifier(identifier)
            let fileID = "\(escaped)\(key)"
            data.append(contentsOf: LOUDS.getDataForLoudstxt3(
                fileID,
                indices: value.map { $0 & DictionaryBuilder.localMask },
                cache: self.loudstxts[fileID],
                dictionaryURL: self.dictionaryURL
            ))
        }
        self.applyValueOverrides(&data, state: state)
        return data
    }

    /// HaniWord (iPad): 辞書にある語の値を上書きする (Windows 版の getDicdataFromLoudstxt3 の valueOverrides と同じ。学習の語には効かせない)
    private func applyValueOverrides(_ data: inout [DicdataElement], state: DicdataStoreState) {
        guard !state.valueOverrides.isEmpty else {
            return
        }
        for i in data.indices where !data[i].metadata.contains(.isLearned) {
            if let value = state.valueOverrides[data[i].ruby + "\t" + data[i].word] {
                data[i].baseValue = value
            }
        }
    }

    /// 辞書データを取得する
    /// - Parameters:
    ///   - composingText: 現在の入力情報
    ///   - inputRange: 検索に用いる`composingText.input`の範囲。
    ///   - surfaceRange: 検索に用いる`composingText.convertTarget`の範囲。
    ///   - needTypoCorrection: 誤り訂正を行うかどうか
    /// - Returns: 発見された辞書データを`LatticeNode`のインスタンスとしたもの。
    package func lookupDicdata(
        composingText: ComposingText,
        inputRange: (startIndex: Int, endIndexRange: Range<Int>?)? = nil,
        surfaceRange: (startIndex: Int, endIndexRange: Range<Int>?)? = nil,
        needTypoCorrection: Bool = true,
        includeWiseData: Bool = true,
        state: DicdataStoreState
    ) -> [LatticeNode] {
        let inputProcessRange: TypoCorrectionGenerator.ProcessRange?
        if let inputRange {
            let toInputIndexLeft = inputRange.endIndexRange?.startIndex ?? inputRange.startIndex
            let toInputIndexRight = min(
                inputRange.endIndexRange?.endIndex ?? composingText.input.count,
                inputRange.startIndex + self.maxlength
            )
            if inputRange.startIndex > toInputIndexLeft || toInputIndexLeft >= toInputIndexRight {
                debug(#function, "index is wrong", inputRange)
                return []
            }
            inputProcessRange = .init(leftIndex: inputRange.startIndex, rightIndexRange: toInputIndexLeft ..< toInputIndexRight)
        } else {
            inputProcessRange = nil
        }

        let surfaceProcessRange: TypoCorrectionGenerator.ProcessRange?
        if let surfaceRange {
            let toSurfaceIndexLeft = surfaceRange.endIndexRange?.startIndex ?? surfaceRange.startIndex
            let toSurfaceIndexRight = min(
                surfaceRange.endIndexRange?.endIndex ?? composingText.convertTarget.count,
                surfaceRange.startIndex + self.maxlength
            )
            if surfaceRange.startIndex > toSurfaceIndexLeft || toSurfaceIndexLeft >= toSurfaceIndexRight {
                debug(#function, "index is wrong", surfaceRange)
                return []
            }
            surfaceProcessRange = .init(leftIndex: surfaceRange.startIndex, rightIndexRange: toSurfaceIndexLeft ..< toSurfaceIndexRight)
        } else {
            surfaceProcessRange = nil
        }
        if inputProcessRange == nil && surfaceProcessRange == nil {
            debug(#function, "either of inputProcessRange and surfaceProcessRange must not be nil")
            return []
        }

        var latticeNodes: [LatticeNode] = []
        let needBOS = inputRange?.startIndex == .zero || surfaceRange?.startIndex == .zero
        // azooKey-Windows (2026-10-29・11-08): 学習した新しい語の印 (markNewLearnedWords) を付けてからノードにするので、いったん溜める
        var pendingElements: [(element: DicdataElement, endIndex: Lattice.LatticeIndex)] = []
        func appendNode(_ element: consuming DicdataElement, endIndex: Lattice.LatticeIndex) {
            pendingElements.append((element: element, endIndex: endIndex))
        }
        func makeNode(_ element: consuming DicdataElement, endIndex: Lattice.LatticeIndex) {
            let range: Lattice.LatticeRange = switch endIndex {
            case .input(let endIndex): .input(from: (inputRange?.startIndex)!, to: endIndex + 1)
            case .surface(let endIndex): .surface(from: (surfaceRange?.startIndex)!, to: endIndex + 1)
            }
            let node = LatticeNode(data: element, range: range)
            if needBOS {
                // HaniWord (iPad): 左の語の品詞があれば、その右からつなぐ (KanaKanjiConverter.updateLeftContext)
                node.prevs.append(state.leftContextRcid.map { RegisteredNode.leftContextNode(rcid: $0) } ?? RegisteredNode.BOSNode())
            }
            latticeNodes.append(node)
        }

        func penaltizedElementIfFeasible(
            _ element: consuming DicdataElement,
            rubyCount: Int,
            penalty: PValue
        ) -> DicdataElement? {
            if penalty.isZero {
                return element
            }
            let ratio = Self.penaltyRatio[element.lcid]
            let pUnit: PValue = Self.getPenalty(data: element) / 2   // 負の値
            let adjust = pUnit * penalty * ratio
            if self.shouldBeRemoved(value: element.value() + adjust, wordCount: rubyCount) {
                return nil
            } else {
                return element
            }
        }

        // MARK: 誤り訂正の対象を列挙する。非常に重い処理。
        let (stringToInfo, indices, additionalDicdata) = self.movingTowardPrefixSearch(
            composingText: composingText,
            inputProcessRange: inputProcessRange,
            surfaceProcessRange: surfaceProcessRange,
            useMemory: state.learningMemoryManager.enabled,
            needTypoCorrection: needTypoCorrection,
            state: state
        )

        latticeNodes.reserveCapacity(latticeNodes.count + additionalDicdata.count)
        for element in consume additionalDicdata {
            let rubyArray = Array(element.ruby)
            guard let info = stringToInfo[rubyArray] else {
                continue
            }
            if let element = penaltizedElementIfFeasible(consume element, rubyCount: rubyArray.count, penalty: info.penalty) {
                appendNode(element, endIndex: info.endIndex)
            }
        }

        // MARK: 検索によって得たindicesから辞書データを実際に取り出していく
        for (identifier, value) in consume indices {
            let items = self.getDicdataFromLoudstxt3(identifier: identifier, indices: value, state: state)
            latticeNodes.reserveCapacity(latticeNodes.count + items.count)
            for element in consume items {
                let rubyArray = Array(element.ruby)
                guard let info = stringToInfo[rubyArray] else {
                    continue
                }
                if let element = penaltizedElementIfFeasible(consume element, rubyCount: rubyArray.count, penalty: info.penalty) {
                    appendNode(element, endIndex: info.endIndex)
                }
            }
        }

        // 機械的に一部のデータを生成する
        // azooKey-Windows (2026-11-09): includeWiseData が偽なら、読みから作った形 (1 字のかな・カタカナ・数字・記号) を入れない (辞書の語だけを見るとき)
        if includeWiseData, let surfaceProcessRange {
            let chars = Array(composingText.convertTarget.toKatakana())
            var segment = String(chars[surfaceProcessRange.leftIndex ..< surfaceProcessRange.rightIndexRange.lowerBound])
            for i in surfaceProcessRange.rightIndexRange {
                segment.append(String(chars[i]))
                let result = self.getWiseDicdata(
                    convertTarget: segment,
                    surfaceRange: surfaceProcessRange.leftIndex ..< i + 1,
                    fullText: chars,
                    keyboardLanguage: state.keyboardLanguage
                )
                for element in result {
                    appendNode(element, endIndex: .surface(i))
                }
            }
        }
        self.markNewLearnedWords(&pendingElements, state: state)
        self.markLearnedReadingCorrections(&pendingElements, state: state)
        // HaniWord (iPad、学習の効きすぎの根の直し): 辞書に同じ読み・同じ字の語がある学習の語の点を、辞書の値＋持ち上げまでに抑える
        self.capLearnedValues(&pendingElements, state: state)
        // HaniWord (試し、既定は切): 同じ読みの 漢字だけの字 と その字＋送り仮名 の組で、送り仮名のない形を下げる (HaniWordShortInput.okuriRule)
        HaniWordShortInput.applyOkuriRule(&pendingElements)
        // HaniWord (iPad): 変換に出さない語と読みの組 (head でないもの) は、値を大きく下げて変換の道から外す (格子には残すので、候補の一覧の後ろには出る)
        if !state.suppressedReadings.isEmpty {
            for i in pendingElements.indices where state.suppressedReadings[pendingElements[i].element.word + "\t" + pendingElements[i].element.ruby] == false {
                pendingElements[i].element = pendingElements[i].element.adjustedData(Self.suppressedReadingAdjust)
            }
        }
        // HaniWord (iPad): 顔文字 ((^_^;)・顔文字の追加辞書の行) も値を大きく下げ、文の候補・ライブ変換の道に交ぜない (格子には残すので、一覧の後ろには出る)
        if HaniWordKaomoji.isEnabled {
            for i in pendingElements.indices where HaniWordKaomoji.isKaomoji(pendingElements[i].element) {
                pendingElements[i].element = pendingElements[i].element.adjustedData(HaniWordKaomoji.latticeAdjust)
            }
        }
        latticeNodes.reserveCapacity(pendingElements.count)
        for (element, endIndex) in pendingElements {
            makeNode(element, endIndex: endIndex)
        }
        return latticeNodes
    }

    // MARK: azooKey-Windows (HaniWord) の学習の直し

    /// HaniWord (iPad、2026-12-05 学習の効きすぎの根の直し、HaniWordLearningLift): 同じ探しで引いた要素のうち、学習の語で、同じ読み・同じ字の
    /// 学習でない語 (本体の辞書・分野辞書・読みから作った形) があるものは、点を「その語の値 (いちばん高いもの) ＋ 持ち上げ」までに抑える。
    /// 持ち上げは学習の回数 (azooKey の学習の点から戻す) で決まる。今の点のほうが低ければそのまま。
    /// 2026-12-06: 同じ字の語が無い学習の要素 (となりとつないだ要素・文節の並び) も、辞書の語だけで切り分けられるなら、
    /// 切り分けた道の値 (語の値とつながりの値の和) ＋ 持ち上げまでに抑える (前は固定の点のままで、別の文の同じ読みの並びに割り込んだ)。
    /// 辞書の語で切り分けられない要素と、内容語だけを並べた要素 (どちらも利用者が新しく作った語) は今の点のまま。
    /// 入力の全体がその要素の読みとちょうど同じとき (同じ並びの打ち直し) の持ち上げとの差は、候補を並べるとき (HaniWordLearningLift.promotingExactLearned) のために覚える
    func capLearnedValues(_ elements: inout [(element: DicdataElement, endIndex: Lattice.LatticeIndex)], state: DicdataStoreState) {
        guard !self.checkingComposedWords else {
            return
        }
        // 抑えるのは、辞書の語を助詞・助動詞でつないだ要素 (文節のつながりの学習。isComposedOfDictionaryWords) だけ。
        // 内容語だけを並べた要素 (利用者が新しく作った語。markNewLearnedWords がユーザ辞書の印を付けるもの) は今の点のまま:
        // 切り分けた道の値は語の数だけ低く、そこまで下げると格子から外れて (shouldBeRemoved)、作った語が候補に出なくなる
        // ただし、左の語に付く語 (接尾の名詞) から始まる要素は、新しく作った語ではなく、前の確定の終わりとつないだだけの物なので抑える
        let suffixed = Set(elements.lazy.filter { $0.element.metadata.contains(.isLearned) && Self.startsWithSuffix($0.element) }.map { $0.element.ruby + "\t" + $0.element.word })
        Self.capLearnedValues(&elements) { ruby, word in
            suffixed.contains(ruby + "\t" + word) || self.isComposedOfDictionaryWords(ruby: ruby, word: word, state: state)
                ? self.composedDictionaryValue(ruby: ruby, word: word, state: state)
                : nil
        }
    }

    /// composedValue は (読み, 表記) → 辞書の語だけで切り分けた道の値 (切り分けられなければ nil)。渡さなければ、同じ字の語が無い要素はそのまま
    static func capLearnedValues(_ elements: inout [(element: DicdataElement, endIndex: Lattice.LatticeIndex)], composedValue: ((String, String) -> PValue?)? = nil) {
        guard HaniWordLearningLift.enabled, elements.contains(where: { $0.element.metadata.contains(.isLearned) }) else {
            return
        }
        var twins: [String: PValue] = [:]
        for (element, _) in elements where !element.metadata.contains(.isLearned) {
            let key = element.ruby + "\t" + element.word
            let value = element.value()
            if let old = twins[key], old >= value {
                continue
            }
            twins[key] = value
        }
        for i in elements.indices where elements[i].element.metadata.contains(.isLearned) {
            let element = elements[i].element
            let key = element.ruby + "\t" + element.word
            let base: PValue
            if let twin = twins[key] {
                base = twin
            } else if HaniWordLearningLift.capsComposedElements, element.ruby.count >= 2,
                      let composed = composedValue?(element.ruby, element.word) {
                base = composed
            } else {
                continue
            }
            let learned = element.value()
            let units = HaniWordLearningLift.units(fromLearnedValue: Float(learned), rubyCount: element.ruby.count)
            let lift = HaniWordLearningLift.lift(units: units)
            let capped = min(learned, base + PValue(lift))
            // 左の語に付く語から始まる要素は、その読みだけを打って選んだ物ではないので、同じ読みの打ち直しでも持ち上げない
            let exact = twins[key] == nil && Self.startsWithSuffix(element) ? capped : min(learned, base + PValue(max(lift, HaniWordLearningLift.exactLift)))
            HaniWordLearningLift.noteWithheld(key: key, amount: Float(exact - capped), isDangling: HaniWordLearningLift.isDanglingForm(element))
            HaniWordLearningLift.noteDanglingLift(element, amount: Float(capped - base))
            if capped < learned {
                elements[i].element = element.adjustedData(capped - learned)
            }
        }
    }

    /// 左の語に付く語 (名詞の接尾。「式」「校」など) から始まる要素か。接尾の語は 1 語では覚えない (needWValueMemory) ので、学習の要素でこの形なのは、
    /// 前の確定の終わりの語と次に確定した語をつないだ物だけ (「卒業式」のあとに「会場」を確定すると「式会場」)。左に語が無い所では使わない
    static func startsWithSuffix(_ element: DicdataElement) -> Bool {
        1297 ... 1305 ~= element.lcid
    }

    /// 切り分けた道の値の覚え ((読み<TAB>表記) → 値。切り分けられないものは nil)
    private var composedDictionaryValueCache: [String: PValue?] = [:]

    /// HaniWord (2026-12-06): 読み ruby (カタカナ) と表記 word を、頭から辞書の語 (学習でない語) だけで切り分けた道のうち、
    /// いちばん値の高い道の値 (語の値と、となりどうしのつながりの値の和。両端のつながりは入れない)。2 語以上に切り分けられなければ nil。
    /// 学習の要素の「辞書ならこの値」を知るために使う (isComposedOfDictionaryWords と同じ引き方)
    func composedDictionaryValue(ruby: String, word: String, state: DicdataStoreState) -> PValue? {
        let key = ruby + "\t" + word
        if let cached = self.composedDictionaryValueCache[key] {
            return cached
        }
        self.checkingComposedWords = true
        defer { self.checkingComposedWords = false }
        let rubyChars = Array(ruby)
        let wordChars = Array(word)
        var composing = ComposingText()
        composing.insertAtCursorPosition(ruby.toHiragana(), inputStyle: .direct)
        var result: PValue? = nil
        if composing.convertTarget.count == rubyChars.count && rubyChars.count >= 2 && rubyChars.count <= 24 {
            // best[i][表記の字の位置 × 2048 + 最後の語の右の品詞] = (値, 語の数)
            var best: [[Int: (value: PValue, pieces: Int)]] = Array(repeating: [:], count: rubyChars.count + 1)
            best[0][-1] = (0, 0)
            for i in 0 ..< rubyChars.count where !best[i].isEmpty {
                for j in i + 1 ... rubyChars.count {
                    let part = String(rubyChars[i ..< j])
                    for node in self.lookupDicdata(composingText: composing, surfaceRange: (startIndex: i, endIndexRange: (j - 1) ..< j), needTypoCorrection: false, includeWiseData: false, state: state)
                    where !node.data.metadata.contains(.isLearned) && node.data.ruby == part {
                        let piece = Array(node.data.word)
                        let wValue = node.data.value()
                        for (stateKey, reach) in best[i] {
                            let p = stateKey < 0 ? 0 : stateKey / 2048
                            guard p + piece.count <= wordChars.count, Array(wordChars[p ..< p + piece.count]) == piece else {
                                continue
                            }
                            let connection: PValue = stateKey < 0 ? 0 : self.getCCValue(stateKey % 2048, node.data.lcid)
                            let value = reach.value + wValue + connection
                            let nextKey = (p + piece.count) * 2048 + node.data.rcid
                            if let old = best[j][nextKey], old.value >= value {
                                continue
                            }
                            best[j][nextKey] = (value, reach.pieces + 1)
                        }
                    }
                }
            }
            for (stateKey, reach) in best[rubyChars.count] where stateKey >= 0 && stateKey / 2048 == wordChars.count && reach.pieces >= 2 {
                if result == nil || reach.value > result! {
                    result = reach.value
                }
            }
        }
        if self.composedDictionaryValueCache.count > 4096 {
            self.composedDictionaryValueCache.removeAll()
        }
        self.composedDictionaryValueCache[key] = result
        return result
    }

    /// HaniWord (iPad): 装飾英字の候補 (RomanTypographys の太字・斜体・筆記体・黒板太字など) から覚えた語か。候補は出さなくしたが、前の版で選んで覚えた分が残る。
    /// 数学用英数字 (U+1D400〜1D7FF) が 1 字でもあれば当たり。その区画に無い字 (ℎ・ℬ・ℂ など) だけの語は、読みが英字のときだけ (「じっすう」の ℝ は残す)
    static func isDecoratedLatin(_ element: DicdataElement) -> Bool {
        var onlyLetterlike = !element.word.isEmpty
        for scalar in element.word.unicodeScalars where scalar.value > 0x7F {
            if (0x1D400 ... 0x1D7FF).contains(scalar.value) {
                return true
            }
        }
        for scalar in element.word.unicodeScalars where !Self.letterlikeDecorations.contains(scalar) {
            onlyLetterlike = false
            break
        }
        return onlyLetterlike && element.ruby.unicodeScalars.allSatisfy { $0.isASCII && $0.properties.isAlphabetic }
    }

    private static let letterlikeDecorations = Set("ℎℬℰℱℋℐℒℳℛℯℊℴℭℌℑℜℨℂℍℕℙℚℝℤ".unicodeScalars)

    /// azooKey-Windows (2026-11-20、学習の効きすぎ): 学習の要素を learnedElementGuard で選り分ける (置かれていなければそのまま)
    /// HaniWord (iPad): 飾り文字の語 (isDecoratedLatin) は、置かれているかに関わらず使わない
    func filterLearned(_ data: [DicdataElement], state: DicdataStoreState) -> [DicdataElement] {
        let data = data.contains(where: Self.isDecoratedLatin) ? data.filter { !Self.isDecoratedLatin($0) } : data
        guard let guard_ = Self.learnedElementGuard, !data.isEmpty else { return data }
        return data.filter { !guard_($0, { ruby, word in self.mainDictionaryContains(ruby: ruby, word: word, state: state) }) }
    }

    /// HaniWord: 読み (カタカナ) がちょうど合う本体の辞書の語 (学習・利用者の辞書・分野辞書は見ない。格子や変換の覚えには触らない)
    func mainDictionaryElements(ruby: String, state: DicdataStoreState) -> [DicdataElement] {
        guard let first = ruby.first else { return [] }
        let charIDs = ruby.map(self.character2charId)
        let indices = self.perfectMatchingSearch(query: String(first), charIDs: charIDs, state: state)
        return self.getDicdataFromLoudstxt3(identifier: String(first), indices: indices, state: state)
    }

    /// azooKey-Windows (2026-11-20): 読み (カタカナ) と字が、本体の辞書に 1 語で載っているか (学習・利用者の辞書・分野辞書は見ない)
    func mainDictionaryContains(ruby: String, word: String, state: DicdataStoreState) -> Bool {
        guard let first = ruby.first else { return false }
        let charIDs = ruby.map(self.character2charId)
        let indices = self.perfectMatchingSearch(query: String(first), charIDs: charIDs, state: state)
        return self.getDicdataFromLoudstxt3(identifier: String(first), indices: indices, state: state).contains { $0.word == word }
    }

    /// 2026-10-29 (azooKey-Windows): 学習した語のうち、同じ読み・同じ表記の辞書の語が無いもの (利用者が新しく作った語。空ネコ のような語) に、ユーザ辞書の印も付ける。
    /// Zenzai はユーザ辞書の語を評価のプロンプトの「辞書:」で知り、前置きの制約も素通りさせる (学習の語のままだと、モデルが別の字を好むと毎回消えた)。
    /// 辞書にある語の学習 (技 など) と、読みが 2 字までの語 (こ → 娘 のように、文のどこにでも出る読み) は今までどおり (ほかの文が学習に引っ張られないように)。
    /// AZK_NEW_WORDS_AS_USER=0 で切れる
    static let newWordsAsUserDictionary = azkDevEnvironment["AZK_NEW_WORDS_AS_USER"] != "0"

    /// 2026-11-08 (azooKey-Windows、ただし伊豆の件): 辞書の語を助詞・助動詞でつないだ学習の語 (文節のつながりの学習。伊豆を ＋ 見せて →「伊豆を見せて」) には
    /// 新しい語の印を付けない。辞書に 1 語としては無いが、利用者が新しく作った語ではない。印が付くと、評価の優先が ×3 になり融合採点の選び直しもしないので、
    /// 辞書だけの表示を 1 回確定しただけで、AI の判断 (正しい図を見せて) をその形 (ただし伊豆を見せて) で上書きしていた。
    /// AZK_NEW_WORDS_COMPOSED=mark で前と同じに付ける (比べるとき)
    static let markComposedLearnedWords = azkDevEnvironment["AZK_NEW_WORDS_COMPOSED"] == "mark"
    /// 辞書の語だけで切り分けられるかの覚え ((読み<TAB>表記) → 切り分けられるか)
    private var composedOfDictionaryWordsCache: [String: Bool] = [:]
    /// 切り分けを調べている間の辞書の引きでは、印を付け直さない (同じ調べが入れ子にならないように)
    private var checkingComposedWords = false

    private func markNewLearnedWords(_ dicdata: inout [(element: DicdataElement, endIndex: Lattice.LatticeIndex)], state: DicdataStoreState) {
        guard Self.newWordsAsUserDictionary, !self.checkingComposedWords, dicdata.contains(where: { $0.element.metadata.contains(.isLearned) }) else {
            return
        }
        var known = Set<String>()
        for data in dicdata where !data.element.metadata.contains(.isLearned) {
            known.insert(data.element.ruby + "\t" + data.element.word)
        }
        for i in dicdata.indices where dicdata[i].element.metadata.contains(.isLearned) && dicdata[i].element.ruby.count >= 3
            && !known.contains(dicdata[i].element.ruby + "\t" + dicdata[i].element.word)
            && !Self.startsWithSuffix(dicdata[i].element)
            && (Self.markComposedLearnedWords || !self.isComposedOfDictionaryWords(ruby: dicdata[i].element.ruby, word: dicdata[i].element.word, state: state)) {
            dicdata[i].element.metadata.insert(.isFromUserDictionary)
        }
    }

    // MARK: HaniWord (iPad): 変換に出さない語と読みの組 (Windows 版の reading_suppress.tsv)

    /// 変換に出さない語と読みの組 (head でないもの) の値に足す量。shouldBeRemoved で変換の道から外れる (どの語も -17 より下になる)
    static let suppressedReadingAdjust: PValue = -20

    /// data[i] が変換に出さない語と読みの組か (Windows 版の isSuppressedReading と同じ。head の組は、先頭か助詞の直後のときだけ)
    public static func isSuppressedReading(_ data: [DicdataElement], at i: Int, table: [String: Bool]) -> Bool {
        guard !table.isEmpty, data.indices.contains(i), let headOnly = table[data[i].word + "\t" + data[i].ruby] else {
            return false
        }
        return !headOnly || i == 0 || CIDData.isJoshi(cid: data[i - 1].rcid)
    }

    /// data のどこかに変換に出さない語と読みの組があるか (Windows 版の hasSuppressedReading と同じ)
    public static func hasSuppressedReading(_ data: [DicdataElement], table: [String: Bool]) -> Bool {
        data.indices.contains { isSuppressedReading(data, at: $0, table: table) }
    }

    /// azooKey-Windows (2026-10-31): 学習した語が読み間違いの本来の形 (isReadingCorrection の辞書の語と同じ読み・表記) なら、学習の語にも同じ印を付ける。
    /// 付けないと、本来の形を選んで確定する (学習する) と、次から学習の語が辞書の語より先に選ばれ、AI の変換で 不インキ に戻った。
    /// iPad 版は、読み間違いの辞書は状態の readingCorrectionDomains (KanaKanjiConverter.updateDomainDictionaries で置く)
    private func markLearnedReadingCorrections(_ dicdata: inout [(element: DicdataElement, endIndex: Lattice.LatticeIndex)], state: DicdataStoreState) {
        guard !state.readingCorrectionDomains.isEmpty else {
            return
        }
        let corrections = Set(dicdata.lazy.filter { $0.element.metadata.contains(.isReadingCorrection) }.map { $0.element.ruby + "\t" + $0.element.word })
        guard !corrections.isEmpty else {
            return
        }
        for i in dicdata.indices where dicdata[i].element.metadata.contains(.isLearned) && corrections.contains(dicdata[i].element.ruby + "\t" + dicdata[i].element.word) {
            dicdata[i].element.metadata.insert(.isReadingCorrection)
        }
    }

    /// 2026-11-08 (azooKey-Windows): 読み ruby (カタカナ) と表記 word を、頭から辞書の語 (学習でない語。単語登録した語は含む) だけで切り分けられ、
    /// しかもその中に助詞か助動詞 (品詞の番号 147〜554、azooKey の penaltyRatio と同じ範囲) があるか (文節のつながり: 伊豆 ＋ を ＋ 見せ ＋ て)。
    /// 空ネコ (空 ＋ ネコ) のように、利用者が内容語を並べて作った語は、辞書の語で切り分けられても偽 (今までどおり新しい語の印を付ける)。
    /// 辞書に無い語を含むとき・読みを入力の字に直せないときも偽
    /// (本家 5a9c4f6 の lookupDicdata は、打ち間違いの直しを切ると入力の範囲では引かないので、表記の範囲 (surfaceRange) で引く)
    private func isComposedOfDictionaryWords(ruby: String, word: String, state: DicdataStoreState) -> Bool {
        let key = ruby + "\t" + word
        if let cached = self.composedOfDictionaryWordsCache[key] {
            return cached
        }
        self.checkingComposedWords = true
        defer { self.checkingComposedWords = false }
        let rubyChars = Array(ruby)
        let wordChars = Array(word)
        var composing = ComposingText()
        composing.insertAtCursorPosition(ruby.toHiragana(), inputStyle: .direct)
        var result = false
        if composing.convertTarget.count == rubyChars.count && !rubyChars.isEmpty {
            // reachable[i]: 読みの i 字目までを切り分けたとき、来られる (表記の字の位置 × 2 + 助詞・助動詞を使ったか)
            var reachable: [Set<Int>] = Array(repeating: [], count: rubyChars.count + 1)
            reachable[0] = [0]
            for i in 0 ..< rubyChars.count where !reachable[i].isEmpty {
                for j in i + 1 ... rubyChars.count {
                    let part = String(rubyChars[i ..< j])
                    // 読みから作った形 (1 字のかな・カタカナ・数字・記号) は辞書の語ではないので数えない
                    for node in self.lookupDicdata(composingText: composing, surfaceRange: (startIndex: i, endIndexRange: (j - 1) ..< j), needTypoCorrection: false, includeWiseData: false, state: state)
                    where !node.data.metadata.contains(.isLearned) && node.data.ruby == part {
                        let piece = Array(node.data.word)
                        let function = 147 ... 554 ~= node.data.lcid ? 1 : 0
                        for reach in reachable[i] {
                            let p = reach / 2
                            if p + piece.count <= wordChars.count && Array(wordChars[p ..< p + piece.count]) == piece {
                                reachable[j].insert((p + piece.count) * 2 + max(reach % 2, function))
                            }
                        }
                    }
                }
            }
            result = reachable[rubyChars.count].contains(wordChars.count * 2 + 1)
        }
        if self.composedOfDictionaryWordsCache.count > 4096 {
            self.composedOfDictionaryWordsCache.removeAll()
        }
        self.composedOfDictionaryWordsCache[key] = result
        return result
    }

    func getZeroHintPredictionDicdata(lastRcid: Int) -> [DicdataElement] {
        do {
            let csvString = try String(contentsOf: self.dictionaryURL.appendingPathComponent("p/pc_\(lastRcid).csv", isDirectory: false), encoding: .utf8)
            let csvLines = csvString.split(separator: "\n")
            let csvData = csvLines.map {$0.split(separator: ",", omittingEmptySubsequences: false)}
            return csvData.map {self.parseLoudstxt2FormattedEntry(from: $0)} as [DicdataElement]
        } catch {
            debug("Error: 右品詞ID\(lastRcid)のためのZero Hint Predictionのためのデータの読み込みに失敗しました。このエラーは深刻ですが、テスト時には無視できる場合があります。 Description: \(error.localizedDescription)")
            return []
        }
    }

    /// 辞書から予測変換データを読み込む関数
    /// - Parameters:
    ///   - head: 辞書を引く文字列
    ///   - includeUnsavedExactMatch: まだ保存していない覚えだけは、読みがちょうど同じ語も返す (入力の全体がその読みのとき = 選んだすぐあとの打ち直し)
    /// - Returns:
    ///   発見されたデータのリスト。
    func getPredictionLOUDSDicdata(key: some StringProtocol, state: DicdataStoreState, includeExactMatch: Bool = false, includeUnsavedExactMatch: Bool = false) -> [DicdataElement] {
        let count = key.count
        if count == .zero {
            return []
        }
        // 最大700件に絞ることによって低速化を回避する。
        let maxCount = 700
        var result: [DicdataElement] = []
        let first = String(key.first!)
        let charIDs = key.map(self.character2charId)
        // 1, 2文字に対する予測変換は候補数が大きいので、depth（〜文字数）を制限する
        let depth = if count == 1 {
            3
        } else if count == 2 {
            5
        } else {
            Int.max
        }
        var prefixIndices = self.startingFromPrefixSearch(query: first, charIDs: charIDs, depth: depth, maxCount: maxCount, state: state)
        if includeExactMatch, prefixIndices.count < maxCount {
            prefixIndices.append(contentsOf: self.perfectMatchingSearch(query: first, charIDs: charIDs, state: state))
        }

        result.append(
            contentsOf: self.getDicdataFromLoudstxt3(identifier: first, indices: Set(prefixIndices), state: state)
                .filter { Self.predictionUsable[$0.rcid] }
        )
        var userDictIndices = self.startingFromPrefixSearch(query: "user", charIDs: charIDs, maxCount: maxCount, state: state)
        if includeExactMatch, userDictIndices.count < maxCount {
            userDictIndices.append(contentsOf: self.perfectMatchingSearch(query: "user", charIDs: charIDs, state: state))
        }
        result.append(contentsOf: self.getDicdataFromLoudstxt3(identifier: "user", indices: Set(consume userDictIndices), state: state))
        // HaniWord (iPad): 分野辞書の予測 (Windows 版と同じく、予測に使える品詞の語だけ)。
        // 予測を絞る分野 (updateDomainPredictionRestriction) は、出さないか、打った読みが語の読みの決まった割合以上の語だけ
        for domain in state.domainIdentifiers {
            let restricted = state.predictionRestrictedDomains.contains(domain)
            if restricted && state.predictionMinimumRatio == nil {
                continue
            }
            var domainIndices = self.startingFromPrefixSearch(query: domain, charIDs: charIDs, maxCount: maxCount, state: state)
            if includeExactMatch, domainIndices.count < maxCount {
                domainIndices.append(contentsOf: self.perfectMatchingSearch(query: domain, charIDs: charIDs, state: state))
            }
            let ratio = restricted ? state.predictionMinimumRatio : nil
            result.append(contentsOf: self.getDicdataFromLoudstxt3(identifier: domain, indices: Set(consume domainIndices), state: state).filter { element in
                guard Self.predictionUsable[element.rcid] else {
                    return false
                }
                guard let ratio else {
                    return true
                }
                return Double(count) >= ratio * Double(element.ruby.count)
            })
        }
        if state.learningMemoryManager.enabled {
            var memoryDictIndices = self.startingFromPrefixSearch(query: "memory", charIDs: charIDs, maxCount: maxCount, state: state)
            if includeExactMatch, memoryDictIndices.count < maxCount {
                memoryDictIndices.append(contentsOf: self.perfectMatchingSearch(query: "memory", charIDs: charIDs, state: state))
            }
            // HaniWord (iPad): 後ろに た・ない・ば などが要る形の学習の語 (「咲いた」を選んだときの「咲い」) は、辞書の語と同じく予測に出さない
            // (続く語とつないだ「咲いた」は今までどおり出る)
            result.append(contentsOf: self.getDicdataFromLoudstxt3(identifier: "memory", indices: Set(consume memoryDictIndices), state: state)
                .filter { !HaniWordLearningLift.isDanglingForm($0) && !(Self.startsWithSuffix($0) && $0.ruby.count <= count) })
            // まだ保存していない覚えの引き方は、読みがちょうど同じ語も返す。文の終わりの文節の予測では、保存したあとの覚え (上の "memory") と同じく
            // 打った読みより長い語だけにする (ちょうど同じ語は格子に入っている。ここから出すと、capLearnedValues の上限を通らない点になり、
            // 「護ろう」を 1 回選んだあと、保存するまで「もうまもろう」の 1 番目が「もう護ろう」になっていた)
            result.append(contentsOf: self.filterLearned(state.learningMemoryManager.temporaryPrefixMatch(charIDs: charIDs), state: state)
                .filter { !HaniWordLearningLift.isDanglingForm($0) && ($0.ruby.count > count || ((includeExactMatch || includeUnsavedExactMatch) && !Self.startsWithSuffix($0))) })
        }
        // HaniWord (iPad): 顔文字の予測も、格子と同じく値を大きく下げる (HaniWordKaomoji)
        if HaniWordKaomoji.isEnabled {
            for i in result.indices where HaniWordKaomoji.isKaomoji(result[i]) {
                result[i] = result[i].adjustedData(HaniWordKaomoji.latticeAdjust)
            }
        }
        return result
    }

    /// 英字入力では小文字を対応する大文字にも一致させる。大文字は厳密一致。
    func getEnglishPredictionDicdata(key: String, state: DicdataStoreState) -> [DicdataElement] {
        guard key.isEnglishDictionaryPrefix else { return [] }
        let characterOptions: [[Character]] = key.map { character in
            if ("a"..."z").contains(character) {
                return [character, Character(String(character).uppercased())]
            }
            return [character]
        }
        let charOptions = characterOptions.map { $0.compactMap { self.charsID[$0] } }
        var queries = characterOptions[0].map(String.init)
        queries.append("user")
        if state.learningMemoryManager.enabled { queries.append("memory") }
        let maxCount = 700
        var result: [DicdataElement] = []
        for query in queries {
            guard let louds = self.loadLOUDS(query: query, state: state) else { continue }
            let indices = louds.prefixNodeIndices(charOptions: charOptions, maxCount: maxCount)
            let entries = self.getDicdataFromLoudstxt3(identifier: query, indices: indices, state: state)
            result.append(contentsOf: entries.filter {
                query == "user" || query == "memory" || Self.predictionUsable[$0.rcid]
            })
        }
        if state.learningMemoryManager.enabled {
            result.append(contentsOf: self.filterLearned(state.learningMemoryManager.temporaryPrefixMatch(charOptions: charOptions, maxCount: maxCount), state: state))
        }
        return result
    }

    private func parseLoudstxt2FormattedEntry(from dataString: [some StringProtocol]) -> DicdataElement {
        let ruby = String(dataString[0])
        let word = dataString[1].isEmpty ? ruby : String(dataString[1])
        let lcid = Int(dataString[2]) ?? .zero
        let rcid = Int(dataString[3]) ?? lcid
        let mid = Int(dataString[4]) ?? .zero
        let value: PValue = PValue(dataString[5]) ?? -30.0
        return DicdataElement(word: word, ruby: ruby, lcid: lcid, rcid: rcid, mid: mid, value: value)
    }

    /// 補足的な辞書情報を得る。
    ///  - parameters:
    ///     - convertTarget: カタカナ変換済みの文字列
    /// - note
    ///     - 入力全体をカタカナとかひらがなに変換するやつは、Converter側でやっているので注意。
    func getWiseDicdata(
        convertTarget: String,
        surfaceRange: Range<Int>,
        fullText: [Character],
        keyboardLanguage: KeyboardLanguage
    ) -> [DicdataElement] {
        var result: [DicdataElement] = []
        result.append(contentsOf: self.getJapaneseNumberDicdata(head: convertTarget))
        // 直前・直後の数値チェックを高速に行う（全文字列から判断）
        do {
            let i = surfaceRange.lowerBound - 1
            let prevIsNumber = i >= 0 && fullText[i].isNumber
            let j = surfaceRange.upperBound
            let nextIsNumber = j < fullText.count && fullText[j].isNumber
            if !(prevIsNumber || nextIsNumber), let number = Int(convertTarget) {
                result.append(DicdataElement(ruby: convertTarget, cid: CIDData.数.cid, mid: MIDData.小さい数字.mid, value: -14))
                if Double(number) <= 1E12 && -1E12 <= Double(number), let kansuji = self.numberFormatter.string(from: NSNumber(value: number)) {
                    result.append(DicdataElement(word: kansuji, ruby: convertTarget, cid: CIDData.数.cid, mid: MIDData.小さい数字.mid, value: -16))
                }
            }
        }
        // convertTargetを英単語として候補に追加する
        if keyboardLanguage == .en_US, convertTarget.onlyRomanAlphabet {
            result.append(DicdataElement(ruby: convertTarget, cid: CIDData.固有名詞.cid, mid: MIDData.英単語.mid, value: -14))
        }
        // convertTargetが1文字のケースでは、ひらがな・カタカナに変換したものを候補に追加する
        if convertTarget.count == 1 {
            let katakana = convertTarget.toKatakana()
            let hiragana = convertTarget.toHiragana()
            if katakana == hiragana {
                // カタカナとひらがなが同じ場合（記号など）
                let element = DicdataElement(ruby: katakana, cid: CIDData.固有名詞.cid, mid: MIDData.一般.mid, value: -14)
                result.append(element)
            } else {
                // カタカナとひらがなが異なる場合は両方追加
                let hiraganaElement = DicdataElement(word: hiragana, ruby: katakana, cid: CIDData.固有名詞.cid, mid: MIDData.一般.mid, value: -13)
                let katakanaElement = DicdataElement(ruby: katakana, cid: CIDData.固有名詞.cid, mid: MIDData.一般.mid, value: HaniWordShortInput.singleKatakana ? HaniWordShortInput.singleKatakanaValue : -14)
                result.append(hiraganaElement)
                result.append(katakanaElement)
            }
        }
        // 記号変換
        if convertTarget.count == 1, let first = convertTarget.first {
            var value: PValue = -14
            let hs = Self.fullwidthToHalfwidth[first, default: first]

            if hs != first {
                result.append(DicdataElement(word: convertTarget, ruby: convertTarget, cid: CIDData.記号.cid, mid: MIDData.一般.mid, value: value))
                value -= 5.0
                result.append(DicdataElement(word: String(hs), ruby: convertTarget, cid: CIDData.記号.cid, mid: MIDData.一般.mid, value: value))
                value -= 5.0
            }
            if let fs = Self.halfwidthToFullwidth[first], fs != first {
                result.append(DicdataElement(word: convertTarget, ruby: convertTarget, cid: CIDData.記号.cid, mid: MIDData.一般.mid, value: value))
                value -= 5.0
                result.append(DicdataElement(word: String(fs), ruby: convertTarget, cid: CIDData.記号.cid, mid: MIDData.一般.mid, value: value))
                value -= 5.0
            }
        }
        if let group = Self.weakRelatingSymbolLookup[convertTarget] {
            var value: PValue = -34
            for symbol in group where symbol != convertTarget {
                result.append(DicdataElement(word: String(symbol), ruby: convertTarget, cid: CIDData.記号.cid, mid: MIDData.一般.mid, value: value))
                value -= 5.0
                if symbol.count == 1, let fs = Self.halfwidthToFullwidth[symbol.first!], fs != symbol.first {
                    result.append(DicdataElement(word: String(fs), ruby: convertTarget, cid: CIDData.記号.cid, mid: MIDData.一般.mid, value: value))
                    value -= 5.0
                }
            }
        }
        return result
    }

    // 記号に対する半角・全角変換
    private static let (fullwidthToHalfwidth, halfwidthToFullwidth) = zip(
        "＋ー＊＝・！＃％＆＇＂〜｜￡＄￥＠｀；：＜＞，．＼／＿￣－",
        "＋ー＊＝・！＃％＆＇＂〜｜￡＄￥＠｀；：＜＞，．＼／＿￣－".applyingTransform(.fullwidthToHalfwidth, reverse: false)!
    )
    .reduce(into: ([Character: Character](), [Character: Character]())) { (results: inout ([Character: Character], [Character: Character]), values: (Character, Character)) in
        results.0[values.0] = values.1
        results.1[values.1] = values.0
    }

    // 弱い類似(矢印同士のような関係)にある記号をグループにしたもの
    // 例えば→に対して⇒のような記号はより類似度が強いため、上位に出したい。これを実現する必要が生じた場合はstrongRelatingSymbolGroupsを新設する。
    // 宣言順不同
    // 1つを入れると他が出る、というイメージ
    // 半角と全角がある場合は半角のみ
    private static let weakRelatingSymbolGroups: [[String]] = [
        // 異体字セレクト用 (試験実装)
        ["高", "髙"], // ハシゴダカ
        ["斎", "斉", "齋", "齊"],
        ["澤", "沢"],
        ["気", "氣"],
        ["澁", "渋"],
        ["対", "對"],
        ["辻", "辻󠄀"],
        ["禰󠄀", "禰"],
        ["煉󠄁", "煉"],
        ["崎", "﨑"], // タツザキ
        ["栄", "榮"],
        ["吉", "𠮷"], // ツチヨシ
        ["橋", "𣘺", "槗", "𫞎"],
        ["浜", "濱", "濵"],
        ["鴎", "鷗"],
        ["学", "學"],
        ["角", "⻆"],
        ["亀", "龜"],
        ["桜", "櫻"],
        ["真", "眞"],

        // 記号変換
        ["☆", "★", "♡", "☾", "☽"],  // 星
        ["^", "＾"],  // ハット
        ["¥", "$", "¢", "€", "£", "₿"], // 通貨
        ["%", "‰"], // パーセント
        ["°", "℃", "℉"],
        ["◯"], // 図形
        ["*", "※", "✳︎", "✴︎"],   // こめ
        ["、", "。", "，", "．", "・", "…", "‥", "•"],
        ["+", "±", "⊕"],
        ["×", "❌", "✖️"],
        ["÷", "➗" ],
        ["<", "≦", "≪", "〈", "《", "‹", "«"],
        [">", "≧", "≫", "〉", "》", "›", "»"],
        ["「", "『", "（", "［", "《", "【"],
        ["」", "』", "）", "］", "》", "】"],
        ["「」", "『』", "（）", "［］", "《》", "【】"],
        ["(", "{", "<", "["],
        [")", "}", ">", "]"],
        ["()", "{}", "<>", "[]"],
        ["’", "“", "”", "„", "\"", "`", "'"],
        ["\"\"\"", "'''", "```"],
        ["=", "≒", "≠", "≡"],
        [":", ";"],
        ["!", "❗️", "❣️", "‼︎", "⁉︎", "❕", "‼️", "⁉️", "¡"],
        ["?", "❓", "⁉︎", "⁇", "❔", "⁉️", "¿"],
        ["〒", "〠", "℡", "☎︎"],
        ["々", "ヾ", "ヽ", "ゝ", "ゞ", "〃", "仝", "〻"],
        ["〆", "〼", "ゟ", "ヿ"], // 特殊仮名
        ["♂", "♀", "⚢", "⚣", "⚤", "⚥", "⚦", "⚧", "⚨", "⚩", "⚪︎", "⚲"], // ジェンダー記号
        ["→", "↑", "←", "↓", "↙︎", "↖︎", "↘︎", "↗︎", "↔︎", "↕︎", "↪︎", "↩︎", "⇆"], // 矢印
        ["♯", "♭", "♪", "♮", "♫", "♬", "♩", "𝄞", "𝄞"],  // 音符
        ["√", "∛", "∜"]  // 根号
    ]

    // 高速ルックアップ用（記号→同一グループ）
    private static let weakRelatingSymbolLookup: [String: [String]] = {
        var map: [String: [String]] = [:]
        for group in weakRelatingSymbolGroups {
            for c in group {
                map[c, default: []].append(contentsOf: group)
            }
        }
        return map.mapValues {
            Array($0.uniqued())
        }
    }()

    private func loadCCBinary(url: URL) -> [(Int32, Float)] {
        do {
            let binaryData = try Data(contentsOf: url, options: [.uncached])
            return binaryData.toArray(of: (Int32, Float).self)
        } catch {
            debug("Error: 品詞連接コストデータの読み込みに失敗しました。このエラーは深刻ですが、テスト時には無視できる場合があります。 Description: \(error.localizedDescription)")
            return []
        }
    }

    /// 動的ユーザ辞書からrubyに等しい語を返す。
    func getMatchDynamicUserDict(_ ruby: some StringProtocol, state: DicdataStoreState) -> [DicdataElement] {
        // azooKey-Windows (2026-11-04): 読みごとに引く (単語登録で数千語になるので。前は毎回すべてをなめた)
        state.dynamicUserDictionaryByRuby[String(ruby)] ?? []
    }

    /// 動的ユーザ辞書からrubyに先頭一致する語を返す。
    func getPrefixMatchDynamicUserDict(_ ruby: some StringProtocol, state: DicdataStoreState) -> [DicdataElement] {
        state.dynamicUserDictionary.filter {$0.ruby.hasPrefix(ruby)}
    }

    private func loadCCLine(_ former: Int) {
        let url = self.dictionaryURL.appending(path: "cb/\(former).binary", directoryHint: .notDirectory)
        let values = self.loadCCBinary(url: url)
        defer {
            self.ccParsed[former] = true
        }
        guard !values.isEmpty else {
            return
        }
        let (firstKey, firstValue) = values[0]
        assert(firstKey == -1)
        var line = [PValue](repeating: PValue(firstValue), count: self.cidCount)
        for (k, v) in values.dropFirst() {
            line[Int(k)] = PValue(v)
        }
        // HaniWord (iPad): 自立の動詞の活用の行ごとのまばらさを、活用形ごとのまとまりの控えで埋める (ConjugationRowBackoff)
        ConjugationRowBackoff.apply(to: &line)
        self.ccLines[former] = consume line
    }

    /// class idから連接確率を得る関数
    /// - Parameters:
    ///   - former: 左側の語のid
    ///   - latter: 右側の語のid
    /// - Returns:
    ///   連接確率の対数。
    /// - note:
    /// 特定の`former`に対して繰り返し`getCCValue`を実行する場合、`getCCLatter`を用いた方がアクセス効率が良い
    public func getCCValue(_ former: Int, _ latter: Int) -> PValue {
        if !self.ccParsed[former] {
            self.loadCCLine(former)
        }
        let value = self.ccLines[former]?[latter] ?? -25
        return HaniWordShortInput.adjustsConnection ? HaniWordShortInput.connectionValue(former, latter, value) : value
    }

    struct CCLatter: ~Copyable {
        let former: Int
        let ccLine: [PValue]?

        borrowing func get(_ latter: Int) -> PValue {
            let value = self.ccLine?[latter] ?? -25
            return HaniWordShortInput.adjustsConnection ? HaniWordShortInput.connectionValue(self.former, latter, value) : value
        }
    }

    /// 特定の`former`に対して繰り返し`getCCValue`を実行する場合、`getCCLatter`を用いた方がアクセス効率が良い
    func getCCLatter(_ former: Int) -> CCLatter {
        if !self.ccParsed[former] {
            self.loadCCLine(former)
        }
        return CCLatter(former: former, ccLine: self.ccLines[former])
    }

    /// meaning idから意味連接尤度を得る関数
    /// - Parameters:
    ///   - former: 左側の語のid
    ///   - latter: 右側の語のid
    /// - Returns:
    ///   意味連接確率の対数。
    /// - 要求があった場合ごとに確率値をパースして取得する。
    public func getMMValue(_ former: Int, _ latter: Int) -> PValue {
        if former == 500 || latter == 500 {
            return 0
        }
        return self.mmValue[former * self.midCount + latter]
    }

    /*
     文節の切れ目とは

     * 後置機能語→前置機能語
     * 後置機能語→内容語
     * 内容語→前置機能語
     * 内容語→内容語

     となる。逆に文節の切れ目にならないのは

     * 前置機能語→内容語
     * 内容語→後置機能語

     の二通りとなる。

     */
    /// class idから、文節かどうかを判断する関数。
    /// - Parameters:
    ///   - c_former: 左側の語のid
    ///   - c_latter: 右側の語のid
    /// - Returns:
    ///   そこが文節の境界であるかどうか。
    @inlinable static func isClause(_ former: Int, _ latter: Int) -> Bool {
        // EOSが基本多いので、この順の方がヒット率が上がると思われる。
        let latter_wordtype = Self.wordTypes[latter]
        if latter_wordtype == 3 {
            return false
        }
        let former_wordtype = Self.wordTypes[former]
        if former_wordtype == 3 {
            return false
        }
        if latter_wordtype == 0 {
            return former_wordtype != 0
        }
        if latter_wordtype == 1 {
            return former_wordtype != 0
        }
        return false
    }

    /// HaniWord (iPad): 英字 1 字の語 (表記＝読みの ASCII の英字・数字 1 字。日本語の入力で英字になった所は、変換器がその場で 1 字ずつ固有名詞の語にする) が続く所か。
    /// 文節の境目の決まりでは固有名詞のあとの固有名詞で切れるので、英字の語が 1 字ずつの文節になり、頭の文節の候補が 1 字になっていた。
    /// 続く所は文節を切らない (値と最良の道は替えない。替わるのは文節の切り方だけ)
    public static func continuesLatinRun(_ former: DicdataElement, _ latter: DicdataElement) -> Bool {
        Self.isLatinLetterWord(former) && Self.isLatinLetterWord(latter)
    }

    private static func isLatinLetterWord(_ element: DicdataElement) -> Bool {
        guard element.word.count == 1, element.word == element.ruby, let scalar = element.word.unicodeScalars.first else {
            return false
        }
        return scalar.isASCII && (scalar.properties.isAlphabetic || ("0"..."9").contains(Character(scalar)))
    }

    /// wordTypesの初期化時に使うのみ。
    private static let BOS_EOS_wordIDs: Set<Int> = [CIDData.BOS.cid, CIDData.EOS.cid]
    /// wordTypesの初期化時に使うのみ。
    private static let PREPOSITION_wordIDs: Set<Int> = [1315, 6, 557, 558, 559, 560]
    /// wordTypesの初期化時に使うのみ。
    private static let INPOSITION_wordIDs: Set<Int> = Set<Int>(
        Array(561..<868).chained(1283..<1297).chained(1306..<1310).chained(11..<53).chained(555..<557).chained(1281..<1283)
    ).union([1314, 3, 2, 4, 5, 1, 9])

    /*
     private static let POSTPOSITION_wordIDs: Set<Int> = Set<Int>((7...8).map{$0}
     + (54..<555).map{$0}
     + (868..<1281).map{$0}
     + (1297..<1306).map{$0}
     + (1310..<1314).map{$0}
     ).union([10])
     */

    /// - Returns:
    ///   - 3 when BOS/EOS
    ///   - 0 when preposition
    ///   - 1 when core
    ///   - 2 when postposition
    /// - データ1つあたり1Bなので、1.3KBくらいのメモリを利用する。
    public static let wordTypes = (0...1319).map(_judgeWordType)

    /// wordTypesの初期化時に使うのみ。
    private static func _judgeWordType(cid: Int) -> UInt8 {
        if Self.BOS_EOS_wordIDs.contains(cid) {
            return 3    // BOS/EOS
        }
        if Self.PREPOSITION_wordIDs.contains(cid) {
            return 0    // 前置
        }
        if Self.INPOSITION_wordIDs.contains(cid) {
            return 1 // 内容
        }
        return 2   // 後置
    }

    @inlinable static func includeMMValueCalculation(_ data: DicdataElement) -> Bool {
        // 非自立動詞
        if 895...1280 ~= data.lcid || 895...1280 ~= data.rcid {
            return true
        }
        // 非自立名詞
        if 1297...1305 ~= data.lcid || 1297...1305 ~= data.rcid {
            return true
        }
        // 内容語かどうか
        return wordTypes[data.lcid] == 1 || wordTypes[data.rcid] == 1
    }

    /// - データ1つあたり2Bなので、2.6KBくらいのメモリを利用する。
    static let penaltyRatio = (0...1319).map(_getTypoPenaltyRatio)

    /// penaltyRatioの初期化時に使うのみ。
    static func _getTypoPenaltyRatio(_ lcid: Int) -> PValue {
        // 助詞147...368, 助動詞369...554
        if 147...554 ~= lcid {
            return 2.5
        }
        return 1
    }

    /// 予測変換で終端になれない品詞id
    static let predictionUsable = (0...1319).map(_getPredictionUsable)
    /// penaltyRatioの初期化時に使うのみ。
    static func _getPredictionUsable(_ rcid: Int) -> Bool {
        // 連用タ接続
        // 次のコマンドにより機械的に生成`cat cid.txt | grep 連用タ | awk '{print $1}' | xargs -I {} echo -n "{}, "`
        if Set([33, 34, 50, 86, 87, 88, 103, 127, 128, 144, 397, 398, 408, 426, 427, 450, 457, 480, 687, 688, 703, 704, 727, 742, 750, 758, 766, 786, 787, 798, 810, 811, 829, 830, 831, 893, 973, 974, 975, 976, 977, 1007, 1008, 1009, 1010, 1063, 1182, 1183, 1184, 1185, 1186, 1187, 1188, 1189, 1190, 1191, 1192, 1193, 1194, 1240, 1241, 1242, 1243, 1268, 1269, 1270, 1271]).contains(rcid) {
            return false
        }
        // 仮定縮約
        // cat cid.txt | grep 仮定縮約 | awk '{print $1}' | xargs -I {} echo -n "{}, "
        if Set([15, 16, 17, 18, 41, 42, 59, 60, 61, 62, 63, 64, 94, 95, 109, 110, 111, 112, 135, 136, 379, 380, 381, 382, 402, 412, 413, 442, 443, 471, 472, 562, 572, 582, 591, 598, 618, 627, 677, 678, 693, 694, 709, 710, 722, 730, 737, 745, 753, 761, 770, 771, 791, 869, 878, 885, 896, 906, 917, 918, 932, 948, 949, 950, 951, 952, 987, 988, 989, 990, 1017, 1018, 1033, 1034, 1035, 1036, 1058, 1078, 1079, 1080, 1081, 1082, 1083, 1084, 1085, 1086, 1087, 1088, 1089, 1090, 1212, 1213, 1214, 1215]).contains(rcid) {
            return false
        }
        // 未然形
        // cat cid.txt | grep 未然形 | awk '{print $1}' | xargs -I {} echo -n "{}, "
        if Set([372, 406, 418, 419, 431, 437, 438, 455, 462, 463, 464, 495, 496, 504, 533, 534, 540, 551, 567, 577, 587, 595, 606, 614, 622, 630, 641, 647, 653, 659, 665, 672, 683, 684, 699, 700, 715, 716, 725, 733, 740, 748, 756, 764, 780, 781, 794, 806, 807, 823, 824, 825, 837, 842, 847, 852, 859, 865, 873, 881, 890, 901, 911, 925, 935, 963, 964, 965, 966, 967, 999, 1000, 1001, 1002, 1023, 1024, 1045, 1046, 1047, 1048, 1061, 1143, 1144, 1145, 1146, 1147, 1148, 1149, 1150, 1151, 1152, 1153, 1154, 1155, 1224, 1225, 1226, 1227, 1260, 1261, 1262, 1263, 1278]).contains(rcid) {
            return false
        }
        // 未然特殊
        // cat cid.txt | grep 未然特殊 | awk '{print $1}' | xargs -I {} echo -n "{}, "
        if Set([420, 421, 631, 782, 783, 795, 891, 936, 1156, 1157, 1158, 1159, 1160, 1161, 1162, 1163, 1164, 1165, 1166, 1167, 1168, 1228, 1229, 1230, 1231]).contains(rcid) {
            return false
        }
        // 未然ウ接続
        // cat cid.txt | grep 未然ウ接続 | awk '{print $1}' | xargs -I {} echo -n "{}, "
        if Set([25, 26, 46, 74, 75, 76, 99, 119, 120, 140, 389, 390, 405, 416, 417, 447, 476, 493, 494, 566, 576, 585, 594, 603, 621, 629, 671, 681, 682, 697, 698, 713, 714, 724, 732, 739, 747, 755, 763, 778, 779, 793, 804, 805, 820, 821, 822, 872, 880, 889, 900, 910, 923, 924, 934, 958, 959, 960, 961, 962, 995, 996, 997, 998, 1021, 1022, 1041, 1042, 1043, 1044, 1060, 1130, 1131, 1132, 1133, 1134, 1135, 1136, 1137, 1138, 1139, 1140, 1141, 1142, 1220, 1221, 1222, 1223, 1256, 1257, 1258, 1259]).contains(rcid) {
            return false
        }
        // 未然ヌ接続
        // cat cid.txt | grep 未然ヌ接続 | awk '{print $1}' | xargs -I {} echo -n "{}, "
        if Set([27, 28, 47, 77, 78, 79, 100, 121, 122, 141, 391, 392, 448, 477, 604]).contains(rcid) {
            return false
        }
        // 体言接続特殊
        // cat cid.txt | grep 体言接続特殊 | awk '{print $1}' | xargs -I {} echo -n "{}, "
        if Set([404, 564, 565, 574, 575, 600, 601, 620, 774, 775, 776, 777, 871, 887, 888, 898, 899, 908, 909, 921, 922, 1104, 1105, 1106, 1107, 1108, 1109, 1110, 1111, 1112, 1113, 1114, 1115, 1116, 1117, 1118, 1119, 1120, 1121, 1122, 1123, 1124, 1125, 1126, 1127, 1128, 1129]).contains(rcid) {
            return false
        }
        // 仮定形
        // cat cid.txt | grep 仮定形 | awk '{print $1}' | xargs -I {} echo -n "{}, "
        if Set([13, 14, 40, 56, 57, 58, 93, 107, 108, 134, 369, 377, 378, 401, 410, 411, 433, 434, 441, 452, 470, 483, 489, 490, 527, 528, 537, 542, 548, 561, 571, 581, 590, 597, 611, 617, 626, 636, 638, 644, 650, 656, 662, 668, 675, 676, 691, 692, 707, 708, 721, 729, 736, 744, 752, 760, 768, 769, 790, 800, 801, 814, 815, 816, 835, 840, 845, 850, 855, 862, 868, 877, 884, 895, 905, 915, 916, 931, 941, 943, 944, 945, 946, 947, 983, 984, 985, 986, 1015, 1016, 1029, 1030, 1031, 1032, 1057, 1065, 1066, 1067, 1068, 1069, 1070, 1071, 1072, 1073, 1074, 1075, 1076, 1077, 1208, 1209, 1210, 1211, 1248, 1249, 1250, 1251, 1276]).contains(rcid) {
            return false
        }
        // 「食べよ」のような命令形も除外する
        // 命令ｙｏ
        // cat cid.txt | grep 命令ｙｏ | awk '{print $1}' | xargs -I {} echo -n "{}, "
        if Set([373, 553, 569, 579, 589, 596, 609, 624, 634, 642, 648, 654, 660, 666, 673, 860, 866, 875, 903, 913, 928, 929, 939]).contains(rcid) {
            return false
        }
        return true
    }

    // 学習を有効にする語彙を決める。
    @inlinable static func needWValueMemory(_ data: DicdataElement) -> Bool {
        // 助詞、助動詞
        if 147...554 ~= data.lcid {
            return false
        }
        // 接頭辞
        if 557...560 ~= data.lcid {
            return false
        }
        // 接尾名詞を除去
        if 1297...1305 ~= data.lcid {
            return false
        }
        // 記号を除去
        if 6...9 ~= data.lcid {
            return false
        }
        if 0 == data.lcid || 1316 == data.lcid {
            return false
        }

        return true
    }
}
