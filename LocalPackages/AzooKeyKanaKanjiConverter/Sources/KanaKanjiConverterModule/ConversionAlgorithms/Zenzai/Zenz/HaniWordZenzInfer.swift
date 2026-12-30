//
//  HaniWordZenzInfer.swift
//  HaniWord: zenz の計算を ZenzInfer (LocalPackages/ZenzInfer、MIT) で行う道。字の分け方と語彙は今までどおり llama.cpp の重みから取り、計算だけを替える。
//  使えない端末 (dotprod の命令が無い)・開けない重みでは nil になり、呼び手は llama.cpp で計算する
//

#if canImport(Darwin)
import Darwin
#endif
import Foundation
import SwiftUtils
#if HANIWORD_ZENZINFER
import ZenzInferC
#endif

/// zenz の計算に ZenzInfer を使うか (設定の「試し」)。変換の途中でも替えてよい (次の計算から効く)
public enum HaniWordZenzInferSwitch {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var enabled = false
    nonisolated(unsafe) private static var opened = false

    public static var isEnabled: Bool {
        get { self.lock.withLock { self.enabled } }
        set { self.lock.withLock { self.enabled = newValue } }
    }

    /// 実際に ZenzInfer で計算しているか (使う設定で、重みを開けている)。開けなければ llama.cpp で計算しているので false
    public static var isComputing: Bool {
        self.lock.withLock { self.enabled && self.opened }
    }

    static func recordOpening(_ succeeded: Bool) {
        self.lock.withLock { self.opened = succeeded }
    }

    /// この組み立てに ZenzInfer が入っていて、端末の CPU で動かせるか
    public static var isAvailable: Bool {
        #if HANIWORD_ZENZINFER
        #if canImport(Darwin) && arch(arm64)
        return ["hw.optional.arm.FEAT_DotProd", "hw.optional.arm.FEAT_FP16", "hw.optional.arm.FEAT_LSE"].allSatisfy { name in
            var value: Int32 = 0
            var size = MemoryLayout<Int32>.size
            return sysctlbyname(name, &value, &size, nil, 0) == 0 && value == 1
        }
        #else
        return true
        #endif
        #else
        return false
        #endif
    }
}

/// ZenzInfer の 1 つの計算の場 (重み・KV・計算の糸)。1 度に 1 つの糸からだけ使う (Zenz の inferenceLock の中)
final class HaniWordZenzInferEngine {
    #if HANIWORD_ZENZINFER
    private let engine: OpaquePointer
    private let vocabSize: Int
    private let contextSize: Int
    /// 直前の計算の logits (1 トークンに 1 行)。次の計算まで有効
    private var rows: UnsafeMutableBufferPointer<Float>

    init?(path: String, threads: Int, context: Int, vocabSize: Int) {
        guard HaniWordZenzInferSwitch.isAvailable else {
            return nil
        }
        var opened: OpaquePointer?
        if let error = zenz_open(path, threads, context, &opened) {
            debug("ZenzInfer: could not open:", String(cString: error))
            HaniWordZenzInferSwitch.recordOpening(false)
            return nil
        }
        guard let opened else {
            return nil
        }
        // 字の分け方は llama.cpp の語彙を使うので、語彙の大きさが違えば使わない
        guard zenz_vocab_size(opened) == vocabSize else {
            zenz_close(opened)
            HaniWordZenzInferSwitch.recordOpening(false)
            return nil
        }
        HaniWordZenzInferSwitch.recordOpening(true)
        self.engine = opened
        self.vocabSize = vocabSize
        self.contextSize = zenz_context_size(opened)
        self.rows = .allocate(capacity: 16 * vocabSize)
    }

    deinit {
        zenz_close(self.engine)
        self.rows.deallocate()
    }

    /// 印が付いたら計算を途中でやめる (nil で外す)
    func setCancellation(_ cancellation: HaniWordConversionCancellation?) {
        guard let cancellation else {
            zenz_set_abort_callback(self.engine, nil, nil)
            return
        }
        zenz_set_abort_callback(self.engine, { data in
            data.map { Unmanaged<HaniWordConversionCancellation>.fromOpaque($0).takeUnretainedValue().isCancelled } ?? false
        }, Unmanaged.passUnretained(cancellation).toOpaque())
    }

    /// tokens を読ませ、first 番目から後ろの各トークンのあとの logits を 1 行ずつ返す。parents は木の形のときの親 (番号 + 1)。計算できなければ nil。
    /// 直前の計算と同じ頭の分は計算し直さない (木の分は残さない)
    func logits(tokens: [Int32], first: Int, parents: [Int]? = nil) -> UnsafeMutablePointer<Float>? {
        guard !tokens.isEmpty, tokens.count <= self.contextSize, tokens.indices.contains(first) else {
            return nil
        }
        let needed = (tokens.count - first) * self.vocabSize
        if self.rows.count < needed {
            self.rows.deallocate()
            self.rows = .allocate(capacity: needed)
        }
        let ids = tokens.map { UInt16(truncatingIfNeeded: $0) }
        let error = if let parents {
            zenz_evaluate_rows(self.engine, ids, ids.count, first, parents, self.rows.baseAddress, self.rows.count)
        } else {
            zenz_evaluate_rows(self.engine, ids, ids.count, first, nil, self.rows.baseAddress, self.rows.count)
        }
        if let error {
            debug("ZenzInfer:", String(cString: error))
            return nil
        }
        return self.rows.baseAddress
    }
    #else
    init?(path _: String, threads _: Int, context _: Int, vocabSize _: Int) {
        return nil
    }
    func setCancellation(_: HaniWordConversionCancellation?) {}
    func logits(tokens _: [Int32], first _: Int, parents _: [Int]? = nil) -> UnsafeMutablePointer<Float>? {
        nil
    }
    #endif
}
