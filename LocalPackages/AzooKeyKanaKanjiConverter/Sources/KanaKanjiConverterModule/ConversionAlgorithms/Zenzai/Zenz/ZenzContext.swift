#if Zenzai || ZenzaiCPU
// Zenzai/ZenzaiCPU が有効でない場合、llama-mock.swift の実装が利用される
import llama
#endif
#if canImport(Darwin)
import Darwin
#endif

import Algorithms
import Foundation
import SwiftUtils

enum ZenzError: LocalizedError {
    case couldNotLoadModel(path: String)
    case couldNotLoadContext
    case couldNotLoadVocab

    var errorDescription: String? {
        switch self {
        case .couldNotLoadContext: return "failed to load context"
        case .couldNotLoadModel(path: let path): return "could not load model weight at \(path)"
        case .couldNotLoadVocab: return "failed to load vocab"
        }
    }
}

/// llama.cpp のバックエンドはプロセス単位で一度だけ初期化する。
///
/// `llama_backend_free()` は現在 MPI 用の後始末にしか使われないため、モデルや
/// コンテキストより先に解放される可能性があるプロセス終了時の明示解放は行わない。
enum ZenzBackend {
    private static let initialized: Void = {
        llama_backend_init()
    }()

    static func initializeIfNeeded() {
        _ = self.initialized
    }
}

private final class ZenzTokenArrayBox {
    init(_ tokens: [llama_token]) {
        self.tokens = tokens
    }

    let tokens: [llama_token]
}

struct ZenzResolvedConversionCacheKey: Equatable, Hashable {
    var input: [ComposingText.InputElement]
    var convertTarget: String
    var convertTargetCursorPosition: Int?
    var keyboardLanguage: KeyboardLanguage
    var versionDependentConfig: ConvertRequestOptions.ZenzaiVersionDependentMode
    var prefixConstraint: Kana2Kanji.PrefixConstraint
    var inferenceLimit: Int
}

struct ZenzDraftConversionCacheKey: Equatable, Hashable {
    var input: [ComposingText.InputElement]
    var convertTarget: String
    var convertTargetCursorPosition: Int?
    var keyboardLanguage: KeyboardLanguage
    var versionDependentConfig: ConvertRequestOptions.ZenzaiVersionDependentMode
    var prefixConstraint: Kana2Kanji.PrefixConstraint
}

struct ZenzDraftConversion {
    var resultPrevs: [RegisteredNode]
    var resultLatticeHead: ZenzResolvedLatticeHead
}

struct ZenzResolvedConversion {
    var resultPrevs: [RegisteredNode]
    var resultLatticeHead: ZenzResolvedLatticeHead
    var prefixConstraint: Kana2Kanji.PrefixConstraint
    var satisfyingCandidate: Candidate
}

struct ZenzResolvedLatticeNode: Hashable {
    var data: DicdataElement
    var range: Lattice.LatticeRange
}

final class ZenzResolvedLatticeHead: @unchecked Sendable {
    init(nodes: [ZenzResolvedLatticeNode]) {
        self.nodes = nodes
        self.fingerprint = nodes.hashValue
    }

    let nodes: [ZenzResolvedLatticeNode]
    let fingerprint: Int
}

private final class ZenzResolvedConversionCache: @unchecked Sendable {
    private struct Entry {
        var value: ZenzResolvedConversion
        var accessIndex: UInt64
    }

    init(capacity: Int) {
        self.capacity = capacity
    }

    func value(for key: ZenzResolvedConversionCacheKey) -> ZenzResolvedConversion? {
        self.lock.withLock {
            guard var entry = self.entries[key] else {
                return nil
            }
            self.accessIndex &+= 1
            entry.accessIndex = self.accessIndex
            self.entries[key] = entry
            return entry.value
        }
    }

    func insert(_ value: ZenzResolvedConversion, for key: ZenzResolvedConversionCacheKey) {
        var value = value
        self.lock.withLock {
            // 逐次入力では最大辞書長を超えた後の先頭候補が同一になる。
            // 不変配列を既存entryと共有し、prefixごとの重複保持を避ける。
            if let sharedHead = self.entries.values.lazy.map({
                $0.value.resultLatticeHead
            }).first(where: {
                $0.fingerprint == value.resultLatticeHead.fingerprint
                    && $0.nodes == value.resultLatticeHead.nodes
            }) {
                value.resultLatticeHead = sharedHead
            }
            self.accessIndex &+= 1
            self.entries[key] = Entry(value: value, accessIndex: self.accessIndex)
            if self.entries.count > self.capacity,
               let oldestKey = self.entries.min(by: {
                   $0.value.accessIndex < $1.value.accessIndex
               })?.key {
                self.entries.removeValue(forKey: oldestKey)
            }
        }
    }

