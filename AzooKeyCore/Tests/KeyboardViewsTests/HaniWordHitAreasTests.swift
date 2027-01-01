//
//  HaniWordHitAreasTests.swift
//  HaniWord: 押す位置のくせの分だけ、字のキーの押せる範囲の境目をずらす量を、平均のずれを差し替えて確かめる。
//  iPad のシミュレーター (KeyboardViewsTests) と Linux (LocalPackages/HaniWordKeyboardLogicLinux) の両方で流す。
//

import Foundation
#if canImport(KeyboardViews)
@testable import KeyboardViews
#else
@testable import HaniWordKeyboardLogic
#endif
import XCTest

final class HaniWordHitAreasTests: XCTestCase {
    private let letters = HaniWordHitAreas.rows.flatMap(\.letters)

    private func bias(_ value: (Character) -> CGPoint) -> [Character: CGPoint] {
        Dictionary(uniqueKeysWithValues: self.letters.map { ($0, value($0)) })
    }

    private func edges(_ areas: HaniWordHitAreas, _ letter: Character) throws -> HaniWordHitAreas.Edges {
        for (r, row) in HaniWordHitAreas.rows.enumerated() {
            if let i = row.letters.firstIndex(of: letter) {
                return try XCTUnwrap(areas.edges(column: row.start + 2 * Double(i), row: Double(r), width: 2))
            }
        }
        throw XCTSkip("字のキーでない")
    }

    /// 候補の列の下の余白をいつも使うのは、1 段目の右端の削除キーだけ
    func testDeleteKeyPosition() {
        XCTAssertTrue(HaniWordHitAreas.isDeleteKey(column: 22.5, row: 0, width: 2.5))
        XCTAssertFalse(HaniWordHitAreas.isDeleteKey(column: 20.5, row: 0, width: 2))
        XCTAssertFalse(HaniWordHitAreas.isDeleteKey(column: 22.5, row: 1, width: 2.5))
        XCTAssertFalse(HaniWordHitAreas.isDeleteKey(column: 22.5, row: 0, width: 2))
    }

    /// くせが無ければ動かさない。打鍵の足りないキーが 1 つでもあれば使わない
    func testNoBiasAndMissingKey() throws {
        let areas = try XCTUnwrap(HaniWordHitAreas(bias: self.bias { _ in .zero }))
        for letter in self.letters {
            XCTAssertEqual(try self.edges(areas, letter), HaniWordHitAreas.Edges())
        }
        var missing = self.bias { _ in CGPoint(x: 0.1, y: 0.1) }
        missing["g"] = nil
        XCTAssertNil(HaniWordHitAreas(bias: missing))
        XCTAssertNil(HaniWordHitAreas(bias: self.bias { _ in CGPoint(x: Double.nan, y: 0) }))
    }

    /// 境目は隣りあう 2 つのキーで同じだけ動く (空き・重なりができない)。段の外側の辺と、下の段の下は動かさない。上の段の上は上へだけ動く。上限を越えない
    func testSharedEdges() throws {
        var generator = SystemRandomNumberGenerator()
        for _ in 0 ..< 50 {
            let areas = try XCTUnwrap(HaniWordHitAreas(bias: self.bias { _ in
                CGPoint(x: Double.random(in: -0.8 ... 0.8, using: &generator), y: Double.random(in: -0.8 ... 0.8, using: &generator))
            }))
            for (r, row) in HaniWordHitAreas.rows.enumerated() {
                let all = try row.letters.map { try self.edges(areas, $0) }
                for (a, b) in zip(all, all.dropFirst()) {
                    XCTAssertEqual(a.right, b.left)
                }
                XCTAssertEqual(all.first?.left, 0)
                XCTAssertEqual(all.last?.right, 0)
                XCTAssertEqual(Set(all.map(\.top)).count, 1)
                XCTAssertEqual(Set(all.map(\.bottom)).count, 1)
                if r == 0 {
                    XCTAssertLessThanOrEqual(all[0].top, 0)
                } else {
                    XCTAssertEqual(all[0].top, try self.edges(areas, HaniWordHitAreas.rows[r - 1].letters[0]).bottom)
                }
                if r == HaniWordHitAreas.rows.count - 1 {
                    XCTAssertEqual(all[0].bottom, 0)
                }
                for e in all {
                    XCTAssertLessThanOrEqual([e.left, e.right, e.top, e.bottom].map(\.magnitude).max() ?? 1, HaniWordHitAreas.limit)
                }
            }
        }
    }

