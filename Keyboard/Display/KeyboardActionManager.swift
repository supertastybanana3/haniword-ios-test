//
//  KeyboardActionManager.swift
//  azooKey
//
//  Created by ensan on 2020/04/10.
//  Copyright © 2020 ensan. All rights reserved.
//

import AzooKeyUtils
import Foundation
import HaniWordAltInputCore
import KanaKanjiConverterModule
import enum KeyboardExtensionUtils.AnyTextDocumentProxy
import enum KeyboardExtensionUtils.HaniWordFirstKeyLog
import enum KeyboardExtensionUtils.HaniWordHostEventLog
import struct KeyboardExtensionUtils.ObservedTextState
import struct KeyboardExtensionUtils.TextChangeContext
import KeyboardViews
import SwiftUI
import SwiftUtils

/// キーボードへのアクション部門の動作を担う。
final class KeyboardActionManager: UserActionManager, @unchecked Sendable {
    override init() {}

    var inputManager = InputManager()
    private weak var delegate: KeyboardViewController?

    // 即時変数
    private var tasks: [(type: LongpressActionType, task: Task<Void, any Error>)] = []
    private var textChangeContext = TextChangeContext()
    private var pendingReportDismissTask: Task<Void, Never>?
    /// HaniWord: 候補の列の候補を押して確定した直後の控え (削除キーのつもりで真上の候補を押したときの取り消し)
    private var tappedCommit: (commit: InputManager.CandidateCommit, at: Date)?

    // キーボードを閉じる際に呼び出す
    // inputManagerはキーボードを閉じる際にある種の操作を行う
    @MainActor func closeKeyboard() {
        self.inputManager.closeKeyboard()
        for (_, task) in self.tasks {
            task.cancel()
        }
        self.tasks = []
        self.textChangeContext.reset()
    }

    @MainActor func importDynamicUserDictionary(_ userDictionary: [DicdataElement]) {
        self.inputManager.importDynamicUserDictionary(userDictionary)
    }

    /// HaniWord: AI の変換がオンなら zenz の重みを裏で読み始める (キーボードを出したとき)
    @MainActor func preloadZenzIfEnabled() {
        self.inputManager.preloadZenzIfEnabled()
    }

    /// HaniWord: 中に入力中の字が無ければ、文書に残った下線の字を外す (キーボードを出した時)
    @MainActor func unmarkStaleMarkedText() {
        self.inputManager.unmarkStaleMarkedText()
    }

    /// HaniWord: 文字入力の言語を今の面に合わせる (違うときだけ)
    @MainActor func syncKeyboardLanguage(_ language: KeyboardLanguage) {
        self.inputManager.syncKeyboardLanguage(language)
    }

    /// HaniWord: 押した位置のくせの分だけ、字のキーの押せる範囲をずらす量を作り直す
    @MainActor func updateHitAreas() {
        self.inputManager.updateHitAreas()
    }

    @MainActor  func setDelegateViewController(_ controller: KeyboardViewController) {
        self.delegate = controller
        self.inputManager.setTextDocumentProxy(.mainProxy(controller.textDocumentProxy))
    }

    @MainActor func setResultViewUpdateCallback(_ variableStates: VariableStates) {
        self.inputManager.setUpdateResult { [weak variableStates, weak self] update in
            if let variableStates {
                update(&variableStates.resultModel)
                self?.refreshUpsideComponent(for: variableStates)
            }
        }
        self.inputManager.setCandidateScroll(variableStates.candidateScroll)
    }

    override func setTextDocumentProxy(_ proxy: AnyTextDocumentProxy) {
        self.inputManager.setTextDocumentProxy(proxy)
    }

    override func makeChangeKeyboardButtonView<Extension: ApplicationSpecificKeyboardViewExtension>() -> ChangeKeyboardButtonView<Extension> {
        delegate?.makeChangeKeyboardButtonView(size: Design.fonts.iconFontSize(keyViewFontSizePreference: Extension.SettingProvider.keyViewFontSize)) ?? ChangeKeyboardButtonView(selector: nil, size: Design.fonts.iconFontSize(keyViewFontSizePreference: Extension.SettingProvider.keyViewFontSize))
    }

    /// 変換を確定した場合に呼ばれる。
    /// - Parameters:
    ///   - candidate: 確定された候補。
    ///   - variableStates: 状態。
    /// HaniWord: 確定を取り消す操作 (確定した字と、後ろに入れた空白などを消してから、打ったキーの列を入れ直す)
    /// HaniWord: 英字を打つ面に替わったら、1 段目の左のキーで選ぶ入力の道を切る (打ちかけは切ったときと同じく確定する)。日本語の面に戻っても切ったまま
    @MainActor private func modeKFollowLanguage(variableStates: VariableStates) {
        guard self.inputManager.modeKActive || variableStates.boolStates.isModeK,
              !AltInputToggle.next(true, .language(variableStates.keyboardLanguage)) else {
            return
        }
        _ = self.inputManager.setModeK(false)
        variableStates.boolStates.isModeK = false
    }

    /// HaniWord: 1 段目の左のキーで選ぶ入力の道で打った字。空白は候補を選ぶ、英字・ー は打った並びに足す。
    /// ほかの字 (句読点・記号など) は確定せずに区切りとして入力の中に残す (候補欄で選んでいた表記は、そのかたまりの表記に)
    @MainActor private func handleModeKInput(_ text: String, variableStates: VariableStates) {
        if text == " " {
            guard !self.inputManager.composingText.isEmpty else {
                self.inputManager.modeKPunctuate(text, choice: nil)
                return
            }
            if self.inputManager.modeKHandleSpace() {
                variableStates.resultModel.setSelectionRequest(.offset(1))
            }
            return
        }
        let selected = variableStates.resultModel.getSelectedCandidate()
        if self.inputManager.modeKAccepts(text) {
            if let selected {
                self.notifyComplete(selected, variableStates: variableStates)
            }
            self.inputManager.modeKInput(text)
        } else if let head = selected as? Candidate, self.inputManager.modeKIsHead(head) {
            // 頭の区切りだけの候補を選んでいたら、その区切りまでを確定してから区切りの字を足す
            self.notifyComplete(head, variableStates: variableStates)
            self.inputManager.modeKPunctuate(text, choice: nil)
        } else {
            variableStates.resultModel.setSelectionRequest(nil)
            self.inputManager.modeKPunctuate(text, choice: (selected as? Candidate)?.text)
        }
    }

    private static func commitUndoAction(_ undo: (committed: String, restore: String), extraDeleted: Int = 0) -> ActionType {
        .boolSwitch(.boolLiteral(true), trueAction: [.delete(undo.committed.count + extraDeleted), .input(undo.restore)], falseAction: [])
    }

