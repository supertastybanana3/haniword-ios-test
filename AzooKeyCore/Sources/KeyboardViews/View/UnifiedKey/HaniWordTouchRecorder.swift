import Foundation
import SwiftUI

/// HaniWord: iPad の純正の並びで、字のキーを離したときに触れた位置 (キーの中心からのずれを、キーの幅・高さで割った単位) を 1 つ覚える。
/// 入力の処理 (InputManager.input) が、すぐ後の 1 字に結びつけて取り出す (隣のキーの打ち間違いの候補と、利用者の打鍵への合わせ)。
/// 位置は端末の中だけで使い、外へは出さない
@MainActor public enum HaniWordTouchRecorder {
    public struct Touch: Sendable, Equatable {
        public var dx: Double
        public var dy: Double
        public var landscape: Bool
        public var time: Date
    }

    private static var last: Touch?

    static func record(location: CGPoint, keyFrame: CGRect, landscape: Bool) {
        guard keyFrame.width > 1, keyFrame.height > 1 else {
            last = nil
            return
        }
        record(fromKeyCenter: CGPoint(x: location.x - keyFrame.midX, y: location.y - keyFrame.midY), keySize: keyFrame.size, landscape: landscape)
    }

    /// fromKeyCenter はキーの中心からのずれ (pt)、keySize はキーの大きさ (pt)
    static func record(fromKeyCenter: CGPoint, keySize: CGSize, landscape: Bool) {
        guard keySize.width > 1, keySize.height > 1 else {
            last = nil
            return
        }
        let dx = fromKeyCenter.x / keySize.width
        let dy = fromKeyCenter.y / keySize.height
        // キーのまわりから大きく外れた値は、座標の取り違えとみて使わない
        guard dx.isFinite, dy.isFinite, dx.magnitude <= 1.2, dy.magnitude <= 1.2 else {
            last = nil
            return
        }
        last = Touch(dx: dx, dy: dy, landscape: landscape, time: Date())
    }

    /// 直前に離したキーの触れた位置 (maxAge 秒より古ければ nil)。1 度だけ
    public static func take(maxAge: TimeInterval = 0.4) -> Touch? {
        defer { last = nil }
        guard let last, Date().timeIntervalSince(last.time) <= maxAge else {
            return nil
        }
        return last
    }
}

/// キーごとの、触れている位置とキーの枠 (窓の座標)。書き換えても画面は描き直さない。主のスレッドでだけ触る
final class NativePadTouchBox: @unchecked Sendable {
    var location: CGPoint?
    var fromKeyCenter: CGPoint?
    var frame: CGRect = .zero
}