    private let capacity: Int
    private var entries: [ZenzResolvedConversionCacheKey: Entry] = [:]
    private var accessIndex: UInt64 = 0
    private let lock = NSLock()
}

/// 同じ辞書状態・入力・制約から得た不変のdraft経路を共有するLRU cache。
/// 可変な探索状態を含むlattice本体は保持しない。
final class ZenzDraftConversionCache: @unchecked Sendable {
    private struct Entry {
        var value: ZenzDraftConversion
        var accessIndex: UInt64
    }

    init(capacity: Int) {
        self.capacity = capacity
    }

    func value(for key: ZenzDraftConversionCacheKey) -> ZenzDraftConversion? {
        self.lock.withLock {
            guard var entry = self.entries[key] else { return nil }
            self.accessIndex &+= 1
            entry.accessIndex = self.accessIndex
            self.entries[key] = entry
            return entry.value
        }
    }

    func insert(_ value: ZenzDraftConversion, for key: ZenzDraftConversionCacheKey) {
        var value = value
        self.lock.withLock {
            if let sharedHead = self.entries.values.lazy.map({
                $0.value.resultLatticeHead
            }).first(where: {
                $0.fingerprint == value.resultLatticeHead.fingerprint
                    && $0.nodes == value.resultLatticeHead.nodes
            }) {
                value.resultLatticeHead = sharedHead
            }
            self.accessIndex &+= 1
            self.entries[key] = Entry(value: value, accessIndex: self.accessIndex)
            if self.entries.count > self.capacity,
               let oldestKey = self.entries.min(by: {
                   $0.value.accessIndex < $1.value.accessIndex
               })?.key {
                self.entries.removeValue(forKey: oldestKey)
            }
        }
    }

    private let capacity: Int
    private var entries: [ZenzDraftConversionCacheKey: Entry] = [:]
    private var accessIndex: UInt64 = 0
    private let lock = NSLock()
}

/// 1つの`KanaKanjiConverter`内で再利用するZenzaiのメモ化キャッシュ。
///
/// モデルやnative contextとは所有者を分け、別Converter間では共有しない。一方、
/// `stopComposition()`は入力中の状態だけを終了するAPIなので、このキャッシュは
/// compositionを跨いで保持する。
final class ZenzaiMemoizationCache: @unchecked Sendable {
    init(
        evaluationCapacity: Int = 256,
        resolvedConversionCapacity: Int = 64,
        draftConversionCapacity: Int = 128,
        promptTokenCapacity: Int = 128
    ) {
        self.evaluationCache = ZenzEvaluationCache(capacity: evaluationCapacity)
        self.resolvedConversionCache = ZenzResolvedConversionCache(
            capacity: resolvedConversionCapacity
        )
        self.draftConversionCache = ZenzDraftConversionCache(
            capacity: draftConversionCapacity
        )
        self.evaluationPromptTokenCache.countLimit = promptTokenCapacity
    }

    func cachedEvaluation(for key: ZenzEvaluationCacheKey) -> CandidateEvaluationResult? {
        self.evaluationCache.value(for: key)
    }

    func cacheEvaluation(_ result: CandidateEvaluationResult, for key: ZenzEvaluationCacheKey) {
        self.evaluationCache.insert(result, for: key)
    }

    func cachedResolvedConversion(
        for key: ZenzResolvedConversionCacheKey
    ) -> ZenzResolvedConversion? {
        self.resolvedConversionCache.value(for: key)
    }

    func cacheResolvedConversion(
        _ value: ZenzResolvedConversion,
        for key: ZenzResolvedConversionCacheKey
    ) {
        self.resolvedConversionCache.insert(value, for: key)
    }

    func cachedDraftConversion(for key: ZenzDraftConversionCacheKey) -> ZenzDraftConversion? {
        self.draftConversionCache.value(for: key)
    }

    func cacheDraftConversion(
        _ value: ZenzDraftConversion,
        for key: ZenzDraftConversionCacheKey
    ) {
        self.draftConversionCache.insert(value, for: key)
    }

    func cachedEvaluationPromptTokens(for prompt: String) -> [llama_token]? {
        self.evaluationPromptTokenCache.object(forKey: prompt as NSString)?.tokens
    }

    func cacheEvaluationPromptTokens(_ tokens: [llama_token], for prompt: String) {
        self.evaluationPromptTokenCache.setObject(
            ZenzTokenArrayBox(tokens),
            forKey: prompt as NSString
        )
    }

