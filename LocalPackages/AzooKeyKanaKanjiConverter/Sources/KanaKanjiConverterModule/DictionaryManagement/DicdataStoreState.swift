import Foundation
import SwiftUtils

package final class DicdataStoreState {
    init(dictionaryURL: URL) {
        self.learningMemoryManager = LearningManager(dictionaryURL: dictionaryURL)
    }

    var keyboardLanguage: KeyboardLanguage = .ja_JP
    private(set) var dynamicUserDictionary: [DicdataElement] = []
    /// azooKey-Windows (2026-11-04): 動的ユーザ辞書の読み → 語 (単語登録で数千語になるので、読みごとに引く。前は毎回すべてをなめた)
    private(set) var dynamicUserDictionaryByRuby: [String: [DicdataElement]] = [:]
    private(set) var dynamicUserShortcuts: [DicdataElement] = []
    var learningMemoryManager: LearningManager

    var userDictionaryURL: URL?
    var memoryURL: URL? {
        self.learningMemoryManager.config.memoryURL
    }

    private(set) var userDictionaryHasLoaded: Bool = false
    private(set) var userDictionaryLOUDS: LOUDS?

    // user_shortcuts 辞書
    private(set) var userShortcutsHasLoaded: Bool = false
    private(set) var userShortcutsLOUDS: LOUDS?

    private(set) var memoryHasLoaded: Bool = false
    private(set) var memoryLOUDS: LOUDS?
    private var staticConversionCacheEligibility: Bool?

    // MARK: HaniWord (iPad): 分野辞書 (専門語の辞書)
    // Windows 版の DicdataStore.domainIdentifiers・domainDirectoryURL・domainGeneration に当たるもの。
    // Windows 版は変換サーバーが static に置き、設定を読み直すたびに世代を上げて持ち物を捨てる。
    // iPad 版は変換器の状態 (この型) に持ち、updateDomainDictionaries で替わったときに、使わなくなった分野の持ち物を捨てる

    /// 分野辞書の置き場 (`domain_<名前>.louds`・`.loudschars2`・`domain_<名前><番号>.loudstxt3`)。nil なら分野辞書を引かない
    private(set) var domainDirectoryURL: URL?
    /// 引く分野辞書の名前 (`domain_<名前>`)。並びは引く順
    private(set) var domainIdentifiers: [String] = []
    /// 引いた語に isReadingCorrection の印を付ける分野辞書 (読み間違いの本来の形。Windows 版の readingCorrectionDomains)
    private(set) var readingCorrectionDomains: Set<String> = []
    /// 引いた語に isRareSpelling の印を付ける分野辞書 (常用外の字の表記。Windows 版の rareSpellingDomains)
    private(set) var rareSpellingDomains: Set<String> = []
    /// 読んだ分野辞書の LOUDS。読めなかったものも nil で覚えて、引くたびに開き直さない
    private var domainLOUDSCache: [String: LOUDS?] = [:]
    /// 読んだ分野辞書の .loudstxt3 (写像) を分野・番号ごとに。読めなかったものは nil で覚える。
    /// 持たずに引くたびにファイルを開くと、1 キーごとの待ちが延びた (Windows 版 2026-10-22 の測り)
    private var domainLoudstxtCache: [String: [Int: Data?]] = [:]
    /// HaniWord (iPad): 変換に出さない「語と読みの組」("表記<TAB>読み (カタカナ)" → 先頭か助詞の直後のときだけ避けるか)。
    /// Windows 版の reading_suppress.tsv (本来とは違う、崩れた読みで辞書に入っている語。査/マルサ・決して/ケシテ)。KanaKanjiConverter.updateSuppressedReadings で置く
    private(set) var suppressedReadings: [String: Bool] = [:]

    /// HaniWord (iPad): 予測 (読みの続きを補う候補) を絞る分野辞書と、絞り方。minimumRatio が nil なら予測には出さない、
    /// 数なら打った読みがその語の読みのその割合以上のときだけ出す (読みがちょうど合う変換には、どちらでも今までどおり出る)
    private(set) var predictionRestrictedDomains: Set<String> = []
    private(set) var predictionMinimumRatio: Double?

    /// 予測を絞る分野辞書を替える。替わったら真を返す
    @discardableResult
    func updateDomainPredictionRestriction(domains: Set<String>, minimumRatio: Double?) -> Bool {
        guard domains != self.predictionRestrictedDomains || minimumRatio != self.predictionMinimumRatio else {
            return false
        }
        self.predictionRestrictedDomains = domains
        self.predictionMinimumRatio = minimumRatio
        return true
    }

    /// HaniWord (iPad): 辞書の変換の頭をつなぐ左の語の右の品詞 (新しく打ち始めた所のすぐ左が英字の語なら 名詞・一般)。nil なら文の頭 (BOS)
    private(set) var leftContextRcid: Int?

    /// 左の語の右の品詞を替える。替わったら真を返す (呼んだ側は、作りかけの格子を捨てる)
    @discardableResult
    func updateLeftContextRcid(_ rcid: Int?) -> Bool {
        guard rcid != self.leftContextRcid else {
            return false
        }
        self.leftContextRcid = rcid
        self.staticConversionCacheEligibility = nil
        return true
    }

    /// 変換に出さない語と読みの組を替える。替わったら真を返す (呼んだ側は、作りかけの格子を捨てる)
    @discardableResult
    func updateSuppressedReadings(_ table: [String: Bool]) -> Bool {
        guard table != self.suppressedReadings else {
            return false
        }
        self.suppressedReadings = table
        self.staticConversionCacheEligibility = nil
        return true
    }

    /// HaniWord (iPad): 辞書にある語の値 (重み) の上書き ("読み (カタカナ)<TAB>表記" → 値)。Windows 版の DicdataStore.valueOverrides (value_adjustments.tsv)。
    /// 学習の語には効かせない。KanaKanjiConverter.updateValueOverrides で置く
    private(set) var valueOverrides: [String: PValue] = [:]

    /// 語の値の上書きを替える。替わったら真を返す (呼んだ側は、作りかけの格子を捨てる)
    @discardableResult
    func updateValueOverrides(_ table: [String: PValue]) -> Bool {
        guard table != self.valueOverrides else {
            return false
        }
        self.valueOverrides = table
        self.staticConversionCacheEligibility = nil
        return true
    }

    /// 分野辞書の 1 ファイルの大きさの上限 (配っている 11 分野では最大 60KB ほど)
    static let domainFileMaxBytes = 8 << 20

    /// 分野辞書の名前として使えるか (`domain_` ＋ 英小文字・数字・_ の 1〜32 字。ファイル名に使うので、置き場の外を指せないように)
    static func isDomainIdentifier(_ identifier: String) -> Bool {
        guard identifier.hasPrefix("domain_") else {
            return false
        }
        let name = identifier.dropFirst("domain_".count)
        return (1 ... 32).contains(name.count) && name.unicodeScalars.allSatisfy {
            ("a" ... "z").contains($0) || ("0" ... "9").contains($0) || $0 == "_"
        }
    }

    /// 分野辞書の置き場と、引く分野・印を付ける分野を替える。替わったら真を返す (呼んだ側は、作りかけの格子を捨てる)。
    /// 使わなくなった分野の持ち物は捨て、次にオンにしたときに読み直す。置き場が替わったら全部読み直す。
    /// 名前として使えないものと、重なった名前は外す
    @discardableResult
    func updateDomainDictionaries(
        directoryURL: URL?,
        identifiers: [String],
        readingCorrectionIdentifiers: Set<String> = [],
        rareSpellingIdentifiers: Set<String> = []
    ) -> Bool {
        var valid: [String] = []
        if directoryURL != nil {
            for identifier in identifiers where Self.isDomainIdentifier(identifier) && !valid.contains(identifier) {
                valid.append(identifier)
            }
        }
        let readingCorrections = readingCorrectionIdentifiers.intersection(valid)
        let rareSpellings = rareSpellingIdentifiers.intersection(valid)
        guard directoryURL != self.domainDirectoryURL || valid != self.domainIdentifiers
                || readingCorrections != self.readingCorrectionDomains || rareSpellings != self.rareSpellingDomains else {
            return false
        }
        self.readingCorrectionDomains = readingCorrections
        self.rareSpellingDomains = rareSpellings
        if directoryURL != self.domainDirectoryURL {
            self.domainLOUDSCache = [:]
            self.domainLoudstxtCache = [:]
        } else {
            let kept = Set(valid)
            self.domainLOUDSCache = self.domainLOUDSCache.filter { kept.contains($0.key) }
            self.domainLoudstxtCache = self.domainLoudstxtCache.filter { kept.contains($0.key) }
        }
        self.domainDirectoryURL = directoryURL
        self.domainIdentifiers = valid
        self.staticConversionCacheEligibility = nil
        return true
    }

    /// 分野辞書の LOUDS (最初に引いたときに読む)。引く分野に無い名前・読めないものは nil
    func domainLOUDS(_ identifier: String) -> LOUDS? {
        guard let directory = self.domainDirectoryURL, self.domainIdentifiers.contains(identifier) else {
            return nil
        }
        if let cached = self.domainLOUDSCache[identifier] {
            return cached
        }
        let louds = LOUDS.loadDomainDictionary(identifier, directoryURL: directory, maxBytes: Self.domainFileMaxBytes)
        if louds == nil {
            debug("HaniWord: 分野辞書 \(identifier) の LOUDS を読めませんでした")
        }
        // 読めなかったことも覚える (.some(nil))
        self.domainLOUDSCache[identifier] = .some(louds)
        return louds
    }

    /// 分野辞書の .loudstxt3 の番号 shard のファイル (最初に引いたときに写像する)。引く分野に無い名前・読めないものは nil
    func domainLoudstxt(_ identifier: String, shard: Int) -> Data? {
        guard let directory = self.domainDirectoryURL, self.domainIdentifiers.contains(identifier) else {
            return nil
        }
        if let cached = self.domainLoudstxtCache[identifier]?[shard] {
            return cached
        }
        let data = LOUDS.mapDomainLoudstxt3(identifier, shard: shard, directoryURL: directory, maxBytes: Self.domainFileMaxBytes)
        self.domainLoudstxtCache[identifier, default: [:]][shard] = .some(data)
        return data
    }

    func updateUserDictionaryURL(_ newURL: URL, forceReload: Bool) {
        if self.userDictionaryURL != newURL || forceReload {
            self.userDictionaryURL = newURL
            self.staticConversionCacheEligibility = nil
            self.userDictionaryLOUDS = nil
            self.userDictionaryHasLoaded = false
            self.userShortcutsLOUDS = nil
            self.userShortcutsHasLoaded = false
        }
    }

    func updateKeyboardLanguage(_ newLanguage: KeyboardLanguage) {
        self.keyboardLanguage = newLanguage
    }

    func updateLearningConfig(_ newConfig: LearningConfig) {
        if self.learningMemoryManager.config != newConfig {
            self.staticConversionCacheEligibility = nil
            let updated = self.learningMemoryManager.updateConfig(newConfig)
            if updated {
                self.resetMemoryLOUDSCache()
            }
        }
    }

    func updateMemoryLOUDS(_ newLOUDS: LOUDS?) {
        self.memoryLOUDS = newLOUDS
        self.memoryHasLoaded = true
    }

    func updateUserDictionaryLOUDS(_ newLOUDS: LOUDS?) {
        self.userDictionaryLOUDS = newLOUDS
        self.userDictionaryHasLoaded = true
    }

    func updateUserShortcutsLOUDS(_ newLOUDS: LOUDS?) {
        self.userShortcutsLOUDS = newLOUDS
        self.userShortcutsHasLoaded = true
    }

    @available(*, deprecated, message: "This API is deprecated. Directly update the state instead.")
    func updateIfRequired(options: ConvertRequestOptions) {
        if options.keyboardLanguage != self.keyboardLanguage {
            self.keyboardLanguage = options.keyboardLanguage
        }
        self.updateUserDictionaryURL(options.sharedContainerURL, forceReload: false)
        let learningConfig = LearningConfig(learningType: options.learningType, maxMemoryCount: options.maxMemoryCount, memoryURL: options.memoryDirectoryURL)
        self.updateLearningConfig(learningConfig)
    }

    func importDynamicUserDictionary(_ dicdata: [DicdataElement], shortcuts: [DicdataElement] = []) {
        self.staticConversionCacheEligibility = nil
        self.dynamicUserDictionary = dicdata
        // azooKey-Windows (2026-11-04): ほかの印 (単語登録の isUserRegistered) は残す (前は印を上書きしていた)
        self.dynamicUserDictionary.mutatingForEach {
            $0.metadata.insert(.isFromUserDictionary)
        }
        self.dynamicUserDictionaryByRuby = Dictionary(grouping: self.dynamicUserDictionary, by: \.ruby)
        self.dynamicUserShortcuts = shortcuts
        self.dynamicUserShortcuts.mutatingForEach {
            $0.metadata = .isFromUserDictionary
        }
    }

    /// 辞書状態を跨いで変換結果を共有しても安全かを返す。
    ///
    /// 学習・動的辞書・永続ユーザ辞書のいずれかが有効な場合は、同じ入力でも
    /// 候補列が変わり得るため共有しない。
    func canShareStaticConversionResults() -> Bool {
        if let staticConversionCacheEligibility {
            return staticConversionCacheEligibility
        }
        // HaniWord (iPad): 分野辞書を引くときも、分野の選びで候補が変わるので共有しない
        guard self.learningMemoryManager.config.learningType == .nothing,
              self.dynamicUserDictionary.isEmpty,
              self.dynamicUserShortcuts.isEmpty,
              self.domainIdentifiers.isEmpty,
              self.suppressedReadings.isEmpty,
              self.valueOverrides.isEmpty,
              self.leftContextRcid == nil else {
            self.staticConversionCacheEligibility = false
            return false
        }
        guard let userDictionaryURL else {
            self.staticConversionCacheEligibility = true
            return true
        }
        let userDictionaryFiles = [
            "user.loudschars2",
            "user.louds",
            "user_shortcuts.loudschars2",
            "user_shortcuts.louds"
        ]
        let hasUserDictionaryFile = userDictionaryFiles.contains {
            FileManager.default.fileExists(
                atPath: userDictionaryURL.appendingPathComponent($0).path
            )
        }
        self.staticConversionCacheEligibility = !hasUserDictionaryFile
        return !hasUserDictionaryFile
    }

    private func resetMemoryLOUDSCache() {
        self.memoryLOUDS = nil
        self.memoryHasLoaded = false
    }

    func saveMemory() {
        if self.learningMemoryManager.save() {
            self.resetMemoryLOUDSCache()
        }
    }

    func resetMemory() {
        self.learningMemoryManager.resetMemory()
        self.resetMemoryLOUDSCache()
    }

    func forgetMemory(_ candidate: Candidate) {
        // 終わりの語の品詞を直して覚えた物 (learnedAsSelected) も一緒に忘れる
        self.learningMemoryManager.forgetMemory(data: candidate.data + HaniWordLearningLift.learnedAsSelected(candidate.data).suffix(1))
        self.resetMemoryLOUDSCache()
    }

    // 学習を反映する
    // TODO: previousの扱いを改善したい
    /// - units: 回数に足す数 (HaniWord: 確定の仕方ごと。HaniWordLearningLift.Strength。0 は覚えている語の最後に使った日だけを新しく)
    func updateLearningData(_ candidate: Candidate, with previous: DicdataElement?, units: UInt8 = HaniWordLearningLift.unitsPerSelection) {
        // 学習対象外の候補は無視
        if !candidate.isLearningTarget {
            return
        }
        let data = HaniWordLearningLift.learnedAsSelected(candidate.data)
        if let previous {
            // 直前に確定した語も、覚えたときと同じ形で数える (続けて選んだ回数が 2 つの形に割れないように)
            self.learningMemoryManager.update(data: HaniWordLearningLift.learnedAsSelected([previous]) + data, units: units)
        } else {
            self.learningMemoryManager.update(data: data, units: units)
        }
    }
    /// HaniWord (iPad): 覚えている語の最後に使った日だけを新しくする (回数は足さない)
    func touchLearningData(_ data: [DicdataElement]) {
        self.learningMemoryManager.touch(data: data)
    }

    // 予測変換に基づいて学習を反映する
    // TODO: previousの扱いを改善したい
    func updateLearningData(_ candidate: Candidate, with predictionCandidate: PostCompositionPredictionCandidate) {
        // 学習対象外の候補は無視
        if !candidate.isLearningTarget {
            return
        }
        switch predictionCandidate.type {
        case .additional(data: let data):
            self.learningMemoryManager.update(data: candidate.data, updatePart: data)
        case .replacement(targetData: let targetData, replacementData: let replacementData):
            self.learningMemoryManager.update(data: candidate.data.dropLast(targetData.count), updatePart: replacementData)
        }
    }
}