    override func notifyComplete(_ candidate: any ResultViewItemData, variableStates: VariableStates) {
        // HaniWord: 押した候補は今見えている一覧の物なので、途中の AI の清書は入れない
        self.inputManager.finishBackgroundRefine(.discard)
        self.tappedCommit = nil
        self.inputManager.clearCandidateCommit()
        if let candidate = candidate as? Candidate {
            // HaniWord: 1 段目の左のキーで選ぶ入力の道では、選んだかたまりだけを替えて入力中の全部を確定する (頭の区切りだけの候補は、その区切りまで)
            if !self.inputManager.modeKSelect(candidate) {
                self.inputManager.complete(candidate: candidate)
            }
            self.registerActions(candidate.actions.map(\.action), variableStates: variableStates)
            // HaniWord: 候補を押して確定した直後も「取り消す」を出す
            if let undo = self.inputManager.takeCommitUndo() {
                variableStates.textChangedCount = self.inputManager.getTextChangedCount()
                variableStates.undoAction = .init(action: Self.commitUndoAction(undo), textChangedCount: variableStates.textChangedCount)
            }
            // HaniWord: 指で押した確定だけを控える (確定のあとにカーソルを動かす候補は除く)
            if HaniWordCandidateTap.isPressing, candidate.actions.isEmpty, let commit = self.inputManager.lastCandidateCommit {
                self.tappedCommit = (commit, Date())
            }
        } else if let candidate = candidate as? ReplacementCandidate {
            self.inputManager.replaceLastCharacters(table: [candidate.target: candidate.replace], inputStyle: .direct)
            variableStates.keyboardInternalSettingManager.update(\.tabCharacterPreference) { item in
                switch candidate.targetType {
                case .emoji:
                    item.setPreference(base: candidate.base, replace: candidate.replace, for: .system(.emoji))
                }
            }
        } else if let candidate = candidate as? PostCompositionPredictionCandidate {
            self.inputManager.input(text: candidate.text, simpleInsert: true, inputStyle: .direct)
            if !candidate.isTerminal {
                self.inputManager.postCompositionPredictionCandidateSelected(candidate: candidate)
            } else {
                self.inputManager.resetPostCompositionPredictionCandidates()
            }
        } else if candidate is EmojiTabShortcutCandidate {
            // 入力を削除して絵文字タブに移動する
            self.inputManager.deleteBackward(convertTargetCount: self.inputManager.composingText.convertTargetCursorPosition)
            self.inputManager.stopComposition()
            self.setTextDocumentProxy(.preference(.main))
            self.registerActions([.setUpsideComponent(nil), .moveTab(.system(.emoji_tab))], variableStates: variableStates)
        } else {
            debug("notifyComplete: 確定できません")
        }
        // 左右の文字列
        let (left, center, right) = self.inputManager.getSurroundingText()
        // MARK: Replacementの更新をする
        let target = variableStates.tabManager.existentialTab().replacementTarget
        if !target.isEmpty {
            self.inputManager.updateTextReplacementCandidates(left: left, center: center, right: right, target: target)
        }
        // エンターキーの状態の更新
        variableStates.setEnterKeyState(self.inputManager.getEnterKeyState())
    }

    /// HaniWord: 削除キーのつもりで真上の候補を押した直後の削除キーなら、1 字消すかわりに、その確定を取り消して入力中に戻す
    @MainActor private func restoreMistappedCommit(requireSetResult: Bool, inputStyle: InputStyle) -> Bool {
        guard let tapped = self.tappedCommit else {
            return false
        }
        self.tappedCommit = nil
        guard HaniWordMistapUndo.shouldUndo(tap: HaniWordCandidateTap.last, deleteKey: HaniWordCandidateTap.deleteKey, committedAt: tapped.at, now: Date()),
              self.inputManager.canRestore(tapped.commit) else {
            return false
        }
        self.inputManager.restoreComposition(tapped.commit, requireSetResult: requireSetResult, inputStyle: inputStyle)
        return true
    }

    override func notifyForgetCandidate(_ candidate: any ResultViewItemData, variableStates: VariableStates) {
        if let candidate = candidate as? Candidate {
            self.inputManager.forgetMemory(candidate)
            variableStates.temporalMessage = .doneForgetCandidate
        }
    }

    @MainActor override func notifyReportWrongConversion(_ candidate: any ResultViewItemData, index: Int?, variableStates: VariableStates) async {
        await handleReportWrongConversion(candidate, index: index, variableStates: variableStates)
    }

    @MainActor override func prepareReportSuggestion(candidate: any ResultViewItemData, index: Int, variableStates: VariableStates) {
        handlePrepareReportSuggestion(candidate: candidate, index: index, variableStates: variableStates)
    }

    @MainActor override func reportSuggestion(_ content: ReportContent, variableStates: VariableStates) async -> Bool {
        await handleReportSuggestion(content, variableStates: variableStates)
    }

    @MainActor override func presentReportDetail(_ content: ReportContent, variableStates: VariableStates) {
        handlePresentReportDetail(content, variableStates: variableStates)
    }

    @MainActor override func dismissReportDetail(variableStates: VariableStates) {
        handleDismissReportDetail(variableStates: variableStates)
    }

    private func showResultView(variableStates: VariableStates) {
        variableStates.barState = .none
    }

    @MainActor
    private func textEditingActionDidBegin(variableStates: VariableStates) {
        self.showResultView(variableStates: variableStates)
        self.dismissReportInterfacesIfNeeded(variableStates: variableStates)
    }

    @MainActor private func shiftStateOff(variableStates: VariableStates) {
        // HaniWord: 1 回押しは戻す。shift を押したまま打っている間は大文字を続ける (iPad の純正と同じ。HaniWordShiftKey)
        variableStates.shiftKeyDidType()
    }

    // HaniWord: 空白キーの長押しのトラックパッドの間の、カーソルの位置の見積もり (HaniWordTrackpadCursor)
    private var trackpadCursor = HaniWordTrackpadCursor()

    @MainActor override func trackpadDidBegin(variableStates: VariableStates) {
        self.trackpadCursor.reset()
    }

    /// HaniWord: トラックパッドの指の動き。左右は字の数、上下は改行で区切った行の同じ桁へ (見えている文脈の中で)
    @MainActor override func moveCursorByTrackpad(columns: Int, lines: Int, variableStates: VariableStates) {
        if !self.inputManager.composingText.isEmpty || self.inputManager.isSelected {
            // 入力中・候補を選んでいる間は今までどおり (ライブ変換なら確定してから動く)。上下の指の動きは確定するときだけ使う
            self.trackpadCursor.reset()
            if columns != 0 {
                self.registerActions([.moveCursor(columns)], variableStates: variableStates)
            } else if lines != 0 && (self.inputManager.liveConversionManager.enabled || self.inputManager.modeKActive) {
                self.registerActions([.moveCursor(lines)], variableStates: variableStates)
            }
            return
        }
        let context = self.inputManager.trackpadContext()
        let offset = self.trackpadCursor.step(columns: columns, lines: lines, readBefore: context.before, readAfter: context.after)
        guard offset != 0 else {
            return
        }
        self.inputManager.moveCursorForTrackpad(utf16Offset: offset)
        variableStates.textChangedCount = self.inputManager.getTextChangedCount()
        self.inputManager.resetPostCompositionPredictionCandidatesIfNecessary(textChangedCount: variableStates.textChangedCount)
    }