    private let evaluationCache: ZenzEvaluationCache
    private let resolvedConversionCache: ZenzResolvedConversionCache
    private let draftConversionCache: ZenzDraftConversionCache
    private let evaluationPromptTokenCache = NSCache<NSString, ZenzTokenArrayBox>()
}

/// 読み取り専用のGGUFモデルを複数の推論コンテキスト間で共有する。
///
/// KV cacheなどの可変状態は`ZenzContext`側に残し、モデルの重みとvocabularyだけを
/// 共有することで、同じモデルを利用するConverterごとの再ロードを避ける。
final class SharedZenzModel {
    init(path: String) throws {
        ZenzBackend.initializeIfNeeded()
        var modelParams = llama_model_default_params()
        modelParams.use_mmap = true
        #if ZenzaiCPU
        modelParams.n_gpu_layers = 0
        modelParams.split_mode = LLAMA_SPLIT_MODE_NONE
        guard let cpuDevice = ggml_backend_dev_by_type(GGML_BACKEND_DEVICE_TYPE_CPU) else {
            debug("Could not find CPU backend")
            throw ZenzError.couldNotLoadModel(path: path)
        }
        // NULL終端のCPU-onlyデバイスリストを渡す。`n_gpu_layers = 0`だけでは
        // llama.cppがMetalデバイスも列挙し、context生成時に初期化してしまう。
        var devices = [cpuDevice, nil]
        let loadedModel = devices.withUnsafeMutableBufferPointer { buffer in
            modelParams.devices = buffer.baseAddress
            return llama_model_load_from_file(path, modelParams)
        }
        #else
        let loadedModel = llama_model_load_from_file(path, modelParams)
        #endif
        guard let model = loadedModel else {
            debug("Could not load model at \(path)")
            throw ZenzError.couldNotLoadModel(path: path)
        }
        guard let vocab = llama_model_get_vocab(model) else {
            llama_model_free(model)
            debug("Could not load vocab!")
            throw ZenzError.couldNotLoadVocab
        }
        self.model = model
        self.vocab = vocab
    }

    deinit {
        llama_model_free(self.model)
    }

    let model: OpaquePointer
    let vocab: OpaquePointer
}

/// 同時に強参照するモデルを1個に制限する、プロセス共通のモデルキャッシュ。
///
/// `NSCache`にすることでメモリプレッシャー時にはモデルを解放できる。呼び出し側の
/// `ZenzContext`もモデルを強参照するため、使用中のモデルが解放されることはない。
final class SharedZenzModelCache: @unchecked Sendable {
    static let shared = SharedZenzModelCache()

    private init() {
        self.cache.countLimit = 1
    }

    func model(path: String) throws -> SharedZenzModel {
        try self.lock.withLock {
            let key = path as NSString
            if let cached = self.cache.object(forKey: key) {
                return cached
            }
            let model = try SharedZenzModel(path: path)
            self.cache.setObject(model, forKey: key)
            return model
        }
    }

    private let cache = NSCache<NSString, SharedZenzModel>()
    private let lock = NSLock()
}

final class ZenzContext {
    private let sharedModel: SharedZenzModel
    /// llama.cpp の計算の場。HaniWord: ZenzInfer で計算している間は作らない (loadedContext)
    private var context: OpaquePointer?
    /// HaniWord: ZenzInfer の計算の場 (使うときに 1 度だけ開く。開けなければ llama.cpp で計算する)
    private let path: String
    private lazy var zenzInfer = HaniWordZenzInferEngine(path: self.path, threads: Self.inferenceThreadCount, context: Int(self.n_len), vocabSize: self.vocabSize)
    private var batch: llama_batch
    private var prevInputBySeq: [llama_seq_id: [llama_token]] = [:]

    private let n_len: Int32 = 512
    private let evalSeqId: llama_seq_id = 0
    private let inputPredictionSeqId: llama_seq_id = 1

    private init(sharedModel: SharedZenzModel, path: String) {
        self.sharedModel = sharedModel
        self.path = path
        self.batch = llama_batch_init(512, 0, 1)
    }

    deinit {
        llama_batch_free(self.batch)
        if let context {
            llama_free(context)
        }
    }

    private static var ctx_params: llama_context_params {
        let n_threads = self.inferenceThreadCount
        debug("Using \(n_threads) threads")
        var ctx_params = llama_context_default_params()
        ctx_params.n_ctx = 512
        ctx_params.flash_attn = true
        ctx_params.n_threads       = Int32(n_threads)
        ctx_params.n_threads_batch = Int32(n_threads)
        ctx_params.n_batch = 512
        #if Zenzai || ZenzaiCPU
        ctx_params.n_ubatch = 64
        #endif
        // 推論時間は呼び出し側で計測する。llama.cpp内部の統計更新は不要。
        ctx_params.no_perf = true
        return ctx_params
    }

