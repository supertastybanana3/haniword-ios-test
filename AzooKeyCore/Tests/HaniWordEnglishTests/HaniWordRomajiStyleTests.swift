//
//  HaniWordRomajiStyleTests.swift
//  HaniWord: し を si と打つか ci と打つかなどの打ち方を、確定のたびに数えて、英字の打ち分けに使うこと。
//  数えるのは Rust の側 (HaniWordEnglish/tests/romaji_style_commit.rs)。ここでは、キーボードと同じ流れの確定で数えに届くことを見る
//

import Foundation
@testable import HaniWordEnglish
import KanaKanjiConverterModuleWithDefaultDictionary
import XCTest

final class HaniWordRomajiStyleTests: XCTestCase {
    override func setUp() async throws {
        HaniWordAutoEnglish.prepare()
        let deadline = Date().addingTimeInterval(20)
        while !HaniWordAutoEnglish.isReady && Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(HaniWordAutoEnglish.isReady, "Tables が無い (Bundle.module)")
        HaniWordAutoEnglish.forgetContext()
    }

    /// 1 字ずつ打って確定する。overriding は、打ち間違いを直した列での確定 (字と打った列が合わないので数えない)
    @discardableResult private func commit(_ keys: String, as text: String, byUser: Bool = true, overriding: String? = nil) -> String {
        var english = HaniWordAutoEnglish()
        var composing = ComposingText()
        for c in keys {
            english.willInput(String(c), inputStyle: .roman2kana, composingText: composing, textBefore: composing.isEmpty ? "" : nil)
            composing.insertAtCursorPosition(String(c), inputStyle: .roman2kana)
            english.didInput(composingText: &composing)
        }
        if let overriding {
            english.overrideTyped(overriding)
        }
        let shown = composing.convertTarget
        english.didComplete(text: text, remaining: ComposingText(), byUser: byUser)
        HaniWordAutoEnglish.forgetContext()
        return shown
    }

    private func shown(_ keys: String) -> String {
        self.commit(keys, as: "", byUser: false)
    }

    func testCommitsTeachRomajiStyle() throws {
        #if os(Linux)
        // 数えを書く置き場が無いと、数えは働かない (Linux では HANIWORD_LIBRARY に使い捨ての置き場を渡す)
        try XCTSkipIf(ProcessInfo.processInfo.environment["HANIWORD_LIBRARY"] == nil, "HANIWORD_LIBRARY が無い")
        #endif
        // はじめての人には、かなで読める cinnamon は英字にしない
        XCTAssertNotEqual(self.shown("cinnamon"), "cinnamon")
        // 利用者の選びでない確定・打ち間違いを直した列での確定は数えない
        for _ in 0 ..< 60 {
            self.commit("sikasiatarasiisinamono", as: "しかし新しい品物", byUser: false)
            self.commit("sikasiatarasiisinamono", as: "しかし新しい品物", overriding: "sikasiatarasiisinamoni")
        }
        XCTAssertNotEqual(self.shown("cinnamon"), "cinnamon")
        // し を si とだけ打つ人には英字
        for _ in 0 ..< 60 {
            self.commit("sikasiatarasiisinamono", as: "しかし新しい品物")
        }
        XCTAssertEqual(self.shown("cinnamon"), "cinnamon")
        // ci とも打つ人では日本語に戻る (ほかの試験にも残さない)
        for _ in 0 ..< 60 {
            self.commit("cikaciatarasiicinamono", as: "しかし新しい品物")
        }
        XCTAssertNotEqual(self.shown("cinnamon"), "cinnamon")
    }
}
