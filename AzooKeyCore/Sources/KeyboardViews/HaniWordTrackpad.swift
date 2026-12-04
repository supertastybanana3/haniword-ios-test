//
//  HaniWordTrackpad.swift
//  HaniWord: 空白キーの長押しのトラックパッド (iPad)。指の動きをカーソルの動き (字の数・行の数) に直す計算と、
//  入力欄の文脈 (documentContextBeforeInput／AfterInput) から上下の行の同じ桁へ動く字の数を出す計算。
//
//  他社のキーボードがカーソルを動かす口は adjustTextPosition (字の数で左右) だけなので、上下は改行で区切った行だけを行として扱う
//  (画面の幅での折り返しは字の数では分からない。その上下は今までどおり左右の動きで)。
//  時刻と座標は呼ぶ側が渡す (試験で差し替えられるように)。Foundation だけに頼る (Linux でも試す)。
//

import Foundation

/// 指の動き → カーソルの動き (字の数・行の数)
public struct HaniWordTrackpad: Sendable {
    public struct Step: Sendable, Equatable {
        public var columns: Int
        public var lines: Int

        public init(columns: Int, lines: Int) {
            self.columns = columns
            self.lines = lines
        }

        public static let zero = Step(columns: 0, lines: 0)

        public var isZero: Bool {
            columns == 0 && lines == 0
        }
    }

    /// 押してからトラックパッドに入るまで。純正の実測 (2026-12-03 の録画、遅れを引いて約 0.44 秒)
    public static let activationDelay: TimeInterval = 0.45
    /// ゆっくり動かしたときの 1 字あたりの指の動き (pt)。純正の実機 (12-05、iPadOS 27.2) でゆっくり左へ 150pt で 5 字ほど (行の頭で止まった) なので 30pt
    public static let pointsPerCharacter: Double = 30
    /// 1 行あたりの指の動き (pt)。本文の行の高さくらい (推)
    public static let pointsPerLine: Double = 24
    /// これより遅いと加速しない (pt/秒)
    public static let slowSpeed: Double = 150
    /// これより速いと加速がいちばん大きい (pt/秒)
    public static let fastSpeed: Double = 900
    /// いちばん大きい加速 (字の数の倍)
    public static let maxGain: Double = 3
    /// 行の動きの加速の上限 (行は大きく飛ぶと迷うので小さく)
    public static let maxLineGain: Double = 1.5
    /// 横に動かしている間の縦の揺れは、この割合だけ行の動きに数える (横に滑らせただけで行が替わらないように)
    public static let verticalDampingWhileHorizontal: Double = 0.25

    private var lastX = 0.0
    private var lastY = 0.0
    private var lastTime: Date?
    private var restX = 0.0
    private var restY = 0.0
    private var speed = 0.0

    public init() {}

    /// 速さ (pt/秒) に応じた加速の倍率
    public static func gain(speed: Double) -> Double {
        let t: Double = Swift.min(Swift.max((speed - slowSpeed) / (fastSpeed - slowSpeed), 0), 1)
        return 1 + (maxGain - 1) * t
    }

    /// トラックパッドに入ったときの指の位置
    public mutating func begin(x: Double, y: Double, time: Date) {
        lastX = x
        lastY = y
        lastTime = time
        restX = 0
        restY = 0
        speed = 0
    }

    /// 指が動いた。動かす字の数 (右が正) と行の数 (下が正) を返す。端数は次へ持ち越す
    public mutating func move(x: Double, y: Double, time: Date) -> Step {
        guard let lastTime else {
            begin(x: x, y: y, time: time)
            return .zero
        }
        let dx = x - lastX
        let dy = y - lastY
        let dt: Double = Swift.max(time.timeIntervalSince(lastTime), 1.0 / 240)
        let instant = (dx * dx + dy * dy).squareRoot() / dt
        speed = speed == 0 ? instant : speed * 0.5 + instant * 0.5
        lastX = x
        lastY = y
        self.lastTime = time

        let gain = Self.gain(speed: speed)
        restX += dx * gain / Self.pointsPerCharacter
        let mostlyVertical: Bool = dy.magnitude >= dx.magnitude * 0.5
        let verticalShare: Double = mostlyVertical ? 1.0 : Self.verticalDampingWhileHorizontal
        let lineGain: Double = Swift.min(gain, Self.maxLineGain)
        restY += dy * verticalShare * lineGain / Self.pointsPerLine

        let columns = Self.whole(restX)
        restX -= Double(columns)
        let lines = Self.whole(restY)
        restY -= Double(lines)
        return Step(columns: columns, lines: lines)
    }

    /// 整数の部分 (0 の向きへ切る)。0.9999999 のような計算の誤差は 1 に数える
    private static func whole(_ value: Double) -> Int {
        let epsilon = 1e-9
        return Int((value + (value >= 0 ? epsilon : -epsilon)).rounded(.towardZero))
    }
}

/// カーソルの前後の見えている字 (documentContextBeforeInput／AfterInput) と、その中での動き
public struct HaniWordCursorContext: Sendable, Equatable {
    public private(set) var before: String
    public private(set) var after: String

    public init(before: String, after: String) {
        self.before = before
        self.after = after
    }

    /// 行の終わり (次の改行、無ければ見えている範囲の終わり) までの字の数
    public var charactersToLineEnd: Int {
        if let newline = after.firstIndex(where: \.isNewline) {
            return after.distance(from: after.startIndex, to: newline)
        }
        return after.count
    }

