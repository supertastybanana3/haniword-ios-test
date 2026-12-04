//
//  VariableStates+HaniWordShift.swift
//  HaniWord: shift の押した・離した・字を打ったを HaniWordShiftKey に渡し、結果を boolStates (isShifted・isCapsLocked) に書く。
//  大文字にするかは今までどおり boolStates で決める (KeyboardActionManager の .input が大文字にして変換器・英字の打ち分けへ渡す)。
//

import Foundation

public extension VariableStates {
    /// iPad では shift を純正と同じ動き (押した瞬間に入る・2 回押しで固定・押したまま打つとその間だけ大文字) にする
    var usesNativeShiftBehavior: Bool {
        layoutIdiom == .pad
    }

    @MainActor func shiftKeyTouchDown(at time: Date = Date()) {
        self.syncShiftKeyFromBoolStates()
        self.shiftKey.touchDown(at: time)
        self.applyShiftKeyToBoolStates()
    }

    @MainActor func shiftKeyTouchUp(at time: Date = Date()) {
        self.shiftKey.touchUp(at: time)
        self.applyShiftKeyToBoolStates()
    }

    /// 字を打った・削除などをした (今までの「shift を切る」所から呼ぶ)。押したままなら大文字を続け、1 回押しなら戻す
    @MainActor func shiftKeyDidType() {
        self.syncShiftKeyFromBoolStates()
        self.shiftKey.didType()
        self.applyShiftKeyToBoolStates()
    }

    @MainActor private func syncShiftKeyFromBoolStates() {
        let mode: HaniWordShiftKey.Mode = if boolStates.isCapsLocked {
            .locked
        } else if boolStates.isShifted {
            .once
        } else {
            .off
        }
        self.shiftKey.sync(mode: mode)
    }

    @MainActor private func applyShiftKeyToBoolStates() {
        let shifted = self.shiftKey.mode == .once
        let locked = self.shiftKey.mode == .locked
        if boolStates.isShifted != shifted || boolStates.isCapsLocked != locked {
            var states = boolStates
            states.isShifted = shifted
            states.isCapsLocked = locked
            boolStates = states
        }
    }
}
