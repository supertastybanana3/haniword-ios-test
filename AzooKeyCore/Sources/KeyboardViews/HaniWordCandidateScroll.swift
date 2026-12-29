//
//  HaniWordCandidateScroll.swift
//  HaniWord: 候補の列 (か、広げた一覧) を指で送っている最中か、送って先頭から離れた所を見ているか。
//  その間は、AI の清書や打ち間違いの候補で一覧を替えない (替えると列が先頭へ戻り、指の下の候補も替わる)。
//  画面の描き直しには使わないので、変わっても知らせない。
//

@MainActor public final class HaniWordCandidateScroll {
    private var isMoving = false
    private var isAwayFromHead = false

    nonisolated public init() {}

    /// 一覧を替えずに待つか
    public var isHeld: Bool {
        self.isMoving || self.isAwayFromHead
    }

    /// 指が触れている・離したあと滑っている
    public func setMoving(_ moving: Bool) {
        self.isMoving = moving
    }

    /// 列の先頭が見える所から離れている
    public func setAwayFromHead(_ away: Bool) {
        self.isAwayFromHead = away
    }

    /// 新しい一覧を先頭から出すとき・列が画面から消えたとき
    public func reset() {
        self.isMoving = false
        self.isAwayFromHead = false
    }

    /// 送り終わって先頭に戻るまで待つ (待つ側の Task が取り消されたら戻る)
    public func settled() async {
        while self.isHeld, !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }
}