    @MainActor private func doAction(_ action: ActionType, requireSetResult: Bool = true, variableStates: VariableStates) {
        debug("doAction", action)
        var undoAction: ActionType?
        switch action {
        case let .input(text, simpleInsert):
            // HaniWord: 文字入力の言語を今の面に合わせてから入れる (前は操作の終わりにだけ合わせていたので、前回を言語「なし」の面で閉じると、
            // 次に出した最初の 1 字が入力中の字にならずに直に入っていた)
            HaniWordFirstKeyLog.note("input kind=\(HaniWordFirstKeyLog.kind(text)) simple=\(simpleInsert) language(before)=\(self.inputManager.currentKeyboardLanguage) tab=\(variableStates.keyboardLanguage) composing=\(!self.inputManager.composingText.isEmpty)")
            self.inputManager.syncKeyboardLanguage(variableStates.keyboardLanguage)
            self.textEditingActionDidBegin(variableStates: variableStates)
            let input: String
            // iPad の日本語の並びには shift があるので、日本語でも大文字にする（純正と同じ）
            if (variableStates.boolStates.isCapsLocked || variableStates.boolStates.isShifted) && [.en_US, .el_GR, .ja_JP].contains(variableStates.keyboardLanguage) {
                input = text.uppercased()
            } else {
                input = text
            }

            // HaniWord: 1 段目の左のキー (切り替え) と、その入力の道で打った字
            if text == HaniWordModeKKey.text {
                variableStates.boolStates.isModeK = self.inputManager.setModeK(!self.inputManager.modeKActive)
                break
            }
            self.modeKFollowLanguage(variableStates: variableStates)
            if self.inputManager.modeKActive != variableStates.boolStates.isModeK {
                variableStates.boolStates.isModeK = self.inputManager.setModeK(variableStates.boolStates.isModeK)
            }
            if self.inputManager.modeKActive, !simpleInsert {
                self.handleModeKInput(input, variableStates: variableStates)
                self.shiftStateOff(variableStates: variableStates)
                break
            }
            if input == " ", !simpleInsert, variableStates.resultModel.getSelectedCandidate() == nil,
               let actions = self.inputManager.commitWithSpaceKey() {
                // HaniWord: ふつうの空白キー (次候補キーを使わない設定) でも、英字だけを打っているときは打ち終えた区切りで英字のまま確定して
                // 半角の空白 (べってr → better。次候補キーの道と同じ。Windows 版の Space)
                self.registerActions(actions, variableStates: variableStates)
                if let undo = self.inputManager.takeCommitUndo() {
                    undoAction = Self.commitUndoAction(undo, extraDeleted: 1)
                }
            } else if variableStates.resultModel.getSelectedCandidate() != nil, self.inputManager.numberContinuesAfterSelection(input) {
                // HaniWord: 2。 を次候補で選んでから数字を打ったら、確定せずに入力に戻して小数点・桁区切りに (2.5。Windows 版と同じ)
                variableStates.resultModel.setSelectionRequest(nil)
                self.inputManager.input(text: input, requireSetResult: requireSetResult, simpleInsert: simpleInsert, inputStyle: variableStates.inputStyle)
            } else if let candidate = variableStates.resultModel.getSelectedCandidate() {
                if let candidate = candidate as? Candidate,
                   requireSetResult,
                   self.inputManager.completeAndStartNewComposition(candidate: candidate, with: input, simpleInsert: simpleInsert, inputStyle: variableStates.inputStyle) {
                    self.registerActions(candidate.actions.map(\.action), variableStates: variableStates)
                    let (left, center, right) = self.inputManager.getSurroundingText()
                    let target = variableStates.tabManager.existentialTab().replacementTarget
                    if !target.isEmpty {
                        self.inputManager.updateTextReplacementCandidates(left: left, center: center, right: right, target: target)
                    }
                    variableStates.setEnterKeyState(self.inputManager.getEnterKeyState())
                } else {
                    self.notifyComplete(candidate, variableStates: variableStates)
                    self.inputManager.input(text: input, requireSetResult: requireSetResult, simpleInsert: simpleInsert, inputStyle: variableStates.inputStyle)
                }
            } else {
                self.inputManager.input(text: input, requireSetResult: requireSetResult, simpleInsert: simpleInsert, inputStyle: variableStates.inputStyle)
            }
            self.shiftStateOff(variableStates: variableStates)
        case let .insertMainDisplay(text):
            self.inputManager.insertMainDisplayText(text)
            self.shiftStateOff(variableStates: variableStates)
        case let .delete(count):
            self.textEditingActionDidBegin(variableStates: variableStates)
            self.shiftStateOff(variableStates: variableStates)
            if count == 1, self.restoreMistappedCommit(requireSetResult: requireSetResult, inputStyle: variableStates.inputStyle) {
                break
            }
            self.inputManager.deleteBackward(convertTargetCount: count, requireSetResult: requireSetResult)
        case .smoothDelete:
            KeyboardFeedback<AzooKeyKeyboardViewExtension>.smoothDelete()
            self.textEditingActionDidBegin(variableStates: variableStates)
            self.shiftStateOff(variableStates: variableStates)
            let deletedText = self.inputManager.smoothDelete(requireSetResult: requireSetResult)
            if !deletedText.isEmpty {
                undoAction = .input(deletedText, simplyInsert: true)
            }
        case let .smartDelete(item):
            self.textEditingActionDidBegin(variableStates: variableStates)
            self.shiftStateOff(variableStates: variableStates)
            let deletedText: String
            switch item.direction {
            case .forward:
                deletedText = self.inputManager.smoothDeleteForward(to: item.targets.map {Character($0)}, requireSetResult: requireSetResult)
            case .backward:
                deletedText = self.inputManager.smoothDelete(to: item.targets.map {Character($0)}, requireSetResult: requireSetResult)
            }
            if !deletedText.isEmpty {
                undoAction = .input(deletedText, simplyInsert: true)
            }
        case .paste:
            // ペーストではシフトを解除しない
            if SemiStaticStates.shared.hasFullAccess {
                self.inputManager.paste()
            }

        case let .moveCursor(count):
            // カーソル移動ではシフトを解除しない
            self.inputManager.moveCursor(count: count, requireSetResult: requireSetResult)

        case let .smartMoveCursor(item):
            switch item.direction {
            case .forward:
                self.inputManager.smartMoveCursorForward(to: item.targets.map {Character($0)}, requireSetResult: requireSetResult)
            case .backward:
                self.inputManager.smartMoveCursorBackward(to: item.targets.map {Character($0)}, requireSetResult: requireSetResult)
            }

        case let .setCursorBar(operation):
            self.dismissReportInterfacesIfNeeded(variableStates: variableStates)
            let (left, center, right) = self.inputManager.getSurroundingText()
            variableStates.setSurroundingText(leftSide: left, center: center, rightSide: right)
            switch operation {
            case .on:
                variableStates.barState = .cursor
            case .off:
                variableStates.barState = .none
            case .toggle:
                if variableStates.barState == .cursor {
                    variableStates.barState = .none
                } else {
                    variableStates.barState = .cursor
                }
            }

        case .enter:
            self.textEditingActionDidBegin(variableStates: variableStates)
            self.shiftStateOff(variableStates: variableStates)
            if let candidate = variableStates.resultModel.getSelectedCandidate() {
                self.notifyComplete(candidate, variableStates: variableStates)
            } else {
                // HaniWord: Enter でも、打ち終えたときの区切りで英字を入れ直してから確定する (空白なしで打った英語の句・製品名に空白。Windows 版の Enter と同じ)
                _ = self.inputManager.finishAutoEnglish(enter: true)
                let actions = self.inputManager.enter(requireSetResult: requireSetResult)
                self.registerActions(actions, variableStates: variableStates)
                // HaniWord: 確定の直後は、候補欄の「取り消す」で確定した字を消して入力中に戻せる (Windows 版の Ctrl+BackSpace の UndoCommit)
                if let undo = self.inputManager.takeCommitUndo() {
                    undoAction = Self.commitUndoAction(undo)
                }
            }
        case .completeCharacterForm(let forms):
            self.textEditingActionDidBegin(variableStates: variableStates)
            self.shiftStateOff(variableStates: variableStates)
            self.notifyComplete(self.inputManager.getCandidate(for: forms), variableStates: variableStates)

        case let .changeCharacterType(behavior):
            self.textEditingActionDidBegin(variableStates: variableStates)
            self.shiftStateOff(variableStates: variableStates)
            self.inputManager.changeCharacter(behavior: behavior, requireSetResult: requireSetResult, inputStyle: variableStates.inputStyle)

        case let .replaceLastCharacters(table):
            self.textEditingActionDidBegin(variableStates: variableStates)
            self.shiftStateOff(variableStates: variableStates)
            self.inputManager.replaceLastCharacters(table: table, requireSetResult: requireSetResult, inputStyle: variableStates.inputStyle)

        case let .selectCandidate(selection):
            // HaniWord: 1 段目の左のキーで選ぶ入力の道では、候補ができるのを待ってから選ぶ
            if self.inputManager.modeKActive, !self.inputManager.composingText.isEmpty {
                if self.inputManager.modeKHandleSpace() {
                    variableStates.resultModel.setSelectionRequest(selection)
                }
                break
            }
            // HaniWord: 次候補を初めて押したとき (まだ候補を選んでいない)、打ち終えたときの区切りで英字を入れ直してから選ぶ
            if case .offset = selection, variableStates.resultModel.getSelectedCandidate() == nil {
                _ = self.inputManager.finishAutoEnglish()
                // HaniWord: 英字だけを打っているときの空白は、確定して半角の空白 (Windows 版の english_only_at_boundary)
                if let actions = self.inputManager.commitEnglishWithSpaceIfNeeded() {
                    self.registerActions(actions, variableStates: variableStates)
                    if let undo = self.inputManager.takeCommitUndo() {
                        undoAction = Self.commitUndoAction(undo, extraDeleted: 1)
                    }
                    break
                }
                // HaniWord: まだ AI で変換していなければ変換してから選ぶ (長い入力は AI を 1 番目、短い入力は辞書を 1 番目・AI を 2 番目)
                self.inputManager.prepareCandidatesForSelection()
                // HaniWord: 隣のキーの打ち間違いの候補を、選ぶ前に混ぜる (手が止まる前に押したとき)
                self.inputManager.applyTypoCandidateNow()
                // HaniWord: 一覧の 1 番目が入力欄と同じ字を足した物なら、その次から選び始める (押しても字が替わらない 1 回を作らない)
                if self.inputManager.startsSelectionAfterFirst {
                    variableStates.resultModel.setSelectionRequest(.first)
                }
            }
            variableStates.resultModel.setSelectionRequest(selection)
        case let .moveTab(type):
            // タブ移動ではシフトを解除しない
            self.dismissReportInterfacesIfNeeded(variableStates: variableStates)
            variableStates.setTab(type)

        case let .setUpsideComponent(type):
            self.applyUpsideComponent(type, variableStates: variableStates)

        case let .setTabBar(operation):
            self.dismissReportInterfacesIfNeeded(variableStates: variableStates)
            switch operation {
            case .on:
                variableStates.barState = .tab
            case .off:
                variableStates.barState = .none
            case .toggle:
                if variableStates.barState == .tab {
                    variableStates.barState = .none
                } else {
                    variableStates.barState = .tab
                }
            }

        case .enableResizingMode:
            variableStates.setResizingMode(.resizing)

        case .hideLearningMemory:
            self.hideLearningMemory()

        case .dismissKeyboard:
            // HaniWord: 下げる前に、今見えている字のまま確定を書く (下げたあとの書き込みは文書に届かず、下線の字が残っていた)
            self.inputManager.commitShownTextBeforeClosing()
            self.delegate?.dismissKeyboard()

        case let .openApp(scheme):
            delegate?.openApp(scheme: scheme)

        case let .setBoolState(key, operation):
            switch operation {
            case .on:
                variableStates.boolStates[key] = true
            case .off:
                variableStates.boolStates[key] = false
            case .toggle:
                variableStates.boolStates[key]?.toggle()
            }
        case let .boolSwitch(compiledExpression, trueAction, falseAction):
            if let condition = variableStates.boolStates.evaluateExpression(compiledExpression) {
                if condition {
                    self.registerActions(trueAction, variableStates: variableStates)
                } else {
                    self.registerActions(falseAction, variableStates: variableStates)
                }
            }
        case let .setSearchQuery(query, target):
            let results = self.inputManager.getSearchResult(query: query, target: target)
            variableStates.resultModel.setSearchResults(results)
            self.refreshUpsideComponent(for: variableStates)
        }

        if requireSetResult {
            // MARK: VariableStateに操作の結果を反映する
            // 左右の文字列
            let (left, center, right) = self.inputManager.getSurroundingText()
            variableStates.setSurroundingText(leftSide: left, center: center, rightSide: right)
            // エンターキーの状態
            variableStates.setEnterKeyState(
                variableStates.resultModel.getSelectedCandidate() == nil ? self.inputManager.getEnterKeyState() : .complete
            )
            // 文字列の変更を適用
            variableStates.textChangedCount = self.inputManager.getTextChangedCount()
            // 必要に応じて予測変換をリセット
            self.inputManager.resetPostCompositionPredictionCandidatesIfNecessary(textChangedCount: variableStates.textChangedCount)

            if let undoAction {
                variableStates.undoAction = .init(action: undoAction, textChangedCount: variableStates.textChangedCount)
            }
            // MARK: 言語を更新する
            self.inputManager.setKeyboardLanguage(variableStates.keyboardLanguage)
            self.modeKFollowLanguage(variableStates: variableStates)
            // MARK: Replacementの更新をする
            if !variableStates.tabManager.existentialTab().replacementTarget.isEmpty {
                self.inputManager.updateTextReplacementCandidates(left: left, center: center, right: right, target: variableStates.tabManager.existentialTab().replacementTarget)
            }
        }
    }

