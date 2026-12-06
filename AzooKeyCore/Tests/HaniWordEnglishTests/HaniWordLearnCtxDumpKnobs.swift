//
//  HaniWordLearnCtxDumpKnobs.swift
//  HaniWord (作業の枝だけ): 書き出し (HaniWordLearnCtxDumpTests) のつまみ。この枝 (型 5 の直しの前) には型 7 のつまみも打ち直しの並べ直しも無い
//

import KanaKanjiConverterModule

enum HaniWordLearnCtxDumpKnobs {
    static func apply(t7on: Bool) {
        precondition(!t7on, "この枝には型 7 のつまみが無い")
    }

    static func describe() -> String {
        "none"
    }

    static func arrange(_ list: [Candidate], reading: String) -> [Candidate] {
        list
    }
}
