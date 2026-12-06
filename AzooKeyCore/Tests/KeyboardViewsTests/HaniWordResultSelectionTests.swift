//
//  HaniWordResultSelectionTests.swift
//  HaniWord: 候補欄を次候補・前候補で順に進むときは、「直」「読」の印の候補を飛ばす (タップでは選べる)
//

import CustardKit
import Foundation
@testable import KeyboardViews
import XCTest

final class HaniWordResultSelectionTests: XCTestCase {
    private struct Item: ResultViewItemData {
        var text: String
        var typo = false
        var note: String?
        var label: ResultViewItemLabelStyle { .text(self.text) }
        var inputable: Bool { true }
        var typoMark: Bool { self.typo }
        var misreadingNote: String? { self.note }
        #if DEBUG
        func getDebugInformation() -> String { self.text }
        #endif
    }

    func testStepSkipsMarkedCandidates() {
        var model = ResultModel()
        model.setResults([Item(text: "一"), Item(text: "二", typo: true), Item(text: "三"), Item(text: "四", note: "もしかして"), Item(text: "五")])
        model.setSelectionRequest(.offset(1))
        XCTAssertEqual(model.selection, 0)
        model.setSelectionRequest(.offset(1))
        XCTAssertEqual(model.selection, 2)
        model.setSelectionRequest(.offset(1))
        XCTAssertEqual(model.selection, 4)
        // 端では進まない
        model.setSelectionRequest(.offset(1))
        XCTAssertEqual(model.selection, 4)
        model.setSelectionRequest(.offset(-1))
        XCTAssertEqual(model.selection, 2)
        model.setSelectionRequest(.offset(-1))
        XCTAssertEqual(model.selection, 0)
        // タップ (位置を指す) では選べる
        model.setSelectionRequest(.exact(1))
        XCTAssertEqual(model.selection, 1)
        model.setSelectionRequest(.offset(1))
        XCTAssertEqual(model.selection, 2)
        // 後ろが印の候補だけなら、今の所に留まる
        var tail = ResultModel()
        tail.setResults([Item(text: "一"), Item(text: "二", typo: true)])
        tail.setSelectionRequest(.offset(1))
        tail.setSelectionRequest(.offset(1))
        XCTAssertEqual(tail.selection, 0)
    }

    /// 番号つきで入れた候補だけに番号が付き、番号を渡さずに入れ替えると消える
    func testNumberLabelsFollowTheResults() {
        var model = ResultModel()
        model.setResults(
            [Item(text: "一"), Item(text: "二"), Item(text: "三")],
            numberLabels: [0: ResultNumberLabel(number: 1), 2: ResultNumberLabel(number: 6, dimmed: true), 5: ResultNumberLabel(number: 3)]
        )
        XCTAssertEqual(model.numberLabels, [0: ResultNumberLabel(number: 1), 2: ResultNumberLabel(number: 6, dimmed: true)], "候補の無い位置の番号は持たない")
        model.setPredictionResults([Item(text: "四")])
        XCTAssertEqual(model.numberLabels.count, 2, "変換の候補が残っている間は番号も残す")
        model.setResults([Item(text: "五")])
        XCTAssertTrue(model.numberLabels.isEmpty)
    }

    /// 番号のキーの印は 1〜9 だけで、ふつうの数字は印にならない
    func testNumberKeyMark() {
        for number in 1...9 {
            XCTAssertEqual(HaniWordModeKKey.number(of: HaniWordModeKKey.numberText(number)), number)
        }
        XCTAssertNil(HaniWordModeKKey.number(of: "3"))
        XCTAssertNil(HaniWordModeKKey.number(of: HaniWordModeKKey.text))
        XCTAssertNil(HaniWordModeKKey.number(of: HaniWordModeKKey.numberText(0)))
    }

    /// 切り替えた入力の道の配列 (縦・横) だけ、1 段目の下へのスライドの 1〜9 が番号のキーの印になる (0 と、ふつうの配列はそのままの数字)
    func testNumberKeysOnlyInTheAlternateLayout() {
        func slideInputs(_ custard: Custard) -> Set<String> {
            var inputs: Set<String> = []
            for key in custard.interface.keys.values {
                guard case let .custom(custom) = key else {
                    continue
                }
                for variation in custom.variations where variation.type == .flickVariation(.bottom) {
                    for case let .input(text) in variation.key.press_actions {
                        inputs.insert(text)
                    }
                }
            }
            return inputs
        }
        let marks = Set((1...9).map(HaniWordModeKKey.numberText))
        for custard in [Custard.qwertyJapanesePadModeK, Custard.qwertyJapanesePadLandscapeModeK] {
            let inputs = slideInputs(custard)
            XCTAssertTrue(marks.isSubset(of: inputs))
            XCTAssertTrue(inputs.contains("0"))
            XCTAssertTrue(inputs.isDisjoint(with: (1...9).map(String.init)))
        }
        for custard in [Custard.qwertyJapanesePad, Custard.qwertyJapanesePadLandscape] {
            let inputs = slideInputs(custard)
            XCTAssertTrue(inputs.isDisjoint(with: marks))
            XCTAssertTrue(Set((0...9).map(String.init)).isSubset(of: inputs))
        }
    }
}
