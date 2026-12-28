//
//  HaniWordSelectionPublishTests.swift
//  HaniWord: 次候補で選択の位置だけが替わったときは、全部のキーなどが見ている状態 (VariableStates) からは知らせない
//

@testable import AzooKeyUtils
import Combine
import Foundation
@testable import KeyboardViews
import XCTest

@MainActor
final class HaniWordSelectionPublishTests: XCTestCase {
    private struct Item: ResultViewItemData {
        var text: String
        var label: ResultViewItemLabelStyle { .text(self.text) }
        var inputable: Bool { true }
        #if DEBUG
        func getDebugInformation() -> String { self.text }
        #endif
    }

    func testOnlySelectionStateIsNotifiedWhileStepping() throws {
        let suite = "HaniWordSelectionPublishTests.\(UUID().uuidString)"
        let states = VariableStates(
            interfaceWidth: 834,
            orientation: .vertical,
            clipboardHistoryManagerConfig: ClipboardHistoryManagerConfig(),
            tabManagerConfig: TabManagerConfig(),
            userDefaults: try XCTUnwrap(UserDefaults(suiteName: suite)),
            layoutIdiom: .pad
        )
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        var whole = 0
        var selections: [Int?] = []
        let wholeObserver = states.objectWillChange.sink { whole += 1 }
        let selectionObserver = states.resultSelection.$selection.dropFirst().sink { selections.append($0) }
        defer {
            wholeObserver.cancel()
            selectionObserver.cancel()
        }

        // 候補の中身が替わったら全体に知らせる
        states.resultModel.setResults(["春", "貼る", "張る", "はる"].map { Item(text: $0) })
        XCTAssertEqual(whole, 1)
        // 選び始めも知らせる (選んでいるかどうかで替わるキーがある)
        states.resultModel.setSelectionRequest(.offset(1))
        XCTAssertEqual(whole, 2)
        XCTAssertEqual(selections, [0])
        // 送っている間は、選択の位置だけを知らせる
        states.resultModel.setSelectionRequest(.offset(1))
        states.resultModel.setSelectionRequest(.offset(1))
        states.resultModel.setSelectionRequest(.offset(-1))
        XCTAssertEqual(whole, 2)
        XCTAssertEqual(selections, [0, 1, 2, 1])
        XCTAssertEqual(states.resultModel.selection, 1)
        // 選ぶのをやめたとき・候補が替わったとき (選択も消える) は、また全体に知らせる
        states.resultModel.setSelectionRequest(nil)
        XCTAssertEqual(whole, 3)
        states.resultModel.setSelectionRequest(.exact(3))
        XCTAssertEqual(whole, 4)
        states.resultModel.setResults([Item(text: "夏")])
        XCTAssertEqual(whole, 5)
        XCTAssertEqual(selections, [0, 1, 2, 1, nil, 3, nil])
        states.resultModel.setPredictionResults([Item(text: "秋")])
        states.resultModel.setSearchResults([Item(text: "冬")])
        states.resultModel.setSupplementaryCandidates([Item(text: "雪")])
        XCTAssertEqual(whole, 8)

        // 改行のキー・前後の字・字の数も、同じ値を書いたときは知らせない
        states.setEnterKeyState(.complete)
        states.setSurroundingText(leftSide: "春の", center: "", rightSide: "山")
        states.textChangedCount = 5
        let before = whole
        states.textChangedCount = 5
        states.setEnterKeyState(.complete)
        states.setSurroundingText(leftSide: "春の", center: "", rightSide: "山")
        XCTAssertEqual(whole, before)
        states.setSurroundingText(leftSide: "春", center: "", rightSide: "山")
        states.textChangedCount = 6
        XCTAssertEqual(whole, before + 2)
    }
}
