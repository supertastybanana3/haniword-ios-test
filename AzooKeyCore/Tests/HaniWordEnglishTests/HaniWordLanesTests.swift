//
//  HaniWordLanesTests.swift
//  HaniWord: 中韓メモ帳の間の、中国語・韓国語の見分け。キーボードの拡張と同じ流れ (1 字ずつ willInput → 入れる → didInput) で打つ
//

import Foundation
@testable import HaniWordEnglish
import KanaKanjiConverterModuleWithDefaultDictionary
import XCTest

final class HaniWordLanesTests: XCTestCase {
    override func setUp() async throws {
        HaniWordAutoEnglish.prepare()
        let deadline = Date().addingTimeInterval(20)
        while !HaniWordAutoEnglish.isReady && Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(HaniWordAutoEnglish.isReady)
        HaniWordAutoEnglish.forgetContext()
        // 表は裏で読み始める。変換するとき (finish) は読み終わるまで待つので、1 回通しておく
        var state = Self.lanes()
        _ = Self.type("womenqubeijing", &state)
        _ = state.english.finish(composingText: &state.composing)
    }

    override func tearDown() {
        var english = Self.lanes().english
        english.setLanes(korean: false, chinese: false, composingText: ComposingText())
    }

    private struct State {
        var english = HaniWordAutoEnglish()
        var composing = ComposingText()
    }

    private static func lanes() -> State {
        var state = State()
        state.english.setLanes(korean: true, chinese: true, composingText: state.composing)
        return state
    }

    @discardableResult
    private static func type(_ keys: String, _ state: inout State, symbolStyle: InputStyle = .roman2kana) -> [String] {
        keys.map { c in
            let key = String(c)
            let style: InputStyle = c.isLetter ? .roman2kana : symbolStyle
            state.english.willInput(key, inputStyle: style, composingText: state.composing, textBefore: state.composing.isEmpty ? "" : nil)
            state.composing.insertAtCursorPosition(HaniWordAutoEnglish.keySymbolForm(key), inputStyle: style)
            state.english.didInput(composingText: &state.composing)
            return state.composing.convertTarget
        }
    }

    private func candidates(_ state: State) -> [Candidate] {
        var list: [Candidate] = []
        state.english.insertLaneCandidates(&list, composingText: state.composing)
        return list
    }

    func testKoreanIsShownInHangulWhileTyping() {
        var state = Self.lanes()
        Self.type("dkssudgktpdy", &state)
        XCTAssertEqual(state.composing.convertTarget, "안녕하세요")
    }

    func testChineseSentenceIsTheFirstCandidateWithTheReadingOfTheWholeInput() throws {
        var state = Self.lanes()
        Self.type("womenqubeijing", &state)
        let first = try XCTUnwrap(self.candidates(state).first)
        XCTAssertEqual(first.text, "我们去北京")
        XCTAssertFalse(first.isLearningTarget)
        // ライブ変換は、読みが入力中の字とちょうど同じ候補だけを入力欄に出す
        XCTAssertEqual(HaniWordCandidates.reading(of: first), HaniWordCandidates.katakana(state.composing.convertTarget))
        var rest = state.composing
        rest.prefixComplete(composingCount: first.composingCount)
        XCTAssertTrue(rest.isEmpty)
    }

    func testRangesInsideJapanese() {
        var chinese = Self.lanes()
        Self.type("senshuubeijingniitta", &chinese)
        _ = chinese.english.finish(composingText: &chinese.composing)
        XCTAssertEqual(chinese.composing.convertTarget, "せんしゅう北京にいった")
        var korean = Self.lanes()
        Self.type("tomodachinidkssudtoitta", &korean)
        _ = korean.english.finish(composingText: &korean.composing)
        XCTAssertEqual(korean.composing.convertTarget, "ともだちに안녕といった")
    }

    /// 日本語のローマ字としても読める綴りは、最初の音節のあとに ' を打つと中国語になる (' は記号の面から、そのまま入る)
    func testApostropheMarksChineseThatReadsAsRomaji() throws {
        var plain = Self.lanes()
        Self.type("womenkanshu", &plain)
        XCTAssertFalse(self.candidates(plain).contains { $0.text == "我们看书" })
        var state = Self.lanes()
        Self.type("wo'menkanshu", &state, symbolStyle: .direct)
        XCTAssertEqual(try XCTUnwrap(self.candidates(state).first).text, "我们看书")
        var mixed = Self.lanes()
        Self.type("kazokunini'haotokaku", &mixed, symbolStyle: .direct)
        _ = mixed.english.finish(composingText: &mixed.composing)
        XCTAssertEqual(mixed.composing.convertTarget, "かぞくに你好とかく")
    }

    /// 範囲は無く候補だけがある列では、入力中の字を替えない
    func testCandidatesAloneKeepTheInput() {
        var state = Self.lanes()
        let shown = Self.type("nihao", &state).last
        XCTAssertTrue(state.english.finish(composingText: &state.composing))
        XCTAssertEqual(state.composing.convertTarget, shown)
        XCTAssertTrue(self.candidates(state).contains { $0.text == "你好" })
    }

    func testBackspaceGoesBackOneKeyAtATime() {
        var state = Self.lanes()
        let shown = Self.type("dkssud", &state)
        for count in stride(from: 5, to: 0, by: -1) {
            if !state.english.deleteBackward(count: 1, composingText: &state.composing) {
                state.composing.deleteBackwardFromCursorPosition(count: 1)
                state.english.didEdit(composingText: state.composing)
            }
            print("LANES_BACKSPACE \(count) \(state.composing.convertTarget) / 打ったとき \(shown[count - 1])")
        }
        XCTAssertFalse(state.composing.convertTarget.unicodeScalars.contains { (0xAC00...0xD7A3).contains($0.value) })
    }

    /// 変換キーのあとで 1 字消したら、消す前の列の候補は出さない
    func testBackspaceAfterConvertingDropsTheOldCandidates() {
        var state = Self.lanes()
        Self.type("nihao", &state)
        _ = state.english.finish(composingText: &state.composing)
        XCTAssertTrue(self.candidates(state).contains { $0.text == "你好" })
        if !state.english.deleteBackward(count: 1, composingText: &state.composing) {
            state.composing.deleteBackwardFromCursorPosition(count: 1)
            state.english.didEdit(composingText: state.composing)
        }
        XCTAssertFalse(self.candidates(state).contains { $0.text == "你好" })
    }

    func testNothingChangesWhenOff() {
        for keys in ["dkssudgktpdy", "womenqubeijing", "nihao", "senshuubeijingniitta", "watashihagithubwotsukau"] {
            var off = State()
            off.english.setLanes(korean: false, chinese: false, composingText: off.composing)
            Self.type(keys, &off)
            var plain = State()
            Self.type(keys, &plain)
            XCTAssertEqual(off.composing, plain.composing)
            XCTAssertNil(off.english.lanes)
            XCTAssertFalse(off.composing.convertTarget.unicodeScalars.contains { (0xAC00...0xD7A3).contains($0.value) || $0.value == 0x4EAC })
        }
    }
}