    @MainActor
    private func refreshUpsideComponent(for variableStates: VariableStates) {
        let current = variableStates.upsideComponent
        let hasSupplementary = variableStates.resultModel.hasSupplementaryCandidates

        var nextComponent = current
        if hasSupplementary {
            if current == nil || current == .supplementaryCandidates {
                nextComponent = .supplementaryCandidates
            }
        } else if current == .supplementaryCandidates {
            nextComponent = nil
        }

        if nextComponent != current {
            self.applyUpsideComponent(nextComponent, variableStates: variableStates)
        } else {
            variableStates.setHasUpsideComponent(variableStates.upsideComponent != nil)
        }
    }

    @MainActor
    func applyUpsideComponent(_ component: UpsideComponent?, variableStates: VariableStates) {
        if variableStates.upsideComponent == component {
            variableStates.setHasUpsideComponent(variableStates.upsideComponent != nil)
            return
        }

        self.delegate?.prepareScreenHeight(for: component)

        DispatchQueue.main.async { [weak variableStates, weak self] in
            guard let variableStates else {
                return
            }
            if component == nil {
                variableStates.reportSuggestionState?.clearTimestamp()
                self?.pendingReportDismissTask?.cancel()
                self?.pendingReportDismissTask = nil
            } else if case .reportSuggestion = component {
                self?.pendingReportDismissTask?.cancel()
                self?.pendingReportDismissTask = nil
            }
            variableStates.upsideComponent = component
            variableStates.setHasUpsideComponent(variableStates.upsideComponent != nil)
            self?.delegate?.updateScreenHeight()
        }
    }

