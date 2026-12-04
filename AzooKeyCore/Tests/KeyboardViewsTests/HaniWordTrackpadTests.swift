//
//  HaniWordTrackpadTests.swift
//  HaniWord: 空白キーの長押しのトラックパッドの計算 (指の動き → 字の数・行の数、上下の行の同じ桁へ動く字の数) を、
//  時刻と座標を差し替えて確かめる。iPad のシミュレーター (KeyboardViewsTests) と Linux (LocalPackages/HaniWordKeyboardLogicLinux) の両方で流す。
//

import Foundation
#if canImport(KeyboardViews)
@testable import KeyboardViews
#else
@testable import HaniWordKeyboardLogic
#endif
import XCTest

final class HaniWordTrackpadTests: XCTestCase {
    private let t0 = Date(timeIntervalSinceReferenceDate: 3_000)

    /// (x, y) へ interval 秒ごとに count 回で動かし、出た字の数・行の数を足し合わせる
    private func drag(
        _ trackpad: inout HaniWordTrackpad,
        from start: (Double, Double),
        by delta: (Double, Double),
        count: Int,
        interval: TimeInterval,
        startTime: TimeInterval = 0
    ) -> HaniWordTrackpad.Step {
        var total = HaniWordTrackpad.Step.zero
        for i in 1...count {
            let x = start.0 + delta.0 * Double(i) / Double(count)
            let y = start.1 + delta.1 * Double(i) / Double(count)
            let step = trackpad.move(x: x, y: y, time: t0.addingTimeInterval(startTime + interval * Double(i)))
            total.columns += step.columns
            total.lines += step.lines
        }
        return total
    }

    func testGain() {
        XCTAssertEqual(HaniWordTrackpad.gain(speed: 0), 1)
        XCTAssertEqual(HaniWordTrackpad.gain(speed: HaniWordTrackpad.slowSpeed), 1)
        XCTAssertEqual(HaniWordTrackpad.gain(speed: (HaniWordTrackpad.slowSpeed + HaniWordTrackpad.fastSpeed) / 2), 2, accuracy: 1e-9)
        XCTAssertEqual(HaniWordTrackpad.gain(speed: 5_000), HaniWordTrackpad.maxGain)
    }

    /// ゆっくり左へ 150pt (毎秒 60pt) は 30pt ごとに 1 字で 5 字 (純正の実機 12-05: ゆっくり左へ 300px で 5 字ほど)。行は動かない
    func testSlowHorizontalDragMovesOneCharacterPerStep() {
        var trackpad = HaniWordTrackpad()
        trackpad.begin(x: 300, y: 50, time: t0)
        let total = drag(&trackpad, from: (300, 50), by: (-150, 0), count: 50, interval: 0.05)
        XCTAssertEqual(total, .init(columns: -5, lines: 0))
    }

    /// 速く左へ 300pt (毎秒 1500pt) は 3 倍に加速して 30 字 (入力欄の側では行の頭で止まる)
    func testFastDragAccelerates() {
        var trackpad = HaniWordTrackpad()
        trackpad.begin(x: 500, y: 50, time: t0)
        let total = drag(&trackpad, from: (500, 50), by: (-300, 0), count: 10, interval: 0.02)
        XCTAssertEqual(total, .init(columns: -30, lines: 0))
    }

    /// 同じ道のりでも、速いほうが遠くへ動く (加速)
    func testFasterGoesFartherForSameDistance() {
        var slow = HaniWordTrackpad()
        slow.begin(x: 0, y: 0, time: t0)
        let slowTotal = drag(&slow, from: (0, 0), by: (180, 0), count: 30, interval: 0.05)
        var fast = HaniWordTrackpad()
        fast.begin(x: 0, y: 0, time: t0)
        let fastTotal = drag(&fast, from: (0, 0), by: (180, 0), count: 6, interval: 0.02)
        XCTAssertGreaterThan(fastTotal.columns, slowTotal.columns)
    }

    /// 横に滑らせる間の少しの縦の揺れでは行が替わらない
    func testHorizontalDragWithDriftKeepsLine() {
        var trackpad = HaniWordTrackpad()
        trackpad.begin(x: 0, y: 100, time: t0)
        let total = drag(&trackpad, from: (0, 100), by: (300, 40), count: 30, interval: 0.1)
        XCTAssertEqual(total.lines, 0)
        XCTAssertEqual(total.columns, 10)
    }

