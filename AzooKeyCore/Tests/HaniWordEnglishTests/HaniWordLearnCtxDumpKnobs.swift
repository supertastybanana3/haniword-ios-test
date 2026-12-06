//
//  HaniWordLearnCtxDumpKnobs.swift
//  HaniWord (作業の枝だけ): 書き出し (HaniWordLearnCtxDumpTests) のつまみ。型 7 の案 1 (文頭の下限 −3.5) の切と入、
//  キーボードの setResult と同じ打ち直しの並べ直し (HaniWordLearningLift.promotingExactLearned)
//

import KanaKanjiConverterModule

enum HaniWordLearnCtxDumpKnobs {
    static func apply(t7on: Bool) {
        HaniWordShortInput.headRelax = t7on
        HaniWordShortInput.headFloor = t7on ? -3.5 : -3.0
        HaniWordShortInput.okuriRule = false
        HaniWordShortInput.stemTail = false
        HaniWordShortInput.singleKatakana = false
        HaniWordLoneWord.enabled = false
    }

    static func describe() -> String {
        "headRelax=\(HaniWordShortInput.headRelax) headFloor=\(HaniWordShortInput.headFloor) okuri=\(HaniWordShortInput.okuriRule) stem=\(HaniWordShortInput.stemTail) kata=\(HaniWordShortInput.singleKatakana) lone=\(HaniWordLoneWord.enabled) lift=\(HaniWordLearningLift.enabled)"
    }

    static func arrange(_ list: [Candidate], reading: String) -> [Candidate] {
        HaniWordLearningLift.promotingExactLearned(list, reading: reading)
    }
}