    /// 対話的な推論に使うCPUスレッド数を実行環境のトポロジーから決定する。
    ///
    /// Apple Siliconでは性能の異なるクラスタを跨ぐと短いdecodeのbarrier待ちが
    /// 増えるため、最高性能クラスタの物理コア数を利用する。それ以外の環境では
    /// OSへ応答性の余地を残しつつ、llama.cppの小規模モデルで過剰並列にならない
    /// よう8スレッドを上限とする。
    private static var inferenceThreadCount: Int {
        let activeProcessorCount = max(1, ProcessInfo.processInfo.activeProcessorCount)
        #if canImport(Darwin)
        let performanceCoreCount = self.sysctlInt32("hw.perflevel0.physicalcpu")
        #else
        let performanceCoreCount: Int? = nil
        #endif
        return self.selectInferenceThreadCount(
            activeProcessorCount: activeProcessorCount,
            performanceCoreCount: performanceCoreCount
        )
    }

    /// DarwinではmacOS/iOSともに最高性能クラスタを優先し、sysctl値を取得できない
    /// 端末やDarwin以外では論理CPU数から安全なフォールバックを選ぶ。
    static func selectInferenceThreadCount(
        activeProcessorCount: Int,
        performanceCoreCount: Int?
    ) -> Int {
        let activeProcessorCount = max(1, activeProcessorCount)
        if let performanceCoreCount,
           performanceCoreCount > 0,
           performanceCoreCount <= activeProcessorCount {
            return performanceCoreCount
        }
        let reservedProcessorCount = if activeProcessorCount >= 8 {
            2
        } else if activeProcessorCount >= 4 {
            1
        } else {
            0
        }
        return max(1, min(8, activeProcessorCount - reservedProcessorCount))
    }

