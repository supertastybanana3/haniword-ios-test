//
//  HaniWordLanesTrial.swift
//  HaniWord: アプリの「中国語・韓国語を試す」の画面が出ている間だけ、キーボードに中国語・韓国語を見分けさせるための印
//

import Foundation

/// アプリの画面とキーボードの間の印 (App Group の UserDefaults)。アプリが途中で落ちても残らないように、終わりの時刻で持つ
public enum HaniWordLanesTrial {
    static let key = "haniword_language_trial_until"
    /// 画面が出ている間、この間隔で印を延ばす
    public static let refreshSeconds: UInt64 = 4
    static let lifetime: TimeInterval = 15

    public static func extend(in defaults: UserDefaults, now: Date = Date()) {
        defaults.set(now.timeIntervalSince1970 + Self.lifetime, forKey: Self.key)
    }

    public static func end(in defaults: UserDefaults) {
        defaults.removeObject(forKey: Self.key)
    }

    public static func isActive(in defaults: UserDefaults, now: Date = Date()) -> Bool {
        let left = defaults.double(forKey: Self.key) - now.timeIntervalSince1970
        return left > 0 && left <= Self.lifetime
    }
}
