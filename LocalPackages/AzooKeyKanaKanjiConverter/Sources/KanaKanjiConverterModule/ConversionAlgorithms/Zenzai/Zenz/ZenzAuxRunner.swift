//
//  ZenzAuxRunner.swift
//  HaniWord: zenz のモデル (変換と同じ重みを共有) で、別の文脈を 2 つ持つ。
//  - 束の文脈: 追加の重み (adapter) を足し、プロンプトの続きを束で探して、終わった系列の表記を点の良い順に返す
//  - 点の文脈: 追加の重みなしで、読みを書く確率 (対数、EOS まで) を返す
//  変換の文脈 (ZenzContext) とは別なので、変換の状態は変えない
//

public import Foundation

#if Zenzai || ZenzaiCPU
import llama
#if canImport(Darwin)
import Darwin
#endif

public final class ZenzAuxRunner: @unchecked Sendable {
    private let sharedModel: SharedZenzModel
    private let adapterPath: String?
    private var adapter: OpaquePointer?
    private var beamContext: OpaquePointer?
    /// beamContext を作ったときの束の幅
    private var beamContextWidth = 0
    private var scoreContext: OpaquePointer?
    /// 最後の束の頭のトークンの数 (時間の記録用)
    public private(set) var lastPromptTokens = 0
    private let lock = NSLock()

    private static let beamContextSize: UInt32 = 512

    /// 束の文脈の大きさ (幅 8 までは 512、それより広い束は幅 1 本あたり 64)
    static func beamContextSize(width: Int) -> UInt32 {
        max(Self.beamContextSize, UInt32(64 * width))
    }
    private static let scoreContextSize: UInt32 = 128

    /// modelURL は変換と同じ zenz の重み、adapterURL は束の文脈に足す追加の重み (nil なら足さない)
    public init(modelURL: URL, adapterURL: URL?) throws {
        self.sharedModel = try SharedZenzModelCache.shared.model(path: modelURL.path)
        self.adapterPath = adapterURL?.path
    }

    deinit {
        self.releaseContexts()
    }

    private var vocab: OpaquePointer {
        self.sharedModel.vocab
    }

    private static var threadCount: Int32 {
        let active = max(1, ProcessInfo.processInfo.activeProcessorCount)
        #if canImport(Darwin)
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        if sysctlbyname("hw.perflevel0.physicalcpu", &value, &size, nil, 0) == 0, value > 0, Int(value) <= active {
            return value
        }
        #endif
        return Int32(max(1, min(4, active - 1)))
    }

    private static func contextParams(size: UInt32, sequences: UInt32) -> llama_context_params {
        var params = llama_context_default_params()
        params.n_ctx = size
        params.n_batch = size
        params.n_ubatch = 64
        params.n_seq_max = sequences
        params.n_threads = Self.threadCount
        params.n_threads_batch = Self.threadCount
        params.flash_attn = true
        params.no_perf = true
        #if ZenzaiCPU
        params.offload_kqv = false
        #endif
        return params
    }

    /// 文脈と追加の重みを放す (使わないときにメモリを返す)
    public func releaseContexts() {
        self.lock.lock()
        defer { self.lock.unlock() }
        if let beamContext {
            llama_free(beamContext)
            self.beamContext = nil
        }
        if let scoreContext {
            llama_free(scoreContext)
            self.scoreContext = nil
        }
        if let adapter {
            llama_adapter_lora_free(adapter)
            self.adapter = nil
        }
    }

    private func prepareBeamContext(width: Int) -> OpaquePointer? {
        if let beamContext {
            if self.beamContextWidth == width {
                return beamContext
            }
            // 幅が替わったら作り直す (束の本数と文脈の大きさが合わなくなる)
            llama_free(beamContext)
            self.beamContext = nil
        }
        guard let context = llama_init_from_model(self.sharedModel.model, Self.contextParams(size: Self.beamContextSize(width: width), sequences: UInt32(width))) else {
            return nil
        }
        if let adapterPath {
            guard let adapter = self.adapter ?? llama_adapter_lora_init(self.sharedModel.model, adapterPath),
                  llama_set_adapter_lora(context, adapter, 1.0) == 0 else {
                llama_free(context)
                return nil
            }
            self.adapter = adapter
        }
        self.beamContext = context
        self.beamContextWidth = width
        return context
    }

    private func prepareScoreContext() -> OpaquePointer? {
        if let scoreContext {
            return scoreContext
        }
        guard let context = llama_init_from_model(self.sharedModel.model, Self.contextParams(size: Self.scoreContextSize, sequences: 1)) else {
            return nil
        }
        self.scoreContext = context
        return context
    }

    private func tokenize(_ text: String, addBOS: Bool) -> [llama_token] {
        let count = text.utf8.count
        let capacity = count + (addBOS ? 1 : 0) + 8
        var tokens = [llama_token](repeating: 0, count: capacity)
        let n = llama_tokenize(self.vocab, text, Int32(count), &tokens, Int32(capacity), addBOS, false)
        return n < 0 ? [] : Array(tokens.prefix(Int(n)))
    }

