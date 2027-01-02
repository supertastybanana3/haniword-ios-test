import EfficientNGram
package import Foundation
import SwiftUtils

/// 同一モデルのnative contextをConverter間で共有する。
///
/// CPU推論を直列化することで、複数Converterが同時に18 MiBのKV cacheを保持する
/// ことを避ける。context内のKV再利用は毎回完全なtoken prefixを照合するため、
/// セッションを跨いでも推論結果には影響しない。
private final class SharedZenzCache: @unchecked Sendable {
    static let shared = SharedZenzCache()

    private init() {
        self.cache.countLimit = 1
    }

    func zenz(resourceURL: URL) throws -> Zenz {
        try self.lock.withLock {
            let key = resourceURL.absoluteString as NSString
            if let cached = self.cache.object(forKey: key) {
                return cached
            }
            let zenz = try Zenz(resourceURL: resourceURL)
            self.cache.setObject(zenz, forKey: key)
            return zenz
        }
    }

    private let cache = NSCache<NSString, Zenz>()
    private let lock = NSLock()
}

package final class Zenz {
    package var resourceURL: URL
    private var zenzContext: ZenzContext?
    private let inferenceLock = NSLock()

    package static func shared(resourceURL: URL) throws -> Zenz {
        try SharedZenzCache.shared.zenz(resourceURL: resourceURL)
    }

    init(resourceURL: URL) throws {
        self.resourceURL = resourceURL
        do {
            #if canImport(Darwin)
            if #available(iOS 16, macOS 13, *) {
                self.zenzContext = try ZenzContext.createContext(path: resourceURL.path(percentEncoded: false))
            } else {
                // this is not percent-encoded
                self.zenzContext = try ZenzContext.createContext(path: resourceURL.path)
            }
            #else
            // this is not percent-encoded
            self.zenzContext = try ZenzContext.createContext(path: resourceURL.path)
            #endif
            debug("Loaded model \(resourceURL.lastPathComponent)")
        } catch {
            throw error
        }
    }

    /// HaniWord: モデルを読まない形 (試験用)。評価・点の計算はいつも「できなかった」になり、変換は辞書だけの下書きを使う
    init(withoutModelAt resourceURL: URL) {
        self.resourceURL = resourceURL
    }

    package func endSession() {
        // contextはモデル単位で共有される。各呼び出し時にtoken prefixを照合して
        // 不一致範囲を除去するため、Converter単位のnative context再生成は不要。
    }

    func candidateEvaluate(
        convertTarget: String,
        convertTargetCursorPosition: Int? = nil,
        candidates: [Candidate],
        requestRichCandidates: Bool,
        prefixConstraint: Kana2Kanji.PrefixConstraint,
        personalizationMode: (mode: ConvertRequestOptions.ZenzaiMode.PersonalizationMode, base: EfficientNGram, personal: EfficientNGram)?,
        versionDependentConfig: ConvertRequestOptions.ZenzaiVersionDependentMode,
        memoizationCache: ZenzaiMemoizationCache,
        previousEvaluationPrompt: inout String?,
        cancellation: HaniWordConversionCancellation? = nil
    ) -> CandidateEvaluationResult {
        self.inferenceLock.withLock {
            guard let zenzContext else {
                return .error
            }
            for candidate in candidates {
                return zenzContext.withCancellation(cancellation) {
                    ZenzCandidateEvaluator.evaluate(
                        context: zenzContext,
                        input: convertTarget.toKatakana(),
                        inputCursorPosition: convertTargetCursorPosition,
                        candidate: candidate,
                        requestRichCandidates: requestRichCandidates,
                        prefixConstraint: prefixConstraint,
                        personalizationMode: personalizationMode,
                        versionDependentConfig: versionDependentConfig,
                        memoizationCache: memoizationCache,
                        previousEvaluationPrompt: &previousEvaluationPrompt
                    )
                }
            }
            return .error
        }
    }

    /// HaniWord: 読み convertTarget に対して outputs のそれぞれを書く対数確率 (文の終わりまで。候補どうしの差だけに意味がある)。
    /// プロンプトは candidateEvaluate と同じ (「辞書:」の条件は付けない)。計算できなければ nil
    func sequenceLogProbabilities(
        convertTarget: String,
        outputs: [String],
        versionDependentConfig: ConvertRequestOptions.ZenzaiVersionDependentMode,
        memoizationCache: ZenzaiMemoizationCache,
        cancellation: HaniWordConversionCancellation? = nil
    ) -> [Float]? {
        self.inferenceLock.withLock {
            guard let zenzContext else {
                return nil
            }
            let prompt = ZenzPromptBuilder.candidateEvaluationPrompt(
                input: convertTarget.toKatakana(),
                userDictionaryPrompt: "",
                versionDependentConfig: versionDependentConfig
            )
            return zenzContext.withCancellation(cancellation) {
                zenzContext.sequenceLogProbabilities(
                    promptTokens: zenzContext.encodeEvaluationPrompt(prompt, memoizationCache: memoizationCache),
                    candidates: outputs.map { zenzContext.encode($0, addBOS: false, addEOS: true) }
                )
            }
        }
    }

    /// HaniWord: 打った読み typed を 1 か所替えた読みが、打った読みよりどれだけ自然か (ZenzContext.readingGains)。計算できなければ nil
    func readingGains(
        leftSideContext: String,
        typed: String,
        alternatives: [(reading: String, prior: Double)],
        limit: Int,
        floor: Double,
        cancellation: HaniWordConversionCancellation? = nil
    ) -> [(index: Int, gain: Float)]? {
        self.inferenceLock.withLock {
            guard let zenzContext else {
                return nil
            }
            // 読みの終わり = 変換の答えの始まりの印。印は 3 つのトークンになるので、頭の 1 つだけを使う
            let end = zenzContext.encode(ZenzPromptBuilder.outputTag, addBOS: false).prefix(1)
            let encoded = { (reading: String) in zenzContext.encode(reading.toKatakana(), addBOS: false) + end }
            return zenzContext.withCancellation(cancellation) {
                zenzContext.readingGains(
                    promptTokens: zenzContext.encode(ZenzPromptBuilder.typoCorrectionPromptPrefix(leftSideContext: leftSideContext), addBOS: false),
                    typed: encoded(typed),
                    alternatives: alternatives.map { (encoded($0.reading), $0.prior) },
                    limit: limit,
                    floor: floor
                )
            }
        }
    }

    func predictNextInputText(
        leftSideContext: String,
        composingText: String,
        count: Int,
        minLength: Int = 1,
        maxEntropy: Float?,
        versionDependentConfig: ConvertRequestOptions.ZenzaiVersionDependentMode,
        possibleNexts: [String] = []
    ) -> String {
        self.inferenceLock.withLock {
            guard let zenzContext else {
                return ""
            }
            return ZenzInputTextGenerator.generate(
                context: zenzContext,
                leftSideContext: leftSideContext,
                composingText: composingText,
                count: count,
                minLength: minLength,
                maxEntropy: maxEntropy,
                versionDependentConfig: versionDependentConfig,
                possibleNexts: possibleNexts
            )
        }
    }

    package func pureGreedyDecoding(pureInput: String, maxCount: Int = .max) -> String {
        self.inferenceLock.withLock {
            guard let zenzContext else {
                return ""
            }
            return ZenzPureGreedyDecoder.decode(
                context: zenzContext,
                leftSideContext: pureInput,
                maxCount: maxCount
            )
        }
    }

    func generateTypoCandidates(
        leftSideContext: String,
        composingText: ComposingText,
        inputStyle: InputStyle,
        experimentalConfig: ExperimentalTypoCorrectionConfig,
        cache: ZenzaiTypoGenerationCache
    ) -> [ZenzaiTypoCandidate] {
        self.inferenceLock.withLock {
            guard let zenzContext else {
                return []
            }
            return ZenzaiTypoCandidateGenerator.generate(
                context: zenzContext,
                leftSideContext: leftSideContext,
                composingText: composingText,
                inputStyle: inputStyle,
                experimentalConfig: experimentalConfig,
                cache: cache
            )
        }
    }
}