    /// 今の桁 (直前の改行から、見えている範囲の頭までのどちらか近いほうからの字の数)
    public var column: Int {
        if let newline = before.lastIndex(where: \.isNewline) {
            return before.distance(from: before.index(after: newline), to: before.endIndex)
        }
        return before.count
    }

    /// n 字動かす (右が正)。見えている範囲の端で止める。動いた字の数と、adjustTextPosition に渡す UTF-16 の数を返す
    @discardableResult
    public mutating func moveCharacters(_ n: Int) -> (characters: Int, utf16: Int) {
        if n > 0 {
            let moved = String(after.prefix(n))
            after.removeFirst(moved.count)
            before += moved
            return (moved.count, moved.utf16.count)
        } else if n < 0 {
            let moved = String(before.suffix(-n))
            before.removeLast(moved.count)
            after = moved + after
            return (-moved.count, -moved.utf16.count)
        }
        return (0, 0)
    }

    /// lines 行だけ上 (負) か下 (正) の、goalColumn 桁 (行が短ければ行の終わり) へ動く字の数。
    /// 見えている範囲に改行が無ければそこで止まる。動ける行の数も返す
    public func lineMove(lines: Int, goalColumn: Int) -> (characters: Int, lines: Int) {
        var context = self
        var characters = 0
        var moved = 0
        while moved != lines {
            let step: Int?
            if lines < 0 {
                step = context.oneLineUp(goalColumn: goalColumn)
            } else {
                step = context.oneLineDown(goalColumn: goalColumn)
            }
            guard let step else {
                break
            }
            context.moveCharacters(step)
            characters += step
            moved += lines < 0 ? -1 : 1
        }
        return (characters, moved)
    }

    private func oneLineUp(goalColumn: Int) -> Int? {
        guard let newline = before.lastIndex(where: \.isNewline) else {
            return nil
        }
        let currentColumn = before.distance(from: before.index(after: newline), to: before.endIndex)
        let head = before[..<newline]
        let previousStart = head.lastIndex(where: \.isNewline).map { head.index(after: $0) } ?? head.startIndex
        let previousLength = head.distance(from: previousStart, to: head.endIndex)
        let target = min(goalColumn, previousLength)
        return -(currentColumn + 1 + (previousLength - target))
    }

    private func oneLineDown(goalColumn: Int) -> Int? {
        guard let newline = after.firstIndex(where: \.isNewline) else {
            return nil
        }
        let rest = after.distance(from: after.startIndex, to: newline)
        let tail = after[after.index(after: newline)...]
        let nextEnd = tail.firstIndex(where: \.isNewline) ?? tail.endIndex
        let nextLength = tail.distance(from: tail.startIndex, to: nextEnd)
        return rest + 1 + min(goalColumn, nextLength)
    }
}

/// 1 回のトラックパッドの間の、カーソルの位置の見積もり。
/// adjustTextPosition のあと、入力欄の文脈が新しい位置に替わるのは少し遅れる。読んだ文脈がこちらの見積もりの位置と合うときだけ
/// 読んだ文脈を使い (見える範囲が広がる)、合わないときは (まだ前の位置の文脈) こちらで動かした文脈を使う。
public struct HaniWordTrackpadCursor: Sendable {
    private var context: HaniWordCursorContext?
    /// 見えている範囲を越えて動かしたあと、まだ新しい文脈が来ていないときの、そのとき読んだ文脈
    private var staleRead: HaniWordCursorContext?
    /// 上下に続けて動かす間の桁 (短い行を通っても元の桁に戻る)
    private var goalColumn: Int?

    /// 文脈が合うかを見る、カーソルの前後の字の数
    static let alignmentLength = 16

    public init() {}

    public mutating func reset() {
        context = nil
        staleRead = nil
        goalColumn = nil
    }

    /// 1 回の指の動き。読んだ文脈を渡し、adjustTextPosition に渡す UTF-16 の数を返す (0 なら動かさない)
    public mutating func step(columns: Int, lines: Int, readBefore: String, readAfter: String) -> Int {
        self.sync(HaniWordCursorContext(before: readBefore, after: readAfter))
        var utf16 = 0
        if lines != 0, var context {
            let goal = goalColumn ?? context.column
            let move = context.lineMove(lines: lines, goalColumn: goal)
            if move.lines != 0 {
                goalColumn = goal
                utf16 += context.moveCharacters(move.characters).utf16
                self.context = context
            }
        }
        if columns != 0 {
            goalColumn = nil
            if var context {
                // 純正と同じく、左右の動きは行の頭・終わりで止める (速く動かしても行をまたがない。12-05 の実機の実測)。
                // 見えている範囲に改行が無ければ、見えている範囲の端まで (次の指の動きで新しい文脈を読んで続ける)
                let limited = columns < 0 ? Swift.max(columns, -context.column) : Swift.min(columns, context.charactersToLineEnd)
                utf16 += context.moveCharacters(limited).utf16
                self.context = context
            }
        }
        return utf16
    }

    private mutating func sync(_ read: HaniWordCursorContext) {
        guard let context else {
            if let staleRead, staleRead == read {
                // まだ見えている範囲の外へ動かす前の文脈
                return
            }
            self.staleRead = nil
            self.context = read
            return
        }
        if read == context {
            return
        }
        let length = Self.alignmentLength
        if read.before.hasSuffix(String(context.before.suffix(length))) && read.after.hasPrefix(String(context.after.prefix(length))) {
            self.context = read
        }
    }
}
