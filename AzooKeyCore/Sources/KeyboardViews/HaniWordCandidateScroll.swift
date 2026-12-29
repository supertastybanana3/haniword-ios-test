//
//  HaniWordCandidateScroll.swift
//  HaniWord: 候補の列 (か、広げた一覧) を指で送っている最中か、指で送って先頭から離れた所を見ているか。
//  その間は、AI の清書や打ち間違いの候補で一覧を替えない (替えると列が先頭へ戻り、指の下の候補も替わる)。
//  先頭の位置は 0 とは限らない: 1 番目の候補が候補欄より長いと、列は 1 番目の右端を欄の右端に合わせて出す (updateResult の scrollTo)。
//  指が触れていないときの位置を先頭とし、指で送ったあとだけ離れたかを見る (でないと、長い文では触っていないのに清書が待ち続ける)。
//  画面の描き直しには使わないので、変わっても知らせない。
//

@MainActor public final class HaniWordCandidateScroll {
    public enum List: Hashable, Sendable {
        /// 候補欄の横の列
        case row
        /// 広げた一覧 (縦)
        case expanded
    }

    private struct Track {
        /// 指が触れている・離したあと滑っている
        var isMoving = false
        /// 今の一覧を出してから、指で送ったことがある
        var wasMoved = false
        var offset: Double = 0
        var head: Double = 0

        var isHeld: Bool {
            self.isMoving || (self.wasMoved && self.offset > self.head + 8)
        }
    }

    private var tracks: [List: Track] = [:]

    nonisolated public init() {}

    /// 一覧を替えずに待つか
    public var isHeld: Bool {
        self.tracks.values.contains { $0.isHeld }
    }

    /// 試験の記録に出す、列ごとの位置と先頭
    public var trace: String {
        self.tracks.map { "\($0.key) offset=\(Int($0.value.offset)) head=\(Int($0.value.head)) moved=\($0.value.wasMoved)" }.sorted().joined(separator: " ")
    }

    /// 指が触れている・離したあと滑っている
    public func setMoving(_ moving: Bool, in list: List) {
        self.tracks[list, default: Track()].isMoving = moving
        if moving {
            self.tracks[list, default: Track()].wasMoved = true
        }
    }

    /// 送った位置 (中身の左端・上端が欄の端にあるとき 0)
    public func setOffset(_ offset: Double, in list: List) {
        self.tracks[list, default: Track()].offset = offset
        if self.tracks[list]?.wasMoved != true {
            self.tracks[list]?.head = offset
        }
    }

    /// 新しい一覧を先頭から出すとき。このあと指が触れるまでの位置を先頭とする
    public func reset() {
        for (list, track) in self.tracks {
            self.tracks[list] = Track(offset: track.offset, head: track.offset)
        }
    }

    /// 列が画面から消えたとき
    public func disappear(_ list: List) {
        self.tracks[list] = nil
    }

    /// 送り終わって先頭に戻るまで待つ (待つ側の Task が取り消されたら戻る)
    public func settled() async {
        while self.isHeld, !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }
}
