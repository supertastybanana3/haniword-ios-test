//
//  HaniWordShiftKey.swift
//  HaniWord: iPad の純正のキーボードに合わせた shift の状態の移り方。
//
//  - 1 回押すと次の 1 字だけ大文字 (押した瞬間に入る)。字を 1 つ打つと戻る
//  - すばやく 2 回押すと固定 (Caps Lock)。固定のときに押すと解除
//  - 押したまま字を打つと、その間だけ大文字。離すと戻る
//  - 1 回押したあとにもう一度押すと解除
//
//  時刻は呼ぶ側が渡す (試験で差し替えられるように)。Foundation だけに頼る (Linux でも試す)。
//

import Foundation

public struct HaniWordShiftKey: Sendable, Equatable {
    public enum Mode: Sendable, Equatable {
        /// 小文字
        case off
        /// 次の 1 字だけ大文字 (押したままの間はずっと大文字)
        case once
        /// 固定 (Caps Lock)
        case locked
    }

    /// 1 回目を離してから 2 回目を押すまでの、2 回押しと見なす長さ (秒)。
    /// 純正の実機 (iPadOS 27.2) では、離してから 0.15 秒で押すと固定、0.25 秒では固定にならず外れた (12-05 の実測)。その間の 0.2 秒を線にする
    public static let doubleTapInterval: TimeInterval = 0.2

    public private(set) var mode: Mode = .off
    /// 今 shift を押しているか
    public private(set) var isHeld = false
    /// 押している間に字を打ったか
    private var typedWhileHeld = false
    /// 押したときに off から 1 回押しに入ったか (2 回押しの 1 回目になれるのはこのときだけ)
    private var turnedOnByThisPress = false
    /// 2 回押しの 1 回目として離した時刻
    private var lastTapUp: Date?

    public init(mode: Mode = .off) {
        self.mode = mode
    }

    /// 外で状態が替わったとき (Aa のキー・カスタムのキーなど) に合わせる。押している間は合わせない
    public mutating func sync(mode: Mode) {
        guard !isHeld, mode != self.mode else {
            return
        }
        self.mode = mode
        self.lastTapUp = nil
    }

    /// shift を押した
    public mutating func touchDown(at time: Date) {
        isHeld = true
        typedWhileHeld = false
        turnedOnByThisPress = false
        switch mode {
        case .off:
            mode = .once
            turnedOnByThisPress = true
        case .once:
            if let lastTapUp, time.timeIntervalSince(lastTapUp) <= Self.doubleTapInterval {
                mode = .locked
            } else {
                mode = .off
            }
        case .locked:
            mode = .off
        }
        lastTapUp = nil
    }

    /// shift を離した
    public mutating func touchUp(at time: Date) {
        guard isHeld else {
            return
        }
        isHeld = false
        if typedWhileHeld {
            // 押したまま打った: 離すと小文字に戻る (固定は残す)
            if mode == .once {
                mode = .off
            }
            lastTapUp = nil
        } else if mode == .once && turnedOnByThisPress {
            lastTapUp = time
        } else {
            lastTapUp = nil
        }
        typedWhileHeld = false
        turnedOnByThisPress = false
    }

    /// 押すのをやめた (指がキーボードの外へ出た・ほかの操作で取り消された)。離したのと同じに扱う
    public mutating func touchCancelled(at time: Date) {
        touchUp(at: time)
    }

    /// 字を打った (または削除・改行など、1 回押しを使い切る操作をした)
    public mutating func didType() {
        lastTapUp = nil
        if isHeld {
            typedWhileHeld = true
            return
        }
        if mode == .once {
            mode = .off
        }
    }

    /// 今打つ字を大文字にするか
    public var isUppercase: Bool {
        mode != .off
    }
}