    private func piece(_ token: llama_token) -> [UInt8] {
        var buffer = [CChar](repeating: 0, count: 32)
        var n = llama_token_to_piece(self.vocab, token, &buffer, Int32(buffer.count), 0, false)
        if n < 0 {
            buffer = [CChar](repeating: 0, count: Int(-n))
            n = llama_token_to_piece(self.vocab, token, &buffer, Int32(buffer.count), 0, false)
        }
        return n > 0 ? buffer.prefix(Int(n)).map { UInt8(bitPattern: $0) } : []
    }

    private static func add(_ batch: inout llama_batch, _ token: llama_token, _ position: Int32, _ sequence: llama_seq_id, logits: Bool) {
        let i = Int(batch.n_tokens)
        batch.token[i] = token
        batch.pos[i] = position
        batch.n_seq_id[i] = 1
        batch.seq_id[i]![0] = sequence
        batch.logits[i] = logits ? 1 : 0
        batch.n_tokens += 1
    }

    private struct Candidate {
        var score: Float
        var parent: Int
        var token: llama_token
    }

    private struct Finished {
        var score: Float
        var tokens: [llama_token]
        var done: Bool
    }

    private struct Run {
        var score: Float
        var tokens: [llama_token]
        var sequence: Int32
        var logitIndex: Int32
    }

    /// prompt の続きを束で探す。width 本の束、各段で累積の良い 2×width 個から、終わった物 (EOS か長さの上限) を枠に入れ (点は累積 ÷ 出した長さ)、
    /// 枠が width 個埋まったら止める。終わった枠の表記を点の良い順に返す (同じ表記は 1 つ)
    public func beam(prompt: String, width: Int = 8, maxNewTokens: Int = 80) -> [String] {
        self.lock.lock()
        defer { self.lock.unlock() }
        guard width > 0, let context = self.prepareBeamContext(width: width) else {
            return []
        }
        let promptTokens = self.tokenize(prompt, addBOS: false)
        let p = promptTokens.count
        self.lastPromptTokens = p
        let maxNew = min(maxNewTokens, (Int(Self.beamContextSize(width: width)) - p) / width)
        guard p > 0, maxNew > 0 else {
            return []
        }
        let vocabSize = Int(llama_vocab_n_tokens(self.vocab))
        let eos = llama_vocab_eos(self.vocab)
        let keep = 2 * width
        llama_kv_cache_clear(context)
        var batch = llama_batch_init(Int32(max(p, width)), 0, 1)
        defer { llama_batch_free(batch) }
        for (i, token) in promptTokens.enumerated() {
            Self.add(&batch, token, Int32(i), 0, logits: i == p - 1)
        }
        guard llama_decode(context, batch) == 0 else {
            return []
        }
        var runs = [Run(score: 0, tokens: [], sequence: 0, logitIndex: Int32(p - 1))]
        var finished = Array(repeating: Finished(score: -1e9, tokens: [], done: false), count: width)
        var currentLength = p
        let maxLength = p + maxNew
        var logProbs = [Float](repeating: 0, count: vocabSize)
        while true {
            var candidates: [Candidate] = []
            for (b, run) in runs.enumerated() {
                guard let logits = llama_get_logits_ith(context, run.logitIndex) else {
                    continue
                }
                var maxLogit = logits[0]
                for v in 1 ..< vocabSize where logits[v] > maxLogit {
                    maxLogit = logits[v]
                }
                var sum: Float = 0
                for v in 0 ..< vocabSize {
                    sum += expf(logits[v] - maxLogit)
                }
                let logSum = maxLogit + logf(sum)
                for v in 0 ..< vocabSize {
                    logProbs[v] = run.score + (logits[v] - logSum)
                }
                // この束の上位 keep 個 (同じ点なら番号の小さい方)
                var top: [(Float, Int)] = []
                for v in 0 ..< vocabSize {
                    let value = logProbs[v]
                    if top.count < keep {
                        top.append((value, v))
                        if top.count == keep {
                            top.sort { $0.0 != $1.0 ? $0.0 > $1.0 : $0.1 < $1.1 }
                        }
                    } else if value > top[keep - 1].0 {
                        var k = keep - 1
                        top[k] = (value, v)
                        while k > 0, top[k].0 > top[k - 1].0 {
                            top.swapAt(k, k - 1)
                            k -= 1
                        }
                    }
                }
                if top.count < keep {
                    top.sort { $0.0 != $1.0 ? $0.0 > $1.0 : $0.1 < $1.1 }
                }
                candidates += top.map { Candidate(score: $0.0, parent: b, token: llama_token($0.1)) }
            }
            // 累積の良い順 (同じ点は入れた順) に keep 個
            candidates = candidates.enumerated().sorted { a, b in
                a.element.score != b.element.score ? a.element.score > b.element.score : a.offset < b.offset
            }.map(\.element)
            if candidates.count > keep {
                candidates.removeLast(candidates.count - keep)
            }
            let atMax = currentLength + 1 >= maxLength
            let hit = candidates.map { $0.token == eos || atMax }
            let allHit = !hit.contains(false)
            // 終わった枠を埋める (上位 width 個の中で当たった物。枠が全部埋まっていたら入れない)
            if !finished.allSatisfy(\.done) {
                for k in 0 ..< min(candidates.count, width) where hit[k] {
                    let score = candidates[k].score / Float(currentLength + 1 - p)
                    finished.append(Finished(score: score, tokens: runs[candidates[k].parent].tokens + [candidates[k].token], done: true))
                }
                finished = finished.enumerated().sorted { a, b in
                    a.element.score != b.element.score ? a.element.score > b.element.score : a.offset < b.offset
                }.map(\.element)
                finished.removeLast(finished.count - width)
            }
            currentLength += 1
            if finished.allSatisfy(\.done) || allHit {
                break
            }
            // 次の束: 当たっていない物を上から width 個
            var next: [Run] = []
            var parents: [Int] = []
            for k in candidates.indices where !hit[k] {
                if next.count >= width {
                    break
                }
                next.append(Run(score: candidates[k].score, tokens: runs[candidates[k].parent].tokens + [candidates[k].token], sequence: -1, logitIndex: -1))
                parents.append(candidates[k].parent)
            }
            // 系列の割り当て: 子のある親の最初の子は親の系列、ほかの子は子の無い親の系列を空けて写す
            var children = Array(repeating: 0, count: runs.count)
            for parent in parents {
                children[parent] += 1
            }
            var free: [Int32] = []
            for (b, run) in runs.enumerated() where children[b] == 0 {
                llama_kv_cache_seq_rm(context, run.sequence, -1, -1)
                free.append(run.sequence)
            }
            let inUse = Set(runs.map(\.sequence))
            for s in 0 ..< Int32(width) where !inUse.contains(s) && !free.contains(s) {
                free.append(s)
            }
            var used = Array(repeating: 0, count: runs.count)
            for (k, parent) in parents.enumerated() {
                if used[parent] == 0 {
                    next[k].sequence = runs[parent].sequence
                } else if let s = free.popLast() {
                    next[k].sequence = s
                    llama_kv_cache_seq_cp(context, runs[parent].sequence, s, -1, -1)
                }
                used[parent] += 1
            }
            batch.n_tokens = 0
            for k in next.indices {
                next[k].logitIndex = batch.n_tokens
                Self.add(&batch, next[k].tokens.last!, Int32(currentLength - 1), next[k].sequence, logits: true)
            }
            guard llama_decode(context, batch) == 0 else {
                break
            }
            runs = next
        }
        var texts: [String] = []
        for item in finished where item.done {
            var bytes: [UInt8] = []
            for token in item.tokens where token != eos && token != 1 {
                bytes += self.piece(token)
            }
            let text = String(decoding: bytes, as: UTF8.self)
            if !text.isEmpty, !texts.contains(text) {
                texts.append(text)
            }
        }
        return texts
    }