    /// 押した場合に行われる。
    /// - Parameters:
    ///   - action: 行われた動作。
    override func registerAction(_ action: ActionType, variableStates: VariableStates) {
        self.finishBackgroundRefine(before: action)
        self.doAction(action, variableStates: variableStates)
    }

    /// HaniWord: 別の糸の AI の清書が途中なら、キーの操作の前に片づける。字を打つ・消す・カーソルを動かすと清書は作り直しになるので、途中の計算はやめさせて待たせない。
    /// 改行 (確定) のときも入れずに、見えている字を確定する。空白 (次候補) などは、終わりを待って清書の一覧を使う
    @MainActor private func finishBackgroundRefine(before action: ActionType?) {
        let ending: InputManager.BackgroundRefineEnding = switch action {
        case .enter:
            .discard
        case .input(let text, _) where !text.allSatisfy(\.isWhitespace):
            .applyIfDone
        case .delete, .smoothDelete, .smartDelete, .moveCursor, .smartMoveCursor, .changeCharacterType, .replaceLastCharacters:
            .applyIfDone
        default:
            .wait
        }
        self.inputManager.finishBackgroundRefine(ending)
    }

    private enum ActionTriggerStyle {
        /// 集約対象ではない
        case irrelevant
        /// 集約を強制的に止める
        case separator
        /// 集約できるアクション
        case maybe
    }

    private func actionTriggerStyle(_ action: ActionType) -> ActionTriggerStyle {
        switch action {
        case .input, .delete, .changeCharacterType, .smoothDelete, .smartDelete, .moveCursor, .replaceLastCharacters, .smartMoveCursor:
            .maybe
        case .enter:
            .separator
        default:
            .irrelevant
        }
    }

    /// actionの塊を実行する
    ///  - parameters:
    ///    - actionBlock: アクションの一連の列。1つのブロックの中には任意個の集約対象のアクションと集約対象でないアクションが含まれ、先頭にのみ集約できないアクションが出現できる
    @MainActor private func runActionBlock(actionBlock: some BidirectionalCollection<ActionType>, variableStates: VariableStates) {
        // setResult可能な最後の
        if let lastIndex = actionBlock.lastIndex(where: { actionTriggerStyle($0) != .irrelevant }) {
            for (i, action) in zip(actionBlock.indices, actionBlock) {
                if i == lastIndex {
                    self.doAction(action, requireSetResult: true, variableStates: variableStates)
                } else {
                    self.doAction(action, requireSetResult: false, variableStates: variableStates)
                }
            }
        } else {
            for action in actionBlock {
                self.doAction(action, variableStates: variableStates)
            }
        }
    }

    /// 複数のアクションを実行する
    /// - note: アクションを実行する前に最適化を施すことでパフォーマンスを向上させる
    ///  サポートされている最適化
    /// - `setResult`を一度のみ実施する
    override func registerActions(_ actions: [ActionType], variableStates: VariableStates) {
        self.finishBackgroundRefine(before: actions.first)
        var actions = actions[...]
        while let firstIndex = actions.firstIndex(where: { actionTriggerStyle($0) == .separator }) {
            self.runActionBlock(actionBlock: actions[..<firstIndex], variableStates: variableStates)
            self.doAction(actions[firstIndex], variableStates: variableStates)
            actions = actions[(firstIndex + 1)...]
        }
        self.runActionBlock(actionBlock: actions, variableStates: variableStates)
        #if HANIWORD_TEXT_PROBE_STALL
        // 試験の組み立てだけ: 遅い変換の代わりにメインの糸を止める (配る版には入らない)
        Thread.sleep(forTimeInterval: 0.2)
        #endif
    }

    @MainActor
    private func dismissReportInterfacesIfNeeded(variableStates: VariableStates) {
        if case .reportSuggestion = variableStates.upsideComponent, let reportSuggestionState = variableStates.reportSuggestionState {
            let minimumDisplayInterval: TimeInterval = 3  // 3秒
            let presentedAt = reportSuggestionState.presentedAt ?? Date()
            let elapsed = Date().timeIntervalSince(presentedAt)
            if elapsed >= minimumDisplayInterval {
                self.performReportDismiss(variableStates: variableStates)
            } else {
                pendingReportDismissTask?.cancel()
                pendingReportDismissTask = Task { @MainActor [weak self, weak variableStates] in
                    // 3秒程度表示しておく
                    try? await Task.sleep(for: .seconds(3))
                    guard let self, let variableStates else {
                        return
                    }
                    self.performReportDismiss(variableStates: variableStates)
                }
            }
        } else {
            pendingReportDismissTask?.cancel()
            pendingReportDismissTask = nil
            if variableStates.reportDetailState != nil {
                variableStates.reportDetailState = nil
            }
        }
    }

    @MainActor
    private func performReportDismiss(variableStates: VariableStates) {
        pendingReportDismissTask?.cancel()
        pendingReportDismissTask = nil
        self.applyUpsideComponent(nil, variableStates: variableStates)
        if variableStates.reportDetailState != nil {
            variableStates.reportDetailState = nil
        }
    }

