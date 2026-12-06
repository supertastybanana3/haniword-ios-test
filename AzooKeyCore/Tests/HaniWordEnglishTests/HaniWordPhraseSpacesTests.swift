//
//  HaniWordPhraseSpacesTests.swift
//  HaniWord: 空白なしで打った英語の句を、打ち終え (次候補・空白・Enter) の区切りで語ごとに分ける (次の語の表 next_words/next_en.hwn)。
//  1 語の英単語は分けない。空白を入れて確定した句を「取り消す」で戻したら、この IME の間は同じ並びを分けない (Windows 版と同じ)。
//  iPad のシミュレーターと Linux の両方で流す
//

import Foundation
@testable import HaniWordEnglish
import KanaKanjiConverterModuleWithDefaultDictionary
import XCTest

final class HaniWordPhraseSpacesTests: XCTestCase {
    override func setUp() async throws {
        HaniWordAutoEnglish.prepare()
        let deadline = Date().addingTimeInterval(20)
        while !HaniWordAutoEnglish.isReady && Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(HaniWordAutoEnglish.isReady, "表を読めなかった (Bundle.module の Tables)")
        HaniWordAutoEnglish.forgetContext()
    }

    /// キーボードの InputManager.input と同じ順に 1 字ずつ打ち、打ち終える
    private func finished(_ keys: String) -> String {
        var english = HaniWordAutoEnglish()
        var composing = ComposingText()
        for c in keys {
            let key = String(c)
            english.willInput(key, inputStyle: .roman2kana, composingText: composing, textBefore: composing.isEmpty ? "" : nil)
            composing.insertAtCursorPosition(HaniWordAutoEnglish.keySymbolForm(key), inputStyle: .roman2kana)
            english.didInput(composingText: &composing)
        }
        _ = english.finish(composingText: &composing)
        return composing.convertTarget
    }

    func testPhrasesAreSplitAtFinishAndWordsAreKept() {
        XCTAssertEqual(self.finished("thankyouverymuch"), "thank you very much")
        XCTAssertEqual(self.finished("goodmorning"), "good morning")
        // 1 語の英単語は分けない
        XCTAssertEqual(self.finished("classroom"), "classroom")
        XCTAssertEqual(self.finished("password"), "password")
    }

    func testUndoDeclinesThePhraseForTheSession() {
        let runs = HaniWordAutoEnglish.spacedPhraseRuns(text: "good morning", raw: "goodmorning")
        XCTAssertEqual(runs, ["goodmorning"])
        // 空白を入れていない確定には何も返さない
        XCTAssertEqual(HaniWordAutoEnglish.spacedPhraseRuns(text: "classroom", raw: "classroom"), [])
        // 製品名の表記に空白を入れた形は、打った綴りを返す
        XCTAssertEqual(HaniWordAutoEnglish.spacedPhraseRuns(text: "After Effects", raw: "aftereffects"), ["aftereffects"])
        // 取り消したあとは、この IME の間は同じ並びを分けない
        HaniWordAutoEnglish.declinePhrases(runs)
        XCTAssertEqual(self.finished("goodmorning"), "goodmorning")
    }
}