    /// 文字列を書く確率 (対数)。頭に BOS、終わりに EOS を足し、BOS の次から EOS までの各トークンの対数確率の和
    public func score(text: String) -> Float? {
        self.lock.lock()
        defer { self.lock.unlock() }
        guard let context = self.prepareScoreContext() else {
            return nil
        }
        var tokens = self.tokenize(text, addBOS: true)
        guard !tokens.isEmpty else {
            return nil
        }
        tokens.append(llama_vocab_eos(self.vocab))
        guard tokens.count <= Int(Self.scoreContextSize) else {
            return nil
        }
        llama_kv_cache_clear(context)
        var batch = llama_batch_init(Int32(tokens.count), 0, 1)
        defer { llama_batch_free(batch) }
        for (i, token) in tokens.enumerated() {
            Self.add(&batch, token, Int32(i), 0, logits: true)
        }
        guard llama_decode(context, batch) == 0 else {
            return nil
        }
        let vocabSize = Int(llama_vocab_n_tokens(self.vocab))
        var sum: Float = 0
        for i in 1 ..< tokens.count {
            guard let logits = llama_get_logits_ith(context, Int32(i - 1)) else {
                return nil
            }
            var maxLogit = logits[0]
            for v in 1 ..< vocabSize where logits[v] > maxLogit {
                maxLogit = logits[v]
            }
            var total: Float = 0
            for v in 0 ..< vocabSize {
                total += expf(logits[v] - maxLogit)
            }
            sum += logits[Int(tokens[i])] - (maxLogit + logf(total))
        }
        return sum.isNaN ? nil : sum
    }
}
#else
public final class ZenzAuxRunner: @unchecked Sendable {
    struct Unavailable: Error {}

    public init(modelURL _: URL, adapterURL _: URL?) throws {
        throw Unavailable()
    }

    public func releaseContexts() {}

    public var lastPromptTokens: Int {
        0
    }

    public func beam(prompt _: String, width _: Int = 8, maxNewTokens _: Int = 80) -> [String] {
        []
    }

    public func score(text _: String) -> Float? {
        nil
    }
}
#endif