    @MainActor
    /// 長押しを予約する関数。
    /// - Parameters:
    ///   - action: 長押しで起こる動作のタイプ。
    override func reserveLongPressAction(_ action: LongpressActionType, taskStartDuration: Double, variableStates: VariableStates, onStart: @escaping @MainActor () -> Bool = { true }) {
        if tasks.contains(where: {$0.type == action}) {
            return
        }
        let nanoseconds = UInt64(taskStartDuration * 1_000_000_000)
        let task = Task { @MainActor in
            try await Task.sleep(nanoseconds: nanoseconds)
            // 状態の確定と最初の入力の間に別のTaskやtouch-upを挟まない。
            guard !Task.isCancelled, onStart() else {
                return
            }
            action.start.first?.feedback(variableStates: variableStates, extension: AzooKeyKeyboardViewExtension.self)
            self.registerActions(action.start, variableStates: variableStates)
            let repeatStartDate = Date()
            let deletesByWord = variableStates.layoutIdiom == .pad && action.repeat == [.delete(1)]
            // 次に繰り返す時刻。1 回の処理 (入力中の削除は変換をし直す) に時間がかかっても、決まった速さで繰り返す (処理のあとに決まった長さを待つと遅くなる)
            var nextFire = repeatStartDate
            while !Task.isCancelled, !action.repeat.isEmpty {
                let elapsed = Date().timeIntervalSince(repeatStartDate)
                // iPad の純正: 押して約 2.6 秒（繰り返しの始めから約 2.1 秒）からは語の単位で約 0.375 秒おき
                if deletesByWord,
                   elapsed >= Self.wordDeleteStartInterval,
                   let length = self.previousWordLengthForRepeatDelete() {
                    action.repeat.first?.feedback(variableStates: variableStates, extension: AzooKeyKeyboardViewExtension.self)
                    self.registerActions([.delete(length)], variableStates: variableStates)
                    nextFire = Date().addingTimeInterval(0.375)
                    try await Task.sleep(nanoseconds: 0_375_000_000)
                    continue
                }
                action.repeat.first?.feedback(variableStates: variableStates, extension: AzooKeyKeyboardViewExtension.self)
                self.registerActions(action.repeat, variableStates: variableStates)
                nextFire = nextFire.addingTimeInterval(deletesByWord ? Self.deleteRepeatInterval(elapsed: elapsed) : 0.1)
                let wait = nextFire.timeIntervalSinceNow
                if wait > 0 {
                    try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                } else {
                    // 遅れている: 待たずに続ける (遅れを取り戻しすぎないよう、次の時刻は今から数える)
                    nextFire = Date()
                    await Task.yield()
                }
            }
        }
        self.tasks.append((type: action, task: task))
    }

    /// 削除の繰り返しが語の単位に替わるまでの時間（繰り返しの始めから）
    private static let wordDeleteStartInterval: TimeInterval = 2.1

    /// HaniWord: iPad の削除の繰り返しの間隔。押し続けると速くなる (はじめの 1 秒は毎秒 10 字、そのあと毎秒 20 字)。
    /// 純正の実機 (12-05、iPadOS 27.2): 入力中の 12 字のあとに確定済みの字を 8 字ほど、2.0 秒で 20 字ほど消した。
    /// 確定済みの字は 3.5 秒で 41 字ほど (語の単位を含む)。毎秒 10 字のままでは 2.0 秒で 16 字にしかならない
    static func deleteRepeatInterval(elapsed: TimeInterval) -> TimeInterval {
        elapsed < 1.0 ? 0.1 : 0.05
    }

    /// 削除の繰り返しで語の単位で消すときの、カーソルの前の 1 語の字数。
    /// 変換中（未確定の字がある）・選択中・前に字が無いときは nil（1 字ずつ消す）。
    @MainActor private func previousWordLengthForRepeatDelete() -> Int? {
        guard !self.inputManager.isSelected, self.inputManager.getComposingText().isEmpty else {
            return nil
        }
        let left = self.inputManager.getSurroundingText().leftText
        let nsLeft = left as NSString
        guard nsLeft.length > 0 else {
            return nil
        }
        let tokenizer = CFStringTokenizerCreate(
            kCFAllocatorDefault,
            left as CFString,
            CFRange(location: 0, length: nsLeft.length),
            kCFStringTokenizerUnitWordBoundary,
            Locale(identifier: "ja_JP") as CFLocale
        )
        var lastTokenStart: Int?
        while !CFStringTokenizerAdvanceToNextToken(tokenizer).isEmpty {
            let range = CFStringTokenizerGetCurrentTokenRange(tokenizer)
            if range.location != kCFNotFound {
                lastTokenStart = range.location
            }
        }
        guard let lastTokenStart, lastTokenStart < nsLeft.length else {
            return nil
        }
        let length = nsLeft.substring(from: lastTokenStart).count
        return length > 0 ? length : nil
    }

    /// 長押しを終了する関数。継続的な動作、例えば連続的な文字削除を行っていたタイマーを停止する。
    /// - Parameters:
    ///   - action: どの動作を終了するか判定するために用いる。
    override func registerLongPressActionEnd(_ action: LongpressActionType) {
        tasks = tasks.compactMap {task in
            if task.type == action {
                task.task.cancel()
                return nil
            }
            return task
        }
    }

