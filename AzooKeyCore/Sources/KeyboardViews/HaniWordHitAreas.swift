import Foundation

/// HaniWord: 利用者の押す位置のくせ (キーごとの平均のずれ) の分だけ、隣りあう字のキーの押せる範囲の境目をずらす量を出す。
/// 見た目のキーは動かさない。境目を動かすだけなので、どのキーにもならない所や、2 つのキーにあたる所はできない。
///
/// 使うのは押した位置の平均だけで、それまでに打った字・次に来そうな字は見ない (同じ所を押せば、いつも同じキーになる)
public struct HaniWordHitAreas: Sendable, Equatable {
    /// 押せる範囲の 4 つの辺を動かす量 (キーの幅・高さの単位。+ は右・下)
    public struct Edges: Sendable, Equatable {
        public var left = 0.0
        public var right = 0.0
        public var top = 0.0
        public var bottom = 0.0
    }

    /// 境目を動かす量の上限 (キーの幅・高さの単位)。キーの真ん中は、いつもそのキーのまま
    public static let limit = 0.2

    /// 1 段目のキーを上へ広げてよい高さ (pt)。候補の列の下の余白の分だけで、候補の字のある所には入らない
    public static let barMargin = 6.0

    /// iPad の純正の並びの字のキー: 段ごとの字と、左端の列。字のキーは 2 列の幅
    static let rows: [(letters: [Character], start: Double)] = [
        (Array("qwertyuiop"), 2.5), (Array("asdfghjkl"), 3.2), (Array("zxcvbnm、。"), 4.1),
    ]
    static let keyColumns = 2.0

    /// iPad の純正の並びの削除キー (1 段目の右端) の左端の列と幅
    static let deleteKey = (start: 22.5, width: 2.5)

    /// 格子の場所にあるのが、1 段目の右端の削除キーか
    public static func isDeleteKey(column: Double, row: Double, width: Double) -> Bool {
        self.isSame(row, 0) && self.isSame(column, self.deleteKey.start) && self.isSame(width, self.deleteKey.width)
    }

    private let edges: [[Edges]]

    /// bias はキーごとの平均のずれ (キーの幅・高さの単位)。字のキーが 1 つでも欠けていれば、まだ打鍵が足りないとみて nil
    public init?(bias: [Character: CGPoint]) {
        var table: [[CGPoint]] = []
        for row in Self.rows {
            let points = row.letters.compactMap { bias[$0] }
            guard points.count == row.letters.count, points.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else {
                return nil
            }
            table.append(points)
        }
        func shift(_ a: Double, _ b: Double) -> Double {
            min(max((a + b) / 2, -Self.limit), Self.limit)
        }
        var edges = table.map { Array(repeating: Edges(), count: $0.count) }
        for (r, points) in table.enumerated() {
            for i in points.indices.dropLast() {
                let moved = shift(points[i].x, points[i + 1].x)
                edges[r][i].right = moved
                edges[r][i + 1].left = moved
            }
        }
        // 段の境目はまっすぐなので、段ごとの平均で動かす (段はずれて並ぶので、キーごとには動かせない)
        let rowMeans = table.map { points in points.map { Double($0.y) }.reduce(0, +) / Double(points.count) }
        for r in table.indices.dropLast() {
            let moved = shift(rowMeans[r], rowMeans[r + 1])
            for i in edges[r].indices {
                edges[r][i].bottom = moved
            }
            for i in edges[r + 1].indices {
                edges[r + 1][i].top = moved
            }
        }
        // 1 段目の上は候補の列。候補の側の押し方は覚えていないので、上寄りに押す人のときだけ上へ広げる (下げてキーを狭めることはしない)
        let raised = min(max(rowMeans[0], -Self.limit), 0)
        for i in edges[0].indices {
            edges[0][i].top = raised
        }
        self.edges = edges
    }

    /// 格子の場所 (左端の列・段・幅) にある字のキーの辺。字のキーの場所でなければ nil (動かさない)
    public func edges(column: Double, row: Double, width: Double) -> Edges? {
        guard Self.isSame(width, Self.keyColumns), let r = Self.rows.indices.first(where: { Self.isSame(Double($0), row) }) else {
            return nil
        }
        let index: Double = (column - Self.rows[r].start) / Self.keyColumns
        let nearest: Double = index.rounded()
        guard Self.isSame(index, nearest), Self.rows[r].letters.indices.contains(Int(nearest)) else {
            return nil
        }
        return self.edges[r][Int(nearest)]
    }

    /// 格子の場所として同じか (小数の計算のずれは見ない)
    private static func isSame(_ a: Double, _ b: Double) -> Bool {
        let difference: Double = a - b
        return difference > -0.01 && difference < 0.01
    }

    /// 押せる範囲 rect (pt) の辺を動かす。keySize はキーの大きさ
    public static func moved(_ rect: CGRect, by edges: Edges, keySize: CGSize) -> CGRect {
        let left = rect.minX + edges.left * keySize.width
        let right = rect.maxX + edges.right * keySize.width
        let top = rect.minY + edges.top * keySize.height
        let bottom = rect.maxY + edges.bottom * keySize.height
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }
}

/// いまのキーボードが使う、縦向き・横向きのずらす量 (無ければ動かさない)。
/// 打っている途中で境目が動かないように、キーボードを出すときと閉じるときだけ替える
@MainActor public enum HaniWordHitAreaStore {
    public static var portrait: HaniWordHitAreas?
    public static var landscape: HaniWordHitAreas?
}