    /// 1 段目の上 (候補の列との境目): 上寄りに押す人だけ、くせの分だけ上へ。下寄りの人のキーは狭めない
    func testTopRowRaisesTowardCandidateBar() throws {
        func top(_ dy: Double) throws -> Double {
            let areas = try XCTUnwrap(HaniWordHitAreas(bias: self.bias { "qwertyuiop".contains($0) ? CGPoint(x: 0, y: dy) : .zero }))
            return try self.edges(areas, "t").top
        }
        XCTAssertEqual(try top(-0.1), -0.1, accuracy: 1e-9)
        XCTAssertEqual(try top(-0.6), -HaniWordHitAreas.limit, accuracy: 1e-9)
        XCTAssertEqual(try top(0), 0)
        XCTAssertEqual(try top(0.3), 0)
    }

    /// 字のキーの場所でない所 (特殊キー・空白・幅の違うキー) は動かさない
    func testOnlyLetterPositions() throws {
        let areas = try XCTUnwrap(HaniWordHitAreas(bias: self.bias { _ in CGPoint(x: 0.1, y: 0.1) }))
        XCTAssertNotNil(areas.edges(column: 2.5, row: 0, width: 2))
        XCTAssertNil(areas.edges(column: 0, row: 0, width: 2.5))
        XCTAssertNil(areas.edges(column: 22.5, row: 0, width: 2))
        XCTAssertNil(areas.edges(column: 3.0, row: 0, width: 2))
        XCTAssertNil(areas.edges(column: 2.5, row: 3, width: 2))
        XCTAssertNil(areas.edges(column: 2.5, row: -1, width: 2))
    }

    /// 押せる範囲の辺の動かし方 (pt)
    func testMovedRect() {
        let moved = HaniWordHitAreas.moved(CGRect(x: -5, y: -4.5, width: 66, height: 64.5), by: .init(left: 0.1, right: 0.2, top: -0.1, bottom: 0), keySize: CGSize(width: 56, height: 55))
        XCTAssertEqual(moved.minX, 0.6, accuracy: 1e-9)
        XCTAssertEqual(moved.maxX, 72.2, accuracy: 1e-9)
        XCTAssertEqual(moved.minY, -10, accuracy: 1e-9)
        XCTAssertEqual(moved.maxY, 60, accuracy: 1e-9)
    }

    /// 右へずれて打つ人の、隣のキーに入る割合が減る。境目を動かしたあとの打鍵を覚え直しても、動かす量は上限へ走らずに落ち着く
    func testMissesDropAndTheShiftSettles() throws {
        // 横 1 段だけの計算: キーの間隔 1.178・ばらつき 0.30 (キーの幅の単位) の正規分布を 0.002 きざみで足す
        let pitch = 1.178
        let sigma = 0.30
        func run(offset: Double) -> (before: Double, after: Double, shift: Double) {
            var shift = 0.0
            var misses: [Double] = []
            for _ in 0 ..< 30 {
                var inside = 0.0, total = 0.0, sum = 0.0
                for step in -1000 ... 1000 {
                    let x = offset + Double(step) * 0.002
                    let weight = exp(-pow((x - offset) / sigma, 2) / 2)
                    total += weight
                    if x > -pitch / 2 + shift, x <= pitch / 2 + shift {
                        inside += weight
                        sum += weight * x
                    }
                }
                misses.append(1 - inside / total)
                let mean = sum / inside
                let areas = HaniWordHitAreas(bias: self.bias { _ in CGPoint(x: mean, y: 0) })
                shift = areas?.edges(column: 4.5, row: 0, width: 2)?.left ?? 0
            }
            return (misses[0], misses[29], shift)
        }
        let small = run(offset: 0.12)
        XCTAssertLessThan(small.after, small.before * 0.8)
        XCTAssertEqual(small.shift, 0.12, accuracy: 0.03)
        let large = run(offset: 0.25)
        XCTAssertLessThan(large.after, large.before * 0.6)
        XCTAssertEqual(large.shift, HaniWordHitAreas.limit, accuracy: 0.03)
        let none = run(offset: 0)
        XCTAssertEqual(none.shift, 0, accuracy: 1e-6)
        XCTAssertEqual(none.after, none.before, accuracy: 1e-6)
        print("隣に入る割合 (前 → 後, 動かした量):", small, large, none)
    }
}
