//
//  HaniWordResultSelectionTests.swift
//  HaniWord: 候補欄を次候補・前候補で順に進むときは、「直」「読」の印の候補を飛ばす (タップでは選べる)
//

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
        var leads = false
        var typoLeads: Bool { self.leads }
        var misreadingNote: String? { self.note }
        #if DEBUG
        func getDebugInformation() -> String { self.text }
        #endif
    }

    /// 1 番目に出した自信の強い直しは、空白の 1 回目で選ばれ、2 回目で打ったとおりの字に進む
    func testStepStartsAtLeadingCorrection() {
        var model = ResultModel()
        model.setResults([Item(text: "直し", typo: true, leads: true), Item(text: "打ったとおり"), Item(text: "別の直し", typo: true), Item(text: "次")])
        model.setSelectionRequest(.offset(1))
        XCTAssertEqual(model.selection, 0)
        model.setSelectionRequest(.offset(1))
        XCTAssertEqual(model.selection, 1)
        model.setSelectionRequest(.offset(1))
        XCTAssertEqual(model.selection, 3)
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
}
