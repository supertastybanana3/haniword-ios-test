//
//  KeyboardActionManager+Relay.swift
//  HaniWord: 中継 (外の機器で受けたキー) を、画面のキーを押したのと同じ処理に流す。
//
//  - 字: 画面の文字キーと同じ .input。日本語の面ではローマ字かな変換で入れる (数字・記号の面を出していても、物理キーはローマ字で打つ)。
//    日本語の面の記号は、Windows 版の HaniWord と同じく全角・和文の約物にする (, → 、 . → 。 - → ー [ → 「 ...)。
//    ただし数字のすぐ後ろの . , はそのまま (2.5・1,000。英字の打ち分けが数字の間の . , として扱う)。
//  - BackSpace: 削除キー (.delete(1))
//  - Space: 入力中なら次候補 (画面の 次候補 キーと同じ)、そうでなければ空白
//  - Enter: 入力中・候補を選んでいるなら確定、そうでなければ改行 (画面の Enter キーと同じ)
//  - ←→: カーソル、↑↓: 入力中は候補を前後に選ぶ
//  - 変換・無変換・半角/全角 (PC の側で kana・eisu・toggle に直す): 日本語と英字の面を切り替える
//  - F6・F7・F8: 入力中の文字列を ひらがな・カタカナ・半角カタカナ で確定する
//  このファイルは KeyboardActionManager を使うので、azooKeyTests には入れない (project.pbxproj の membershipExceptions)。
//

import CustardKit
import Foundation
import HaniWordRelay
import KanaKanjiConverterModule
import KeyboardViews

extension KeyboardActionManager {
    /// 中継で届いた 1 つの操作を処理する
    @MainActor func handleRelayCommand(_ command: HaniWordRelayCommand, variableStates: VariableStates) {
        switch command {
        case .text(let text):
            self.relayInput(text, variableStates: variableStates)
        case .key(let key):
            self.relayKey(key, variableStates: variableStates)
        }
    }

    /// 入力中 (未確定の字がある) か
    @MainActor private var relayIsComposing: Bool {
        !self.inputManager.composingText.isEmpty
    }

    @MainActor private func relayInput(_ text: String, variableStates: VariableStates) {
        let japanese = variableStates.keyboardLanguage == .ja_JP
        let input = japanese ? self.relayJapaneseSymbol(text) : text
        let style: InputStyle = japanese ? .roman2kana : .direct
        let saved = variableStates.inputStyle
        if saved != style {
            variableStates.setInputStyle(style)
        }
        self.registerActions([.input(input)], variableStates: variableStates)
        if saved != style {
            variableStates.setInputStyle(saved)
        }
    }

    /// 日本語の面での記号 (Windows 版の HaniWord の full_width.rs の HALF_FULL_AZOOKEY と同じ組)
    private static let relayJapaneseSymbols: [String: String] = [
        "!": "！", "\"": "”", "#": "＃", "$": "＄", "%": "％", "&": "＆", "'": "’", "(": "（", ")": "）", "*": "＊", "+": "＋",
        ",": "、", "-": "ー", ".": "。", "/": "・", ":": "：", ";": "；", "<": "＜", "=": "＝", ">": "＞", "?": "？", "@": "＠",
        "[": "「", "\\": "￥", "]": "」", "^": "＾", "_": "＿", "`": "｀", "{": "｛", "|": "｜", "}": "｝", "~": "～",
    ]

    @MainActor private func relayJapaneseSymbol(_ text: String) -> String {
        guard let symbol = Self.relayJapaneseSymbols[text] else {
            return text
        }
        // 数字のすぐ後ろの . , は小数点・桁区切りとしてそのまま
        if text == "." || text == "," {
            let before: Character?
            if self.relayIsComposing {
                let composing = self.inputManager.composingText
                before = composing.convertTarget.prefix(composing.convertTargetCursorPosition).last
            } else {
                before = self.inputManager.getSurroundingText().leftText.last
            }
            if let before, before.isASCII, before.isNumber {
                return text
            }
        }
        return symbol
    }

    @MainActor private func relayKey(_ key: HaniWordRelayCommand.Key, variableStates: VariableStates) {
        let hasResults = variableStates.resultModel.hasResults
        let selected = variableStates.resultModel.getSelectedCandidate() != nil
        switch key {
        case .backspace:
            self.registerActions([.delete(1)], variableStates: variableStates)
        case .delete:
            // 前へ消す (入力中は何もしない)
            if !self.relayIsComposing {
                self.registerActions([.delete(-1)], variableStates: variableStates)
            }
        case .space, .shiftSpace:
            if self.relayIsComposing && hasResults {
                self.registerActions([.selectCandidate(.offset(key == .space ? 1 : -1))], variableStates: variableStates)
            } else {
                self.registerActions([.input(" ")], variableStates: variableStates)
            }
        case .enter:
            if self.relayIsComposing || selected {
                self.registerActions([.enter], variableStates: variableStates)
            } else {
                self.registerActions([.input("\n")], variableStates: variableStates)
            }
        case .tab:
            if !self.relayIsComposing {
                self.registerActions([.input("\t", simplyInsert: true)], variableStates: variableStates)
            }
        case .escape:
            // 入力中の字を消す (Windows の IME の Esc に近い形)
            if self.relayIsComposing && !selected {
                let count = self.inputManager.composingText.convertTargetCursorPosition
                if count > 0 {
                    self.registerActions([.delete(count)], variableStates: variableStates)
                }
            }
        case .left:
            self.registerActions([.moveCursor(-1)], variableStates: variableStates)
        case .right:
            self.registerActions([.moveCursor(1)], variableStates: variableStates)
        case .up, .down:
            if self.relayIsComposing && hasResults {
                self.registerActions([.selectCandidate(.offset(key == .down ? 1 : -1))], variableStates: variableStates)
            }
        case .kana:
            self.registerActions([.moveTab(.system(.user_japanese))], variableStates: variableStates)
        case .eisu:
            self.registerActions([.moveTab(.system(.user_english))], variableStates: variableStates)
        case .toggle:
            let toJapanese = variableStates.keyboardLanguage != .ja_JP
            self.registerActions([.moveTab(.system(toJapanese ? .user_japanese : .user_english))], variableStates: variableStates)
        case .f6, .f7, .f8:
            guard self.relayIsComposing else {
                return
            }
            let form: CharacterForm = switch key {
            case .f6: .hiragana
            case .f7: .katakana
            default: .halfwidthKatakana
            }
            self.registerActions([.completeCharacterForm([form])], variableStates: variableStates)
        }
    }
}