    /// ゆっくり下へ 72pt は 3 行。上へ戻すと 3 行戻る
    func testVerticalDragMovesLines() {
        var trackpad = HaniWordTrackpad()
        trackpad.begin(x: 0, y: 0, time: t0)
        XCTAssertEqual(drag(&trackpad, from: (0, 0), by: (0, 72), count: 12, interval: 0.1), .init(columns: 0, lines: 3))
        XCTAssertEqual(drag(&trackpad, from: (0, 72), by: (0, -72), count: 12, interval: 0.1, startTime: 1.2), .init(columns: 0, lines: -3))
    }

    /// 行ったり来たりの端数は持ち越され、戻せば 0 に戻る
    func testBackAndForthCancels() {
        var trackpad = HaniWordTrackpad()
        trackpad.begin(x: 0, y: 0, time: t0)
        let forward = drag(&trackpad, from: (0, 0), by: (5, 0), count: 1, interval: 0.1)
        let back = drag(&trackpad, from: (5, 0), by: (-5, 0), count: 1, interval: 0.1, startTime: 0.1)
        XCTAssertEqual(forward.columns + back.columns, 0)
    }

    // MARK: - 文脈の中の動き

    func testColumnAndCharacterMovesWithUTF16() {
        var context = HaniWordCursorContext(before: "abc\nde", after: "🐱x\r\ny")
        XCTAssertEqual(context.column, 2)
        XCTAssertEqual(HaniWordCursorContext(before: "xyz", after: "").column, 3)
        let emoji = context.moveCharacters(1)
        XCTAssertEqual(emoji.characters, 1)
        XCTAssertEqual(emoji.utf16, 2)
        context.moveCharacters(1)
        // \r\n は 1 字、UTF-16 では 2 つ
        let crlf = context.moveCharacters(1)
        XCTAssertEqual(crlf.utf16, 2)
        XCTAssertEqual(context.column, 0)
        let back = context.moveCharacters(-3)
        XCTAssertEqual(back.characters, -3)
        XCTAssertEqual(back.utf16, -5)
        XCTAssertEqual(context.before, "abc\nde")
    }

    /// 上の行の同じ桁へ。2 行上へも
    func testLineUpKeepsColumn() {
        let context = HaniWordCursorContext(before: "hello\nworld\nab", after: "c")
        XCTAssertEqual(context.lineMove(lines: -1, goalColumn: 2).characters, -6)
        let two = context.lineMove(lines: -2, goalColumn: 2)
        XCTAssertEqual(two.characters, -12)
        XCTAssertEqual(two.lines, -2)
        var moved = context
        moved.moveCharacters(two.characters)
        XCTAssertEqual(moved.before, "he")
    }

    /// 上の行が短ければその行の終わりへ
    func testLineUpToShorterLine() {
        var context = HaniWordCursorContext(before: "ab\nlongline", after: "")
        let move = context.lineMove(lines: -1, goalColumn: 8)
        XCTAssertEqual(move.characters, -9)
        context.moveCharacters(move.characters)
        XCTAssertEqual(context.before, "ab")
        XCTAssertEqual(context.after, "\nlongline")
    }

    /// 下の行の同じ桁へ。見えている範囲に改行が足りなければ、行ける所で止まる
    func testLineDownAndVisibleEdge() {
        var context = HaniWordCursorContext(before: "ab", after: "c\nxy\nzzzz")
        let move = context.lineMove(lines: 1, goalColumn: 2)
        XCTAssertEqual(move.characters, 4)
        context.moveCharacters(move.characters)
        XCTAssertEqual(context.before, "abc\nxy")
        let far = context.lineMove(lines: 5, goalColumn: 2)
        XCTAssertEqual(far.lines, 1)
        XCTAssertEqual(far.characters, 3)
    }

    /// 1 行の欄 (Safari の欄・メッセージなど、改行が無い) では上下に動かない
    func testSingleLineFieldHasNoLineMoves() {
        let context = HaniWordCursorContext(before: "hello", after: " world")
        XCTAssertEqual(context.lineMove(lines: -1, goalColumn: 5).lines, 0)
        XCTAssertEqual(context.lineMove(lines: 1, goalColumn: 5).lines, 0)
        XCTAssertEqual(HaniWordCursorContext(before: "", after: "").lineMove(lines: -1, goalColumn: 0).lines, 0)
    }

    // MARK: - 1 回のトラックパッドの間の見積もり

