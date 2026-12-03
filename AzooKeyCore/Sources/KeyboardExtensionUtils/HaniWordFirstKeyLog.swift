//
//  HaniWordFirstKeyLog.swift
//  HaniWord: キーボードを出した直後の数打鍵だけ、出来事の順を NSLog (HANIWORD_FIRSTKEY) に出す (打ち始めの 1 字が入力中の字にならずに入る件の切り分け)。
//  打った字や文書の中身は出さない (字数と種類だけ)
//

import Foundation

public enum HaniWordFirstKeyLog {
    /// あと何行出すか (キーボードを出すたびに戻す)。どのスレッドから呼ばれてもよいよう、鍵で守る
    nonisolated(unsafe) private static var remaining = 0
    nonisolated(unsafe) private static var appearedAt = Date()
    private static let lock = NSLock()

    /// キーボードを出した (viewWillAppear)
    public static func start() {
        self.lock.lock()
        self.remaining = 40
        self.appearedAt = Date()
        self.lock.unlock()
        self.note("viewWillAppear")
    }

    /// 1 行出す (出した直後の数行だけ)
    public static func note(_ message: @autoclosure () -> String) {
        self.lock.lock()
        guard self.remaining > 0 else {
            self.lock.unlock()
            return
        }
        self.remaining -= 1
        let milliseconds = Int(Date().timeIntervalSince(self.appearedAt) * 1000)
        self.lock.unlock()
        NSLog("HANIWORD_FIRSTKEY +%dms %@", milliseconds, message())
    }

    /// 文書の様子を中身なしで (字数だけ)
    public static func shape(left: String?, center: String?, right: String?) -> String {
        "left=\(left.map { String($0.count) } ?? "nil") center=\(center.map { String($0.count) } ?? "nil") right=\(right.map { String($0.count) } ?? "nil")"
    }

    /// 打った字の種類 (中身は出さない)
    public static func kind(_ text: String) -> String {
        guard let c = text.first else {
            return "empty"
        }
        if text.count > 1 {
            return "text(\(text.count))"
        }
        if c.isASCII && c.isLetter {
            return "latin"
        }
        if c.isNumber {
            return "digit"
        }
        return c.isASCII ? "ascii-symbol" : "other"
    }
}
