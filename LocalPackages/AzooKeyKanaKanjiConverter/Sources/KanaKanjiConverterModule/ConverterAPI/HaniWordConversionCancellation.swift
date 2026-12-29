import Foundation

/// HaniWord: 別の糸で走る AI の変換を、途中でやめさせる印 (KanaKanjiConverter.requestCandidatesInBackground)。
/// 画面の糸で cancel() を呼ぶと、モデルの計算は次の区切り (計算の 1 段ごと) で止まる。1 回の変換に 1 つ作る (付けた印は外れない)
public final class HaniWordConversionCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    public init() {}

    public func cancel() {
        self.lock.withLock {
            self.cancelled = true
        }
    }

    public var isCancelled: Bool {
        self.lock.withLock {
            self.cancelled
        }
    }
}
