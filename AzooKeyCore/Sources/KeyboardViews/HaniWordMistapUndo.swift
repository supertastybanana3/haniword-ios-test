import Foundation

/// HaniWord: 削除キーのつもりで、その真上の候補を押したとき (消したかった字が確定してしまう) の取り消し。
/// 候補の並び・大きさは変えない。真上の候補を押して確定した直後に削除キーを押したら、1 字消すかわりに、確定する前の入力中に戻す。
/// 位置と直前の操作だけでは「消したかった」と「その候補を選びたかった」を分けられないので、押した時点では何も変えない
public enum HaniWordMistapUndo {
    /// 確定してから、削除キーで取り消せる時間
    public static let window: TimeInterval = 3

    /// 押した位置の知らせと、確定の時刻の開きの上限 (どちらが先に来るかは決まっていない)
    static let tapTolerance: TimeInterval = 1

    /// 削除キーの左右の端から外れてもよい幅 (pt)
    static let sideMargin: CGFloat = 6

    /// 候補を押した位置 (窓の座標)
    public struct Tap: Sendable, Equatable {
        public var location: CGPoint
        public var at: Date

        public init(location: CGPoint, at: Date) {
            self.location = location
            self.at = at
        }
    }

    /// 押した候補が削除キーの真上か
    public static func isAboveDeleteKey(_ location: CGPoint, deleteKey: CGRect) -> Bool {
        guard deleteKey.width > 1, deleteKey.height > 1, location.x.isFinite, location.y.isFinite else {
            return false
        }
        let left: CGFloat = deleteKey.minX - Self.sideMargin
        let right: CGFloat = deleteKey.maxX + Self.sideMargin
        return location.x >= left && location.x <= right && location.y < deleteKey.midY
    }

    /// 削除キーを押したとき、1 字消すかわりに直前の確定を取り消すか
    public static func shouldUndo(tap: Tap?, deleteKey: CGRect?, committedAt: Date, now: Date) -> Bool {
        guard let tap, let deleteKey else {
            return false
        }
        guard Self.isAboveDeleteKey(tap.location, deleteKey: deleteKey) else {
            return false
        }
        let elapsed: TimeInterval = now.timeIntervalSince(committedAt)
        let gap: TimeInterval = tap.at.timeIntervalSince(committedAt).magnitude
        return elapsed >= 0 && elapsed <= Self.window && gap <= Self.tapTolerance
    }
}

/// HaniWord: 候補の列で最後に押した位置と、今出ている削除キーの枠 (どちらも窓の座標)。位置は端末の中だけで使い、残さない
@MainActor public enum HaniWordCandidateTap {
    public private(set) static var last: HaniWordMistapUndo.Tap?
    public private(set) static var deleteKey: CGRect?
    /// 候補を押した処理の途中か (空白・改行・次の字での確定と分ける)
    public private(set) static var isPressing = false

    static func note(location: CGPoint) {
        self.last = .init(location: location, at: Date())
    }

    static func noteDeleteKey(frame: CGRect) {
        self.deleteKey = frame
    }

    static func pressing(_ body: () -> Void) {
        self.isPressing = true
        defer { self.isPressing = false }
        body()
    }
}