    /// 文脈がまだ前の位置のまま (adjustTextPosition の直後) でも、二重に動かさない
    func testStaleContextDoesNotMoveTwice() {
        var cursor = HaniWordTrackpadCursor()
        let before = "line1\nline2"
        XCTAssertEqual(cursor.step(columns: 0, lines: -1, readBefore: before, readAfter: ""), -6)
        // 文脈はまだ前の位置: こちらの見積もりでは 1 行目にいるので、さらに上へは動かない
        XCTAssertEqual(cursor.step(columns: 0, lines: -1, readBefore: before, readAfter: ""), 0)
        // 下へは 2 行目の同じ桁へ戻る
        XCTAssertEqual(cursor.step(columns: 0, lines: 1, readBefore: before, readAfter: ""), 6)
    }

    /// 新しい位置の文脈が来たら、それを使う (見える範囲が広がる)
    func testFreshContextIsAdopted() {
        var cursor = HaniWordTrackpadCursor()
        XCTAssertEqual(cursor.step(columns: -2, lines: 0, readBefore: "line1\nline2", readAfter: ""), -2)
        // 入力欄が新しい位置の文脈を返し、上の行がもう 1 つ見えるようになった
        XCTAssertEqual(cursor.step(columns: 0, lines: -2, readBefore: "line0\nline1\nlin", readAfter: "e2"), -12)
    }

    /// 短い行を通っても、上下に続けて動かす間は元の桁に戻る
    func testGoalColumnIsKeptAcrossShortLine() {
        var cursor = HaniWordTrackpadCursor()
        let before = "abcdef\nab\nabcdef"
        XCTAssertEqual(cursor.step(columns: 0, lines: -1, readBefore: before, readAfter: ""), -7)
        XCTAssertEqual(cursor.step(columns: 0, lines: -1, readBefore: before, readAfter: ""), -3)
        // 左右に動かすと桁は今の位置に替わる
        XCTAssertEqual(cursor.step(columns: -2, lines: 0, readBefore: before, readAfter: ""), -2)
        // 4 桁目から下の短い行 (ab) へは、その行の終わりまで: ef・改行・ab の 5 字
        XCTAssertEqual(cursor.step(columns: 0, lines: 1, readBefore: before, readAfter: ""), 5)
    }

    /// 左右は行の頭・終わりで止める (速く動かしても行をまたがない。純正の実機 12-05: 左へ 600px でも行の頭で止まった)
    func testHorizontalStopsAtLineEdges() {
        var cursor = HaniWordTrackpadCursor()
        let before = "またまた\nはひふへほ"
        XCTAssertEqual(cursor.step(columns: -30, lines: 0, readBefore: before, readAfter: ""), -5)
        // 行の頭からさらに左へは動かない
        XCTAssertEqual(cursor.step(columns: -3, lines: 0, readBefore: "またまた\n", readAfter: "はひふへほ"), 0)
        // 右へは行の終わりまで (次の行へは行かない)
        var right = HaniWordTrackpadCursor()
        XCTAssertEqual(right.step(columns: 20, lines: 0, readBefore: "あい", readAfter: "うえお\nかき"), 3)
        // 上下は今までどおり行をまたぐ
        XCTAssertEqual(right.step(columns: 0, lines: 1, readBefore: "あいうえお", readAfter: "\nかき"), 3)
    }

    /// 見えている範囲に改行が無いときは、見えている範囲の端まで (新しい文脈が来たら続ける)
    func testHorizontalStopsAtVisibleEdge() {
        var cursor = HaniWordTrackpadCursor()
        XCTAssertEqual(cursor.step(columns: -5, lines: 0, readBefore: "abc", readAfter: ""), -3)
        // 入力欄が新しい位置の文脈を返した (左にまだ字が見える)
        XCTAssertEqual(cursor.step(columns: -2, lines: 0, readBefore: "xy", readAfter: "abc"), -2)
    }

    /// 1 行の欄では、上下の指の動きは何もせず、左右だけ動く
    func testSingleLineFieldCursor() {
        var cursor = HaniWordTrackpadCursor()
        XCTAssertEqual(cursor.step(columns: 0, lines: -1, readBefore: "hello", readAfter: " world"), 0)
        XCTAssertEqual(cursor.step(columns: 0, lines: 2, readBefore: "hello", readAfter: " world"), 0)
        XCTAssertEqual(cursor.step(columns: 3, lines: 0, readBefore: "hello", readAfter: " world"), 3)
    }
}
