//
//  HaniWordBackgroundRequestTests.swift
//
//  HaniWord: 手が止まったあとの変換を画面と別の糸で走らせても (requestCandidatesInBackground)、画面の糸で走らせたときと同じ答えになること。例は自作
//

import Foundation
@testable import KanaKanjiConverterModuleWithDefaultDictionary
import XCTest

final class HaniWordBackgroundRequestTests: XCTestCase {
    private func options(english: Bool) -> ConvertRequestOptions {
        ConvertRequestOptions(
            N_best: 10,
            requireJapanesePrediction: .autoMix,
            requireEnglishPrediction: english ? .autoMix : .disabled,
            keyboardLanguage: .ja_JP,
            englishCandidateInRoman2KanaInput: english,
            fullWidthRomanCandidate: false,
            halfWidthKanaCandidate: true,
            learningType: .nothing,
            maxMemoryCount: 0,
            shouldResetMemory: false,
            memoryDirectoryURL: FileManager.default.temporaryDirectory,
            sharedContainerURL: FileManager.default.temporaryDirectory,
            textReplacer: .empty,
            specialCandidateProviders: [],
            typoCorrectionMode: .disabled,
            metadata: nil
        )
    }

    private final class Box: @unchecked Sendable {
        var texts: [String] = []
    }

    /// 別の糸で変換し、呼んだ側は終わりを待つ (画面の糸が待つときと同じ形)
    private func inBackground(_ converter: KanaKanjiConverter, _ composing: ComposingText, _ options: ConvertRequestOptions) -> [String] {
        converter.prepareForBackgroundRequest(composing, options: options)
        nonisolated(unsafe) let converter = converter
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            box.texts = converter.requestCandidatesInBackground(composing, options: options)?.mainResults.map(\.text) ?? []
            done.signal()
        }
        thread.stackSize = 4 << 20
        thread.start()
        done.wait()
        return box.texts
    }

    /// 1 字打つごとに変換し、every 回に 1 回だけ、同じ入力をもう一度変換する (手が止まったときの形)。もう一度の方を background で別の糸に
    private func type(_ keys: String, every: Int, english: Bool, background: Bool) -> [[String]] {
        let converter = KanaKanjiConverter.withDefaultDictionary()
        let options = self.options(english: english)
        var composing = ComposingText()
        var answers: [[String]] = []
        for (index, key) in keys.enumerated() {
            composing.insertAtCursorPosition(String(key), inputStyle: .roman2kana)
            answers.append(converter.requestCandidates(composing, options: options).mainResults.map(\.text))
            if index % every == every - 1 {
                answers.append(background ? self.inBackground(converter, composing, options) : converter.requestCandidates(composing, options: options).mainResults.map(\.text))
            }
        }
        return answers
    }

    func testSameAnswerFromBackgroundThread() {
        for keys in ["asahayakuniekimaedematteimasu", "atarasiikasawokattakaerimiti", "konoheyahatottemosizukadesune"] {
            for english in [false, true] {
                let expected = self.type(keys, every: 4, english: english, background: false)
                let actual = self.type(keys, every: 4, english: english, background: true)
                XCTAssertEqual(actual, expected, keys)
                XCTAssertFalse(expected.contains { $0.isEmpty })
            }
        }
    }

    /// やめさせた変換は答えを返さず、そのあとの変換の答えも変えない
    func testCancelledRequestReturnsNothingAndLeavesNoTrace() {
        let keys = "atarasiikasawokattakaerimiti"
        let options = self.options(english: true)
        var answers: [[[String]]] = []
        for cancels in [false, true] {
            let converter = KanaKanjiConverter.withDefaultDictionary()
            var composing = ComposingText()
            var texts: [[String]] = []
            for (index, key) in keys.enumerated() {
                composing.insertAtCursorPosition(String(key), inputStyle: .roman2kana)
                if cancels, index % 4 == 3 {
                    let cancellation = HaniWordConversionCancellation()
                    cancellation.cancel()
                    XCTAssertNil(converter.requestCandidatesInBackground(composing, options: options, cancellation: cancellation))
                }
                texts.append(converter.requestCandidates(composing, options: options).mainResults.map(\.text))
            }
            // 印を付けなければ、渡しても答えが返る
            XCTAssertNotNil(converter.requestCandidatesInBackground(composing, options: options, cancellation: .init()))
            answers.append(texts)
        }
        XCTAssertEqual(answers[0], answers[1])
    }

    /// 画面の糸が別の糸の終わりを待っていても、英単語の補完で互いに待って止まらない (補完を前もって引いていなくても)
    func testMainThreadCanWaitForBackgroundRequest() {
        let converter = KanaKanjiConverter.withDefaultDictionary()
        var typed = ComposingText()
        typed.insertAtCursorPosition("apple", inputStyle: .roman2kana)
        let composing = typed
        let options = self.options(english: true)
        nonisolated(unsafe) let shared = converter
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            _ = shared.requestCandidatesInBackground(composing, options: options)
            done.signal()
        }
        thread.stackSize = 4 << 20
        thread.start()
        XCTAssertEqual(done.wait(timeout: .now() + 20), .success)
    }

    /// 替えた読みの自然さは、AI を使わない設定・比べる物が無い・やめる印が付いているときは返さず、変換の覚えも替えない
    func testReadingGainsNeedsTheModel() {
        let converter = KanaKanjiConverter.withDefaultDictionary()
        var typed = ComposingText()
        typed.insertAtCursorPosition("kuruma", inputStyle: .roman2kana)
        let options = self.options(english: false)
        let before = converter.requestCandidates(typed, options: options).mainResults.map(\.text)
        let alternatives = [HaniWordReadingAlternative(reading: "くるみ", prior: -1)]
        XCTAssertNil(converter.readingGains(typed: "くるま", alternatives: alternatives, options: options))
        XCTAssertNil(converter.readingGains(typed: "くるま", alternatives: [], options: options))
        let cancellation = HaniWordConversionCancellation()
        cancellation.cancel()
        XCTAssertNil(converter.readingGains(typed: "くるま", alternatives: alternatives, options: options, cancellation: cancellation))
        XCTAssertEqual(converter.requestCandidates(typed, options: options).mainResults.map(\.text), before)
    }
}
