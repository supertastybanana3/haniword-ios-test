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

    /// 字の種類 (記録用。字そのものは出さない): none・kanji・hira・kata・latin・digit・space・newline・punct・other
    public static func characterClass(_ c: Character?) -> String {
        guard let c, let scalar = c.unicodeScalars.first else {
            return "none"
        }
        switch scalar.value {
        case 0x3041 ... 0x309F: return "hira"
        case 0x30A0 ... 0x30FF, 0xFF66 ... 0xFF9F: return "kata"
        case 0x4E00 ... 0x9FFF, 0x3400 ... 0x4DBF, 0xF900 ... 0xFAFF, 0x3005: return "kanji"
        default: break
        }
        if c.isNewline {
            return "newline"
        }
        if c.isWhitespace {
            return "space"
        }
        if c.isASCII && c.isLetter || (0xFF21 ... 0xFF5A).contains(scalar.value) {
            return "latin"
        }
        if c.isNumber {
            return "digit"
        }
        if c.isPunctuation || c.isSymbol {
            return "punct"
        }
        return "other"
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