    #if canImport(Darwin)
    private static func sysctlInt32(_ name: String) -> Int? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0, size == MemoryLayout<Int32>.size else {
            return nil
        }
        return Int(value)
    }
    #endif

    static func createContext(path: String) throws -> ZenzContext {
        let result = ZenzContext(sharedModel: try SharedZenzModelCache.shared.model(path: path), path: path)
        guard result.activeZenzInfer != nil || result.loadedContext() != nil else {
            throw ZenzError.couldNotLoadContext
        }
        return result
    }

    /// HaniWord: 設定で ZenzInfer を選んでいて、この端末・この重みで使えるなら、その計算の場
    private var activeZenzInfer: HaniWordZenzInferEngine? {
        HaniWordZenzInferSwitch.isEnabled ? self.zenzInfer : nil
    }

    /// HaniWord: 次の計算が ZenzInfer になるか
    var computesWithZenzInfer: Bool {
        self.activeZenzInfer != nil
    }

    /// llama.cpp の計算の場 (無ければ作る)
    private func loadedContext() -> OpaquePointer? {
        if let context {
            return context
        }
        var params = Self.ctx_params
        #if ZenzaiCPU
        // CPU 専用: KV / KQV 等の GPU オフロードを完全に無効化
        params.offload_kqv = false
        #endif
        guard let created = llama_init_from_model(self.sharedModel.model, params) else {
            debug("Could not load context!")
            return nil
        }
        self.context = created
        self.prevInputBySeq = [:]
        return created
    }

    func resetContext() throws {
        if let context {
            llama_free(context)
            self.context = nil
        }
        guard self.activeZenzInfer != nil || self.loadedContext() != nil else {
            throw ZenzError.couldNotLoadContext
        }
    }

    /// HaniWord: operation の間、cancellation に印が付いたらモデルの計算を途中でやめる (計算は「できなかった」= nil になる)
    func withCancellation<Result>(_ cancellation: HaniWordConversionCancellation?, _ operation: () -> Result) -> Result {
        guard let cancellation else {
            return operation()
        }
        if let zenzInfer = self.activeZenzInfer {
            zenzInfer.setCancellation(cancellation)
            defer {
                zenzInfer.setCancellation(nil)
            }
            return withExtendedLifetime(cancellation, operation)
        }
        guard let context = self.loadedContext() else {
            return operation()
        }
        llama_set_abort_callback(context, { data in
            data.map { Unmanaged<HaniWordConversionCancellation>.fromOpaque($0).takeUnretainedValue().isCancelled } ?? false
        }, Unmanaged.passUnretained(cancellation).toOpaque())
        defer {
            llama_set_abort_callback(context, nil, nil)
        }
        return withExtendedLifetime(cancellation, operation)
    }

    /// HaniWord: 計算が途中で終わったあとの片づけ。llama.cpp は途中までの分を戻すときに、置き場の番号を文の中の位置として消す
    /// (llama_kv_slot_restorer) ので、残りの KV は当てにならない。全部捨てて、次は頭から計算する
    private func forgetAfterFailedDecode() {
        if let context {
            llama_kv_cache_clear(context)
        }
        self.prevInputBySeq = [:]
    }

    private func getLogits(tokens: [llama_token], logits_start_index: Int = 0, seqId: llama_seq_id = 0) -> UnsafeMutablePointer<Float>? {
        // HaniWord: ZenzInfer は系列を 1 つだけ持つ (直前の計算と同じ頭の分を使い回す)。入りきらない長さは nil
        if let zenzInfer = self.activeZenzInfer {
            return zenzInfer.logits(tokens: tokens, first: logits_start_index)
        }
        guard let context = self.loadedContext() else {
            return nil
        }
        // HaniWord: 文脈 (n_ctx) と batch の置き場 (n_len) に入りきらない長さは計算しない。前は batch の置き場の外に書いて、プロセスごと落ちた。
        // 呼び手は「計算できなかった」として扱い、変換は辞書だけの答えになる。KV と前の入力の覚えには触らない (短くなれば続きから使える)
        guard tokens.count <= min(Int(llama_n_ctx(context)), Int(n_len)) else {
            debug("too long for the context:", tokens.count)
            return nil
        }
        let currentPrevInput = self.prevInputBySeq[seqId] ?? []
        var effectivePrevInput = currentPrevInput

        // Try to copy KV cache from the other sequence if it gives a longer prefix match.
        let otherSeqId: llama_seq_id? = if seqId == evalSeqId {
            inputPredictionSeqId
        } else if seqId == inputPredictionSeqId {
            evalSeqId
        } else {
            nil
        }
        if let otherSeqId, let otherPrevInput = self.prevInputBySeq[otherSeqId] {
            let currentPrefix = currentPrevInput.commonPrefix(with: tokens).count
            let otherPrefix = otherPrevInput.commonPrefix(with: tokens).count
            if otherPrefix > currentPrefix {
                let copiedPrefixCount = min(otherPrefix, logits_start_index)
                if copiedPrefixCount > 0 {
                    llama_kv_cache_seq_rm(context, seqId, 0, -1)
                    llama_kv_cache_seq_cp(context, otherSeqId, seqId, 0, llama_pos(copiedPrefixCount))
                    effectivePrevInput = otherPrevInput
                }
            }
        }

        // Manage KV cache: remove entries that differ from previous input
        let prefixCacheCount: Int
        do {
            let pos_max = llama_kv_cache_seq_pos_max(context, seqId)
            debug("pos max:", pos_max, "prevInput count:", effectivePrevInput.count, "tokens count:", tokens.count)
            let commonTokens = effectivePrevInput.commonPrefix(with: tokens)
            // Remove KV cache from position commonTokens.count onwards to recompute divergent part
            // removed range: [llama_pos(commonTokens.count), inf)
            prefixCacheCount = min(commonTokens.count, logits_start_index)
            llama_kv_cache_seq_rm(context, seqId, llama_pos(prefixCacheCount), -1)
            debug("new pos max:", llama_kv_cache_seq_pos_max(context, seqId), "commonTokens:", commonTokens.count)
        }
        self.batch.n_tokens = 0
        for i in tokens.indices.dropFirst(prefixCacheCount) {
            llama_batch_add(&self.batch, tokens[i], Int32(i), [seqId], logits: logits_start_index <= i)
        }
        // 評価
        if llama_decode(context, self.batch) != 0 {
            debug("llama_decode() failed")
            self.forgetAfterFailedDecode()
            return nil
        }
        // update cached input for next call (for KV cache management)
        self.prevInputBySeq[seqId] = tokens
        return llama_get_logits(context)
    }

    func normalizeForModel(_ text: String) -> String {
        self.preprocessText(text: text)
    }

    func encodeEvaluationPrompt(
        _ prompt: String,
        memoizationCache: ZenzaiMemoizationCache
    ) -> [llama_token] {
        if let cached = memoizationCache.cachedEvaluationPromptTokens(for: prompt) {
            return cached
        }
        let tokens = self.encode(prompt, addBOS: true, addEOS: false)
        memoizationCache.cacheEvaluationPromptTokens(tokens, for: prompt)
        return tokens
    }

    func encode(_ text: String, addBOS: Bool, addEOS: Bool = false) -> [llama_token] {
        self.tokenize(text: self.preprocessText(text: text), add_bos: addBOS, add_eos: addEOS)
    }

    func encodeRaw(_ text: String, addBOS: Bool, addEOS: Bool = false) -> [llama_token] {
        self.tokenize(text: text, add_bos: addBOS, add_eos: addEOS)
    }

    func evaluationLogits(tokens: [llama_token], startOffset: Int) -> UnsafeMutablePointer<Float>? {
        self.getLogits(tokens: tokens, logits_start_index: startOffset, seqId: evalSeqId)
    }

    func inputPredictionLogits(tokens: [llama_token], startOffset: Int) -> UnsafeMutablePointer<Float>? {
        self.getLogits(tokens: tokens, logits_start_index: startOffset, seqId: inputPredictionSeqId)
    }

    /// HaniWord: 候補の比べ直し (sequenceLogProbabilities) に使う系列の頭の番号 (0 は評価、1 は次の入力の予測)
    private static let scoringSeqId: llama_seq_id = 2
    /// 1 回の decode で読ませる節の数の目安。n_ubatch と同じにして、評価 1 回の logits の置き場より大きく取らせない
    private static let scoringNodeLimit = 64

    /// HaniWord: 同じプロンプトに続けて candidates (文の終わりの印まで) のそれぞれを書く対数確率 (Windows 版の scoreSequencesBatched)。
    /// 全部の候補に共通する頭の分は、順に効かないので足さない (値は候補どうしの差だけに意味がある)。
    /// プロンプトの KV は評価の系列のものを使い、候補の分は別の系列で計算してすぐ消す (評価の系列の使い回しはそのまま効く)。計算できなければ nil
    func sequenceLogProbabilities(promptTokens: [llama_token], candidates: [[llama_token]]) -> [Float]? {
        let sequences = candidates.map { promptTokens + $0 }
        guard sequences.count >= 2, let first = sequences.first else {
            return nil
        }
        let shared = sequences.dropFirst().reduce(first.count) { min($0, first.commonPrefix(with: $1).count) }
        guard shared >= 2, sequences.allSatisfy({ $0.count > shared }) else {
            return nil
        }
        if let zenzInfer = self.activeZenzInfer {
            return self.sequenceLogProbabilities(sequences, shared: shared, zenzInfer: zenzInfer)
        }
        guard let context = self.loadedContext() else {
            return nil
        }
        // 共通する頭 (最後の 1 トークンは候補と一緒に読ませる) を評価の系列に置く。直前の評価と同じ頭なら計算しない
        let head = Array(first.prefix(shared - 1))
        if (self.prevInputBySeq[evalSeqId] ?? []).commonPrefix(with: head).count < head.count,
           self.getLogits(tokens: head, logits_start_index: head.count - 1, seqId: evalSeqId) == nil {
            return nil
        }
        let tails = sequences.map { $0[(shared - 1)...] }
        let longest = tails.map { $0.count - 1 }.max() ?? 0
        let contextSize = Int(llama_n_ctx(context))
        func freeCells() -> Int {
            contextSize - self.prevInputBySeq.values.reduce(0) { $0 + $1.count }
        }
        if freeCells() < longest {
            // 長い入力: 予測の系列と、評価の系列の共通する頭より後ろを空ける
            llama_kv_cache_seq_rm(context, inputPredictionSeqId, 0, -1)
            self.prevInputBySeq[inputPredictionSeqId] = nil
            llama_kv_cache_seq_rm(context, evalSeqId, llama_pos(head.count), -1)
            self.prevInputBySeq[evalSeqId] = head
        }
        let capacity = freeCells()
        guard longest <= capacity else {
            return nil
        }
        let vocabSize = self.vocabSize
        var scores: [Float] = []
        scores.reserveCapacity(tails.count)
        while scores.count < tails.count {
            var tree = HaniWordTokenTree()
            for tail in tails[scores.count...] {
                if !tree.paths.isEmpty && tree.nodes.count + tail.count - 1 > min(Self.scoringNodeLimit, capacity) {
                    break
                }
                tree.append(tail, sequence: Self.scoringSeqId + llama_seq_id(tree.paths.count))
            }
            let sequenceIds = tree.paths.indices.map { Self.scoringSeqId + llama_seq_id($0) }
            defer {
                for id in sequenceIds {
                    llama_kv_cache_seq_rm(context, id, 0, -1)
                }
            }
            for id in sequenceIds {
                llama_kv_cache_seq_rm(context, id, 0, -1)
                llama_kv_cache_seq_cp(context, evalSeqId, id, 0, llama_pos(head.count))
            }
            var batch = llama_batch_init(numericCast(tree.nodes.count), 0, numericCast(sequenceIds.count))
            defer {
                llama_batch_free(batch)
            }
            batch.n_tokens = 0
            for node in tree.nodes {
                self.llama_batch_add(&batch, node.token, llama_pos(head.count + node.depth), node.sequences, logits: true)
            }
            guard llama_decode(context, batch) == 0, let logits = llama_get_logits(context) else {
                self.forgetAfterFailedDecode()
                return nil
            }
            // logits は batch に入れた順に、節 1 つに 1 行
            let normalizers = tree.nodes.indices.map { Self.logSumExp(logits + $0 * vocabSize, count: vocabSize) }
            for (path, tail) in zip(tree.paths, tails[scores.count...]) {
                scores.append(zip(path, tail.dropFirst()).reduce(into: 0) { sum, step in
                    sum += logits[step.0 * vocabSize + Int(step.1)] - normalizers[step.0]
                })
            }
        }
        return scores
    }

    /// 上の計算を ZenzInfer で (共通する頭のあとの分は、木の形で 1 度に読ませる)
    private func sequenceLogProbabilities(_ sequences: [[llama_token]], shared: Int, zenzInfer: HaniWordZenzInferEngine) -> [Float]? {
        let head = Array(sequences[0].prefix(shared - 1))
        let tails = sequences.map { $0[(shared - 1)...] }
        let capacity = Int(self.n_len) - head.count
        guard tails.allSatisfy({ $0.count - 1 <= capacity }) else {
            return nil
        }
        let vocabSize = self.vocabSize
        var scores: [Float] = []
        scores.reserveCapacity(tails.count)
        while scores.count < tails.count {
            var tree = HaniWordTokenTree()
            for tail in tails[scores.count...] {
                if !tree.paths.isEmpty && tree.nodes.count + tail.count - 1 > min(Self.scoringNodeLimit, capacity) {
                    break
                }
                tree.append(tail, sequence: llama_seq_id(tree.paths.count))
            }
            // 親の番号 + 1。頭は 1 本道、木の根 (共通する頭の最後のトークン) の親は頭の最後
            var parents = Array(0 ..< head.count) + Array(repeating: head.count, count: tree.nodes.count)
            for path in tree.paths {
                for (parent, child) in zip(path, path.dropFirst()) {
                    parents[head.count + child] = head.count + parent + 1
                }
            }
            guard let logits = zenzInfer.logits(tokens: head + tree.nodes.map(\.token), first: head.count, parents: parents) else {
                return nil
            }
            let normalizers = tree.nodes.indices.map { Self.logSumExp(logits + $0 * vocabSize, count: vocabSize) }
            for (path, tail) in zip(tree.paths, tails[scores.count...]) {
                scores.append(zip(path, tail.dropFirst()).reduce(into: 0) { sum, step in
                    sum += logits[step.0 * vocabSize + Int(step.1)] - normalizers[step.0]
                })
            }
        }
        return scores
    }

    private static func logSumExp(_ values: UnsafePointer<Float>, count: Int) -> Float {
        var maximum = -Float.infinity
        for i in 0 ..< count where values[i] > maximum {
            maximum = values[i]
        }
        var sum: Float = 0
        for i in 0 ..< count {
            sum += expf(values[i] - maximum)
        }
        return maximum + logf(sum)
    }

    /// HaniWord: 打った読み typed を 1 か所替えた読み alternatives が、打った読みよりどれだけ自然か (zenz が次のかなを選ぶ対数確率の和の差)。
    /// 打った読みを 1 度だけ読ませ、替え方ごとの「最初に変わる字」の点の差と prior (押した位置から見た替えやすさ) の和で limit 個に絞り、
    /// 残りを sequenceLogProbabilities でまとめて計算する。どの列も同じ終わりの印で終わること。返すのは絞った物の番号と差
    func readingGains(
        promptTokens: [llama_token],
        typed: [llama_token],
        alternatives: [(tokens: [llama_token], prior: Double)],
        limit: Int,
        floor: Double
    ) -> [(index: Int, gain: Float)]? {
        guard !promptTokens.isEmpty, typed.count >= 2, limit > 0, !alternatives.isEmpty,
              let logits = self.evaluationLogits(tokens: promptTokens + typed.dropLast(), startOffset: promptTokens.count - 1) else {
            return nil
        }
        let vocabSize = self.vocabSize
        let ranked = alternatives.indices.compactMap { index -> (index: Int, score: Double)? in
            let tokens = alternatives[index].tokens
            let shared = typed.commonPrefix(with: tokens).count
            guard shared < typed.count, shared < tokens.count else {
                return nil
            }
            // 同じ位置の点どうしの差なので、正規化の分は打ち消し合う
            let row = logits + shared * vocabSize
            return (index, alternatives[index].prior + Double(row[Int(tokens[shared])] - row[Int(typed[shared])]))
        }
        // いちばん見込みのある替え方でもここに届かなければ、残りは計算しない (正しく打った入力の多くはここで終わる)
        guard ranked.contains(where: { $0.score >= floor }) else {
            return []
        }
        let kept = ranked.sorted { $0.score != $1.score ? $0.score > $1.score : $0.index < $1.index }.prefix(limit).map(\.index)
        guard !kept.isEmpty,
              let scores = self.sequenceLogProbabilities(promptTokens: promptTokens, candidates: [typed] + kept.map { alternatives[$0].tokens }) else {
            return nil
        }
        return zip(kept, scores.dropFirst()).map { ($0, $1 - scores[0]) }
    }

    var vocabSize: Int {
        Int(llama_vocab_n_tokens(self.sharedModel.vocab))
    }

    var eosToken: llama_token {
        llama_vocab_eos(self.sharedModel.vocab)
    }

    func decodeTokens(_ tokens: [llama_token]) -> String {
        let cchars: [CChar] = tokens.flatMap(self.tokenToPiece)
        let data = Data(cchars.map { UInt8(bitPattern: $0) })
        return String(data: data, encoding: .utf8) ?? ""
    }

    private func llama_batch_add(_ batch: inout llama_batch, _ id: llama_token, _ pos: llama_pos, _ seq_ids: [llama_seq_id], logits: Bool) {
        batch.token   [Int(batch.n_tokens)] = id
        batch.pos     [Int(batch.n_tokens)] = pos
        batch.n_seq_id[Int(batch.n_tokens)] = Int32(seq_ids.count)
        for i in 0..<seq_ids.count {
            batch.seq_id[Int(batch.n_tokens)]![Int(i)] = seq_ids[i]
        }
        batch.logits  [Int(batch.n_tokens)] = logits ? 1 : 0
        batch.n_tokens += 1
    }

    private func preprocessText(text: String) -> String {
        // replace space into ideographic space (\u3000) for zenz tokenizer
        // replace newline into null for zenz tokenizer
        text.replacingOccurrences(of: " ", with: "\u{3000}").replacingOccurrences(of: "\n", with: "")
    }
    private func tokenize(text: String, add_bos: Bool, add_eos: Bool = false) -> [llama_token] {
        let utf8Count = text.utf8.count
        let n_tokens = utf8Count + (add_bos ? 1 : 0)
        let tokens = UnsafeMutablePointer<llama_token>.allocate(capacity: n_tokens)
        let tokenCount = llama_tokenize(self.sharedModel.vocab, text, Int32(utf8Count), tokens, Int32(n_tokens), add_bos, false)
        var swiftTokens: [llama_token] = if tokenCount < 0 {
            [llama_vocab_bos(self.sharedModel.vocab)]
        } else {
            (0..<tokenCount).map {tokens[Int($0)]}
        }
        tokens.deallocate()
        if add_eos {
            swiftTokens.append(llama_vocab_eos(self.sharedModel.vocab))
        }
        return swiftTokens
    }

    /// - note: The result does not contain null-terminator
    func tokenToPiece(token: llama_token) -> [CChar] {
        let result = UnsafeMutablePointer<Int8>.allocate(capacity: 8)
        result.initialize(repeating: Int8(0), count: 8)
        defer {
            result.deallocate()
        }
        let nTokens = llama_token_to_piece(self.sharedModel.vocab, token, result, 8, 0, false)

        if nTokens < 0 {
            let newResult = UnsafeMutablePointer<Int8>.allocate(capacity: Int(-nTokens))
            newResult.initialize(repeating: Int8(0), count: Int(-nTokens))
            defer {
                newResult.deallocate()
            }
            let nNewTokens = llama_token_to_piece(self.sharedModel.vocab, token, newResult, Int32(-nTokens), 0, false)
            let bufferPointer: UnsafeBufferPointer<Int8> = UnsafeBufferPointer(start: newResult, count: Int(nNewTokens))
            return Array(bufferPointer)
        } else {
            let bufferPointer: UnsafeBufferPointer<Int8> = UnsafeBufferPointer(start: result, count: Int(nTokens))
            return Array(bufferPointer)
        }
    }
}
