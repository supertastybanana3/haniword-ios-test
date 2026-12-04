//
//  HaniWordHostEventLog.swift
//  HaniWord: 入力中 (下線の字があるあいだ) に入力欄から届いた変化の知らせを、os.Logger (subsystem haniword、category hostevent、
//  メッセージの頭 HANIWORD_HOSTEVT) に出す。キーボードを出した直後だけの HaniWordFirstKeyLog と違い、出しているあいだずっと出す
//  (1 回出すごとに上限まで)。打った字や文書の中身は出さない (字数と道の名だけ)
//

import Foundation
#if canImport(os)
import os
#endif

public enum HaniWordHostEventLog {
    /// キーボードを出すたびに戻す上限 (入力中の知らせはふつう少ない。多すぎる欄で記録が溢れないように)
    private static let limit = 300
    nonisolated(unsafe) private static var remaining = 0
    private static let lock = NSLock()
    #if canImport(os)
    private static let logger = Logger(subsystem: "haniword", category: "hostevent")
    #endif

    /// キーボードを出した (viewWillAppear)
    public static func start() {
        self.lock.lock()
        self.remaining = self.limit
        self.lock.unlock()
    }

    /// 1 行出す
    public static func note(_ message: @autoclosure () -> String) {
        self.lock.lock()
        guard self.remaining > 0 else {
            self.lock.unlock()
            return
        }
        self.remaining -= 1
        self.lock.unlock()
        let text = "HANIWORD_HOSTEVT \(message())"
        #if canImport(os)
        self.logger.notice("\(text, privacy: .public)")
        #else
        print(text)
        #endif
    }
}
