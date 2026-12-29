//
//  HaniWordConverterWork.swift
//  HaniWord: 変換器の長い計算 (AI の清書・打ち間違いの調べ) を、画面と別の糸で走らせる係。
//  前は手が止まったあとの清書が画面の糸で走り、その間は候補の列を指で送っても動かなかった。
//
//  変換器は同時に 2 つの糸から使えないので、走らせるのはいつも 1 つだけにし、画面の糸で変換器を使う前には必ず wait() で終わりを待つ。
//  答えを画面に入れるのは画面の糸で、次のどちらか早い方で 1 回だけ:
//  - 計算が終わったとき (heldWhile が真の間は待つ。候補の列を送っている間は一覧を替えない)
//  - settle() を呼んだとき (次候補を押したときなど。計算の終わりを待ってから入れる)
//  要らなくなった計算は cancel() で途中でやめさせる (字を打った・確定したとき。残りの計算を待たせない)
//

import Foundation

@MainActor public final class HaniWordConverterWork {
    private struct Pending {
        let id: Int
        let isHeld: @MainActor () -> Bool
        let finish: @MainActor () -> Void
    }

    /// 計算中かどうかと、終わるまで待つ所
    private final class Gate: @unchecked Sendable {
        private let condition = NSCondition()
        private var running = false

        var isRunning: Bool {
            self.condition.lock()
            defer { self.condition.unlock() }
            return self.running
        }

        func enter() {
            self.condition.lock()
            self.running = true
            self.condition.unlock()
        }

        func leave() {
            self.condition.lock()
            self.running = false
            self.condition.broadcast()
            self.condition.unlock()
        }

        func wait() {
            self.condition.lock()
            while self.running {
                self.condition.wait()
            }
            self.condition.unlock()
        }
    }

    /// 計算の糸が gate.leave() の前に書き、画面の糸が gate.wait() のあとに読む
    private final class Box<Value>: @unchecked Sendable {
        var value: Value?
    }

    /// iOS の画面の糸以外の既定 (512KB) では、長い読みの変換に足りないことがある
    private static let stackSize = 4 << 20
    /// 候補の列を送り終えたかを見直す間隔
    private static let heldInterval: UInt64 = 100_000_000

    private let gate = Gate()
    private var pending: Pending?
    /// 走らせた計算を途中でやめさせる手続き (終わったあとに呼んでもよい)
    private var stop: (@MainActor () -> Void)?
    private var lastID = 0

    nonisolated public init() {}

    /// 計算が走っているか (答えをまだ入れていないだけのときは偽)
    public var isRunning: Bool {
        self.gate.isRunning
    }

    /// work を別の糸で走らせ、終わったら画面の糸で apply に渡す。前の計算が残っていれば、やめさせて答えを捨てる。
    /// stop: 計算を途中でやめさせる手続き (cancel() が呼ぶ。計算は早めに終わり、答えは捨てる)
    public func start<Output: Sendable>(_ work: @escaping @Sendable () -> Output, stop: (@MainActor () -> Void)? = nil,
                                        heldWhile isHeld: @escaping @MainActor () -> Bool = { false },
                                        apply: @escaping @MainActor (Output) -> Void) {
        self.cancel()
        self.gate.wait()
        self.stop = stop
        self.lastID += 1
        let id = self.lastID
        let box = Box<Output>()
        self.pending = Pending(id: id, isHeld: isHeld) {
            if let output = box.value {
                apply(output)
            }
        }
        self.gate.enter()
        let gate = self.gate
        let thread = Thread { [weak self] in
            box.value = work()
            gate.leave()
            Task { @MainActor [weak self] in
                await self?.deliver(id)
            }
        }
        thread.name = "HaniWordConverterWork"
        thread.stackSize = Self.stackSize
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    /// 走っている計算が終わるまで待つ (答えは入れない)
    public func wait() {
        self.gate.wait()
    }

    /// まだ入れていない答えがあれば、計算の終わりを待って今入れる
    public func settle() {
        guard let pending = self.pending else {
            return
        }
        self.pending = nil
        self.gate.wait()
        pending.finish()
    }

    /// 計算が終わっていれば答えを今入れ、まだ続いていれば途中でやめさせて捨てる
    public func settleIfDone() {
        if self.isRunning {
            self.cancel()
        } else {
            self.settle()
        }
    }

    /// まだ入れていない答えを捨て、計算が続いていれば途中でやめさせる
    public func cancel() {
        self.pending = nil
        self.stop?()
        self.stop = nil
    }

    private func deliver(_ id: Int) async {
        while let pending = self.pending, pending.id == id, pending.isHeld() {
            try? await Task.sleep(nanoseconds: Self.heldInterval)
        }
        if self.pending?.id == id {
            self.settle()
        }
    }
}