    /// HaniWord: 入力中に入力欄の側で選択 (カーソル) が替わった (文の別の所・下線の字の中を指で叩いた)。純正と同じく、見えている字のまま確定する。
    /// 12-05 の実機 (iPadOS 27.2・メモ): 入力中に叩くと下線の字が画面から消え、textDidChange は来ず、次の打鍵で下線の字が丸ごと入り直していた。
    /// iPadOS 27 では左の文脈に下線の字が入らないので、左が「最後に書く前の左＋下線の字」なら欄が確定済み (中を空にするだけ)、
    /// そうでなければ欄が下線の字を取り消したか持ったまま (見えている字を確定として入れる。下線の字があれば置き換わる)。
    /// 自分の書き込みのすぐあとの知らせ (300ms 未満) は、自分の書き込みの続きの見込みが高いので何もしない
    @MainActor func notifyHostSelectionDidChange(left: String, center: String, right: String, variableStates: VariableStates) {
        let displayedTextManager = self.inputManager.displayedTextManager
        guard !self.inputManager.composingText.isEmpty, !self.inputManager.isSelected, displayedTextManager.hasOwnMarkedText,
              let last = displayedTextManager.lastOwnMarkedWrite else {
            return
        }
        // HaniWord: アプリが欄を空にした (送信) なら、見えている字を確定として入れ直さずに入力を捨てる (HaniWordHostClear)
        if self.inputManager.hostClearedField(at: "selectionDidChange", log: true) {
            HaniWordHostEventLog.note("path=selection host-cleared")
            self.inputManager.discardCompositionAfterHostClear()
            return
        }
        let sinceOwnWrite = displayedTextManager.millisecondsSinceOwnMarkedWrite ?? 0
        let shown = displayedTextManager.shownMarkedText
        HaniWordHostEventLog.note("selectionDidChange composingLen=\(self.inputManager.composingText.convertTarget.count) shownLen=\(shown.count) dLeft=\(left.count - last.state.left.count) dRight=\(right.count - last.state.right.count) center=\(center.count) sinceOwnWriteMs=\(sinceOwnWrite)")
        guard #available(iOS 27.0, *), sinceOwnWrite >= 300 else {
            return
        }
        if left == last.state.left + shown {
            HaniWordHostEventLog.note("path=selection host-committed")
            _ = self.inputManager.enter(shouldModifyDisplayedText: false)
        } else {
            HaniWordHostEventLog.note("path=selection commit-shown")
            let actions = self.inputManager.enter()
            self.registerActions(actions, variableStates: variableStates)
        }
    }

    /// 何かが変化する前に状態の保存を行う関数。
    override func notifySomethingWillChange(left: String, center: String, right: String) {
        let before = ObservedTextState(left: left, center: center, right: right)
        if #available(iOS 27.0, *) {
            if self.textChangeContext.willChange(before: before) {
                self.inputManager.displayedTextManager.discardExpectedEditsReflected(in: before)
            }
        } else {
            // iOS 26以前は、内部編集の途中状態も従来のtempTextDataと同様に保持する。
            self.textChangeContext.willChange(before: before, replacingExpectedEditContext: false)
        }
    }
    // MARK: iOS16以降
    /*
     |はカーソル位置。二つある場合は選択範囲
     ---------------------
     |abc              :nil/nil/abc
     ---------------------
     abc|def           :abc/nil/def
     ---------------------
     abc|def|ghi       :abc/def/ghi
     ---------------------
     abc|              :abc/nil/nil
     ---------------------
     abc|              :abc/nil/nil  // MARK: ここが以前と違う。以前はこの場合afterInputにEmptyが来ていたが、nilになっている。

     ---------------------
     :\n/nil/def
     |def
     ---------------------
     abc|              :abc/nil/nil  // MARK: ここが以前と違う。以前はこの場合afterInputにEmptyが来ていたが、nilになっている。
     def
     ---------------------
     abc
     |def              :abc\n/nil/def  // MARK: ここが以前と違う。以前はこの場合afterInputにEmptyが来ていたが、\nabcになっている。
     ---------------------
     a|bc
     d|ef              :a/bc \n d/ef
     ---------------------
     */

    // MARK: iOS15以前でleft/center/rightとして得られる情報は以下の通り
    /*
     |はカーソル位置。二つある場合は選択範囲
     ---------------------
     |abc              :nil/nil/abc
     ---------------------
     abc|def           :abc/nil/def
     ---------------------
     abc|def|ghi       :abc/def/ghi
     ---------------------
     abc|              :abc/nil/nil
     ---------------------
     abc|              :abc/nil/empty

     ---------------------
     :\n/nil/def
     |def
     ---------------------
     abc|              :abc/nil/empty
     def
     ---------------------
     abc
     |def              :\n/nil/def
     ---------------------
     a|bc
     d|ef              :a/bc \n d/ef
     ---------------------
     */

    /// 何かが変化した後に状態を比較し、どのような変化が起こったのか判断する関数。
    override func notifySomethingDidChange(a_left: String, a_center: String, a_right: String, variableStates: VariableStates) {
        defer {
            variableStates.setSurroundingText(leftSide: a_left, center: a_center, rightSide: a_right)
            // エンターキーの状態の更新
            variableStates.setEnterKeyState(self.inputManager.getEnterKeyState())
            // Replacementの更新
            if !variableStates.tabManager.existentialTab().replacementTarget.isEmpty {
                self.inputManager.updateTextReplacementCandidates(left: a_left, center: a_center, right: a_right, target: variableStates.tabManager.existentialTab().replacementTarget)
            }
        }
        // HaniWord: アプリが欄を空にした (送信) なら、自分の知らせの見分けより先に、確定も書き込みもせずに入力を捨てる (HaniWordHostClear)。
        // iPadOS 27 では下線の字だけの空の欄は送信の前も後も左・中・右が空に見え、自分の知らせと読んで入力を残していた
        if self.inputManager.hostClearedField(at: "textDidChange", log: true) {
            HaniWordHostEventLog.note("path=host-cleared")
            self.inputManager.discardCompositionAfterHostClear()
            self.textChangeContext.reset()
            return
        }
        // 前のデータが保存されていない場合は操作しない
        guard let before = self.textChangeContext.before else {
            debug("notifySomethingDidChange: Could not find a before-change context")
            return
        }
        let (tempLeft, b_center, b_right) = (before.left, before.center, before.right)
        let expectedEditConsumption = self.inputManager.consumeExpectedEdit(
            beforeLeft: tempLeft,
            beforeCenter: b_center,
            beforeRight: b_right,
            afterLeft: a_left,
            afterCenter: a_center,
            afterRight: a_right
        )
        HaniWordFirstKeyLog.note("notifySomethingDidChange expected=\(expectedEditConsumption == .noMatch ? "noMatch" : "matched") composing=\(!self.inputManager.composingText.isEmpty) before=\(HaniWordFirstKeyLog.shape(left: tempLeft, center: b_center, right: b_right)) after=\(HaniWordFirstKeyLog.shape(left: a_left, center: a_center, right: a_right))")
        // HaniWord: 入力中に届いた知らせは、出しているあいだずっと数だけ記録する (どの欄でどの道に入るかの見分け)
        let displayedTextManager = self.inputManager.displayedTextManager
        if !self.inputManager.composingText.isEmpty || displayedTextManager.hasOwnMarkedText {
            HaniWordHostEventLog.note("notify expected=\(expectedEditConsumption == .noMatch ? "noMatch" : "matched") composingLen=\(self.inputManager.composingText.convertTarget.count) ownMarked=\(displayedTextManager.hasOwnMarkedText) dLeft=\(a_left.count - tempLeft.count) dRight=\(a_right.count - b_right.count) before=\(HaniWordFirstKeyLog.shape(left: tempLeft, center: b_center, right: b_right)) after=\(HaniWordFirstKeyLog.shape(left: a_left, center: a_center, right: a_right)) sinceOwnWriteMs=\(displayedTextManager.millisecondsSinceOwnMarkedWrite.map(String.init) ?? "nil")")
        }
        switch expectedEditConsumption {
        case .matched(let hasMoreEdits):
            self.textChangeContext.didConsumeExpectedEdit(
                after: .init(left: a_left, center: a_center, right: a_right),
                hasMoreEdits: hasMoreEdits
            )
            return
        case .noMatch:
            break
        }

        // 終了時に変更前のコンテキストをクリアする
        defer {
            self.textChangeContext.reset()
        }

        // HaniWord: 自分の下線の字の書き込みの知らせ (iPadOS 27 の形。左は下線の字を含まず、前と後が同じ) は、入力を終えずに読み捨てる。
        // 入力中にも知らせを送る欄で、この知らせを「欄の側の変化」と読んで入力を終え、打ち始めの字が確定して残っていた (12-05 の実機の記録からの見立て)
        if displayedTextManager.isEchoOfOwnMarkedText(
            before: ObservedTextState(left: tempLeft, center: b_center, right: b_right),
            after: ObservedTextState(left: a_left, center: a_center, right: a_right)
        ) {
            HaniWordHostEventLog.note("path=own-marked-echo")
            return
        }

        // iOS16以降左側の文字列の設計が変わったので、adjustする
        let a_left = self.inputManager.adjustLeftString(a_left)
        let b_left = self.inputManager.adjustLeftString(tempLeft)

        let hasSomethingChanged = a_left != b_left || a_center != b_center || a_right != b_right
        if hasSomethingChanged {
            dismissReportInterfacesIfNeeded(variableStates: variableStates)
        }
        let a_wholeText = a_left + a_center + a_right
        // ライブ変換を行っていて入力中の場合、まずは確定してから話を進める
        if !self.inputManager.composingText.isEmpty && !self.inputManager.isSelected && (self.inputManager.liveConversionManager.enabled || self.inputManager.modeKActive) && hasSomethingChanged {
            debug("in live conversion, user did change something: \((a_left, a_center, a_right)) \((b_left, b_center, b_right))")
            if a_wholeText.isEmpty {
                debug("it seems that the action is submission. just ignore it.")
                // HaniWord: 送信のすぐあとに清書の字が遅れて届いていると、空の欄にその字だけが残る。入力を終える所で確定してしまう前に消す (HaniWordHostClear)
                let leftover = HaniWordHostClear.isLeftoverAfterHostClear(
                    hasOwnMarkedText: displayedTextManager.hasOwnMarkedText,
                    hasTextNow: displayedTextManager.proxyHasText,
                    millisecondsSinceOwnWrite: displayedTextManager.millisecondsSinceOwnMarkedWrite,
                    hadOtherText: !(b_left + b_center + b_right).isEmpty,
                    left: a_left, center: a_center, right: a_right
                )
                HaniWordHostEventLog.note("path=submission leftover=\(leftover) sinceWrite=\(displayedTextManager.millisecondsSinceOwnMarkedWrite ?? -1)")
                if leftover {
                    displayedTextManager.removeLeftoverMarkedText()
                }
                // 何もしない方が良い
                self.inputManager.stopComposition()
                return
            }
            HaniWordFirstKeyLog.note("host change while composing: end composition (enter without modifying)")
            HaniWordHostEventLog.note("path=A1 end-composition")
            _ = self.inputManager.enter(shouldModifyDisplayedText: false)
        }

        // この場合はユーザによる操作であると考えられる
        debug("user operation happend: \((a_left, a_center, a_right)), \((b_left, b_center, b_right))")

        let b_wholeText = b_left + b_center + b_right
        let isWholeTextChanged = a_wholeText != b_wholeText
        let wasSelected = !b_center.isEmpty
        let isSelected = !a_center.isEmpty

        if isSelected {
            debug("user operation id: 0", a_center)
            // 検索フィールドなどでは再変換を抑制する
            let lengthLimit: Int = switch variableStates.keyboardType {
            case .default, .twitter:
                switch variableStates.returnKeyType {
                case .emergencyCall:
                    0
                case .search, .google, .yahoo, .route:
                    5
                default:
                    100
                }
            case .decimalPad, .URL, .asciiCapableNumberPad, .emailAddress, .phonePad, .namePhonePad, .alphabet, .numbersAndPunctuation, .numberPad, .asciiCapable:
                0
            case .webSearch:
                5
            @unknown default:
                50
            }
            self.inputManager.userSelectedText(text: a_center, lengthLimit: lengthLimit)
            // barStateの更新
            variableStates.barState = .none
            return
        }

        // 全体としてテキストが変化せず、選択範囲が存在している場合→新たに選択した、または選択範囲を変更した
        if !isWholeTextChanged {
            // 全体としてテキストが変化せず、選択範囲が無くなっている場合→選択を解除した
            if wasSelected && !isSelected {
                self.inputManager.userDeselectedText()
                debug("user operation id: 1")
                return
            }

            // 全体としてテキストが変化せず、選択範囲は前後ともになく、左側(右側)の文字列だけが変わっていた場合→カーソルを移動した
            if !wasSelected && !isSelected && b_left != a_left {
                debug("user operation id: 2", b_left, a_left)
                let offset = a_left.count - b_left.count
                let actions = self.inputManager.userMovedCursor(count: offset)
                self.registerActions(actions, variableStates: variableStates)
                // カーソルが動いているのでtextChangedCountを増やす
                variableStates.textChangedCount += 1
                self.inputManager.resetPostCompositionPredictionCandidatesIfNecessary(textChangedCount: variableStates.textChangedCount)
                return
            }

            // MarkedTextを利用する設定では、ホスト側の送信や確定が起きても UITextDocumentProxy からは before/after の差分が見えず、no-op callback としてここに到達することがある。
            // このとき composition が残っているなら、外部要因で入力が閉じられたとみなして stopComposition し、内部状態をホスト側に合わせる。
            @KeyboardSetting(.markedTextSetting) var markedTextSetting
            if markedTextSetting != .disabled, !self.inputManager.composingText.isEmpty {
                debug("user operation id: 2.5")
                HaniWordHostEventLog.note("path=2.5 stop-composition")
                self.inputManager.stopComposition()
                return
            }
            // ただタップしただけ、などの場合ここにくる事がある。
            debug("user operation id: 3")

            return
        }
        // 以降isWholeTextChangedは常にtrue
        // 全体としてテキストが変化しており、前は左は改行コードになっていて選択範囲が存在し、かつ前の選択範囲と後の全体が一致する場合→行全体の選択が解除された
        // 行全体を選択している場合は改行コードが含まれる。

        defer {
            variableStates.textChangedCount += 1
            // 予測変換はテキストが変化したら解除する
            self.inputManager.resetPostCompositionPredictionCandidatesIfNecessary(textChangedCount: variableStates.textChangedCount)
        }

        if b_left == "\n" && b_center == a_wholeText {
            debug("user operation id: 5")
            self.inputManager.userDeselectedText()
            return
        }

        // 全体としてテキストが変化しており、左右の文字列を合わせたものが不変である場合→カットしたのではないか？
        if b_left + b_right == a_left + a_right {
            debug("user operation id: 6")
            self.inputManager.userCutText(text: b_center)
            return
        }

        // 全体としてテキストが変化しており、右側の文字列が不変であった場合→Undoしたと推測できる
        if b_left.hasPrefix(a_left) && b_right == a_right {
            debug("user operation id: 7")
            self.inputManager.stopComposition()
            return
        }

        if b_right == a_right {
            debug("user operation id: 8")
            self.inputManager.stopComposition()
            return
        }

        if a_left == "\n" && b_left.isEmpty && a_right == b_right {
            debug("user operation id: 9")
            self.inputManager.stopComposition()
            return
        }

        // 上記のどれにも引っかからず、なおかつテキスト全体が変更された場合→ユーザがカーソルをジャンプした
        debug("user operation id: 10, \((a_left, a_center, a_right)), \((b_left, b_center, b_right))")
        let actions = self.inputManager.userJumpedCursor()
        self.registerActions(actions, variableStates: variableStates)
    }

    private func hideLearningMemory() {
        // TODO: Provide up-to-date implementation
    }
}
