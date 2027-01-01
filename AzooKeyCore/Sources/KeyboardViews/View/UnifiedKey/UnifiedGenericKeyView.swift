import CustardKit
import Foundation
import KeyboardThemes
import SwiftUI

// Unified press lifecycle to support both Flick and Linear interactions (scaffolding)
private struct PressLifecycle: Sendable {
    enum Mode {
        case none
        case flick
        case linear
    }
    enum State: Equatable, Sendable {
        case idle
        case started(Date)
        case longPressed
        // Flick-specific
        case flickOneSuggested(FlickDirection, Date)
        case longFlicked(FlickDirection)
        // Linear-specific
        case linearVariations(selection: Int?)

        var isActive: Bool {
            switch self {
            case .idle: false
            default: true
            }
        }
    }

    // Double-press tracker (restored to original QwertyKeyView state machine semantics)
    struct DoublePressTracker: Sendable {
        enum State {
            case inactive
            case firstPressStarted
            case firstPressCompleted
            case secondPressStarted
            case secondPressCompleted
        }
        private var state: State = .inactive
        private(set) var updateDate: Date = Date()
        var secondPressCompleted: Bool {
            state == .secondPressCompleted
        }
        mutating func update(touchDownDate: Date) {
            switch state {
            case .inactive, .firstPressStarted, .secondPressStarted:
                state = .firstPressStarted
            case .firstPressCompleted:
                // secondPress start must be within 0.1s of first up
                if touchDownDate.timeIntervalSince(updateDate) > 0.1 {
                    state = .firstPressStarted
                } else {
                    state = .secondPressStarted
                }
            case .secondPressCompleted:
                state = .firstPressStarted
            }
            updateDate = touchDownDate
        }
        mutating func update(touchUpDate: Date) {
            switch state {
            case .inactive, .firstPressCompleted, .secondPressCompleted:
                state = .inactive
            case .firstPressStarted:
                // firstPress duration up to 0.2s
                state = if touchUpDate.timeIntervalSince(updateDate) > 0.2 {
                    .inactive
                } else {
                    .firstPressCompleted
                }
            case .secondPressStarted:
                // secondPress duration up to 0.2s
                state = if touchUpDate.timeIntervalSince(updateDate) > 0.2 {
                    .inactive
                } else {
                    .secondPressCompleted
                }
            }
            updateDate = touchUpDate
        }
        mutating func reset() {
            state = .inactive
            updateDate = Date()
        }
    }

    var mode: Mode = .none
    var state: State = .idle

    // Common scheduling
    var longPressTask: Task<Void, Never>?
    // Flick scheduling
    var flickAllSuggestTask: Task<Void, Never>?
    var flickSuggestDismissTask: Task<Void, Never>?

    // Pointers
    var flickStartLocation: CGPoint?
    var doublePress = DoublePressTracker()
    enum Outcome: Sendable, Equatable {
        case linearVariation
        case action
        case allFlickSuggest
    }
    var lockedOutcome: Outcome?
    // iPad の純正の、空白キーの長押しのトラックパッド: 指の動き → カーソルの動き (HaniWordTrackpad)
    var trackpad = HaniWordTrackpad()
    // 押している指の今の位置 (トラックパッドに入ったときの起点)
    var lastLocation: CGPoint?

    mutating func reset(cancelTasks: Bool = true, preserveDoublePress: Bool = false) {
        if cancelTasks {
            longPressTask?.cancel()
            longPressTask = nil

            flickAllSuggestTask?.cancel()
            flickAllSuggestTask = nil

            flickSuggestDismissTask?.cancel()
            flickSuggestDismissTask = nil
        }
        state = .idle
        mode = .none
        flickStartLocation = nil
        lockedOutcome = nil
        lastLocation = nil

        if !preserveDoublePress {
            doublePress.reset()
        }
    }
}

@MainActor
public struct UnifiedGenericKeyView<Extension: ApplicationSpecificKeyboardViewExtension>: View {
    private let model: any UnifiedKeyModelProtocol<Extension>
    private let tabDesign: TabDependentDesign
    private let size: CGSize
    private let hitRect: CGRect?
    /// キーが並びの右半分にあるか（iPad の純正の並びで、特殊キーの印を右下に寄せるため）
    private let isTrailingHalf: Bool
    @Binding private var isSuggesting: Bool
    // サジェストの種類（View側の表示用）
    @State private var flickSuggestType: FlickSuggestType?
    /// HaniWord: iPad のキーフリックの引き具合 (0〜1)。上の小さな字が降りてきて大きくなる見た目に使う
    @State private var nativePadFlickProgress: CGFloat = 0
    @State private var qwertySuggestType: QwertySuggestType?

    @EnvironmentObject private var variableStates: VariableStates
    @Environment(Extension.Theme.self) private var theme
    @Environment(\.userActionManager) private var action

    public init(model: any UnifiedKeyModelProtocol<Extension>, tabDesign: TabDependentDesign, size: CGSize, isSuggesting: Binding<Bool>, hitRect: CGRect? = nil, isTrailingHalf: Bool = false) {
        self.model = model
        self.tabDesign = tabDesign
        self.size = size
        self.hitRect = hitRect
        self.isTrailingHalf = isTrailingHalf
        self._isSuggesting = isSuggesting
    }

    // Unified lifecycle state
    @State private var lifecycle = PressLifecycle()
    /// HaniWord: 触れている位置とキーの枠 (隣のキーの打ち間違いの候補のため)
    @State private var touchBox = NativePadTouchBox()

    private var longpressDuration: TimeInterval {
        switch self.model.longPressActions(variableStates: variableStates).duration {
        case .light: 0.125
        case .normal: 0.400
        }
    }

    /// iPad の純正の削除キー: 押したときに 1 字消し、0.49 秒待ってから繰り返す（実測）
    private static var touchDownRepeatDelay: TimeInterval { 0.49 }

    private func longpressDuration(_ action: LongpressActionType) -> TimeInterval {
        switch action.duration {
        case .light: 0.125
        case .normal: 0.400
        }
    }

    private func flickMap() -> [FlickDirection: UnifiedVariation] { model.getFlickVariationMap(variableStates: variableStates) }

    private func variation(for direction: FlickDirection) -> UnifiedVariation? { flickMap()[direction] }

    private func linearVariations() -> (arr: [QwertyVariationsModel.VariationElement], direction: VariationsViewDirection) { model.getLinearVariations(variableStates: variableStates) }

    private func commitFlickLongPress() {
        guard case .started = lifecycle.state else { return }
        lifecycle.longPressTask = nil
        // iPad の純正の並び: 長押しで出すものが無いキー（キーフリックの字だけのキー）は、
        // 長く押しても離したときにそのまま字を入れる
        if usesNativePadMetrics && decideLongPressOutcome() == nil {
            return
        }
        lifecycle.state = .longPressed
        guard lifecycle.lockedOutcome == nil else { return }
        lifecycle.flickAllSuggestTask?.cancel()
        if let outcome = decideLongPressOutcome() {
            lifecycle.lockedOutcome = outcome
            switch outcome {
            case .linearVariation:
                let (arr, _) = linearVariations()
                if !arr.isEmpty {
                    qwertySuggestType = .variation(selection: nil)
                    isSuggesting = true
                    lifecycle.state = .linearVariations(selection: nil)
                }
            case .action:
                break
            case .allFlickSuggest:
                if !flickMap().isEmpty {
                    qwertySuggestType = nil
                    flickSuggestType = .all
                    isSuggesting = true
                }
            }
        }
    }

    private func reserveFlickLongPress(for direction: FlickDirection) {
        guard let variation = variation(for: direction) else {
            return
        }
        let duration = longpressDuration(variation.longPressActions)
        lifecycle.longPressTask?.cancel()
        lifecycle.longPressTask = nil
        action.reserveLongPressAction(
            variation.longPressActions,
            taskStartDuration: duration,
            variableStates: variableStates,
            onStart: {
                guard case let .flickOneSuggested(currentDirection, _) = lifecycle.state,
                      currentDirection == direction else {
                    return false
                }
                lifecycle.state = .longFlicked(direction)
                return true
            }
        )
    }

    // Fixed policy: decide long-press outcome with priority
    private func decideLongPressOutcome() -> PressLifecycle.Outcome? {
        if model.hasLinearVariations(variableStates: variableStates) {
            return .linearVariation
        } else if model.hasLongPressAction(variableStates: variableStates) {
            return .action
        } else if model.hasFlickVariations(variableStates: variableStates) {
            // iPad の純正の並びでは、キーフリックの字の一覧を長押しで出さない
            return usesNativePadMetrics ? nil : .allFlickSuggest
        } else {
            return nil
        }
    }

    // MARK: FourWay (Flick) gesture
    private var flickGesture: KeyPressHandlers {
        KeyPressHandlers(
            onChanged: { value in
                // Enable only when flick variations exist
                guard !self.flickMap().isEmpty else { return }
                if lifecycle.mode == .none {
                    lifecycle.mode = .flick
                }
                let startLocation = self.lifecycle.flickStartLocation ?? value.startLocation
                let d = startLocation.direction(to: value.location)
                switch lifecycle.state {
                case .idle:
                    self.resetStaleTrackpadState()
                    // 開始時にタスク/状態を整理
                    self.setNativePadFlickProgress(0)
                    self.lifecycle.lockedOutcome = nil
                    self.lifecycle.flickSuggestDismissTask?.cancel()
                    self.lifecycle.flickAllSuggestTask?.cancel()
                    self.flickSuggestType = nil
                    self.isSuggesting = false
                    // Flickでも必要に応じて単押しバブルを表示する
                    if self.model.showsTapBubble(variableStates: variableStates), !usesNativePadMetrics {
                        self.qwertySuggestType = .normal
                        self.isSuggesting = true
                    } else {
                        self.qwertySuggestType = nil
                    }

                    self.lifecycle.state = .started(Date())
                    self.lifecycle.flickStartLocation = value.startLocation
                    // フィードバック/長押し予約
                    self.model.feedback(variableStates: variableStates)
                    self.lifecycle.longPressTask?.cancel()
                    self.lifecycle.longPressTask = nil
                    if self.decideLongPressOutcome() == .action {
                        let longpressActions = self.model.longPressActions(variableStates: variableStates)
                        self.action.reserveLongPressAction(longpressActions, taskStartDuration: self.longpressDuration, variableStates: variableStates, onStart: {
                            guard case .started = lifecycle.state else {
                                return false
                            }
                            self.commitFlickLongPress()
                            return true
                        })
                    } else {
                        self.lifecycle.longPressTask = Task { @MainActor in
                            do {
                                try await Task.sleep(nanoseconds: UInt64(self.longpressDuration * 1_000_000_000))
                            } catch {
                                return
                            }
                            guard !Task.isCancelled else {
                                return
                            }
                            self.commitFlickLongPress()
                        }
                    }
                    // 全サジェスト（一定時間後、ポリシーが allFlickSuggest の場合のみ）
                    self.lifecycle.flickAllSuggestTask?.cancel()
                    let task = Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 500_000_000)
                        if !Task.isCancelled,
                           case .started = lifecycle.state,
                           self.decideLongPressOutcome() == .allFlickSuggest {
                            withAnimation(.easeIn(duration: 0.1)) {
                                // Flickサジェスト表示へ移行するため小バブルを閉じる
                                self.qwertySuggestType = nil
                                self.flickSuggestType = .all
                                self.isSuggesting = true
                            }
                        }
                    }
                    self.lifecycle.flickAllSuggestTask = task
                case .started:
                    if self.usesNativePadKeyFlick {
                        self.updateNativePadKeyFlick(startLocation: startLocation, location: value.location)
                        break
                    }
                    if self.model.isFlickAble(to: d, variableStates: variableStates), startLocation.distance(to: value.location) > self.model.flickSensitivity(to: d) {
                        self.lifecycle.longPressTask?.cancel()
                        self.lifecycle.longPressTask = nil
                        // 一方向サジェスト表示に切り替えるため小バブルを閉じる
                        self.qwertySuggestType = nil
                        self.flickSuggestType = .flick(d)
                        self.isSuggesting = true
                        self.lifecycle.state = .flickOneSuggested(d, Date())
                        self.lifecycle.flickSuggestDismissTask?.cancel()
                        self.action.registerLongPressActionEnd(self.model.longPressActions(variableStates: variableStates))
                        self.lifecycle.flickAllSuggestTask?.cancel()
                        reserveFlickLongPress(for: d)
                    }
                case let .flickOneSuggested(prevDirection, _):
                    if self.usesNativePadKeyFlick {
                        self.updateNativePadKeyFlick(startLocation: startLocation, location: value.location)
                        break
                    }
                    if self.model.isFlickAble(to: d, variableStates: variableStates) {
                        let distance = startLocation.distance(to: value.location)
                        if distance > self.model.flickSensitivity(to: d) {
                            // Update suggest only if actually changed or not same
                            if case .flick(let current) = self.flickSuggestType, current == d {
                                // same, skip
                            } else {
                                // 一方向サジェスト時は小バブルを閉じる
                                self.qwertySuggestType = nil
                                self.flickSuggestType = .flick(d)
                                self.isSuggesting = true
                            }
                            // Reflect latest direction into state and marker
                            if d != prevDirection {
                                // end previous direction's reserved longpress
                                if let vPrev = variation(for: prevDirection) {
                                    self.action.registerLongPressActionEnd(vPrev.longPressActions)
                                }
                                self.lifecycle.state = .flickOneSuggested(d, Date())
                                // reserve for new direction
                                reserveFlickLongPress(for: d)
                            }
                        }
                    }
                case let .longFlicked(direction):
                    if d != direction && self.model.isFlickAble(to: d, variableStates: variableStates) {
                        let distance = startLocation.distance(to: value.location)
                        if distance > self.model.flickSensitivity(to: d) {
                            if case .flick(let current) = self.flickSuggestType, current == d {
                                // same
                            } else {
                                self.flickSuggestType = .flick(d)
                            }
                            // end previous longpress and start new one
                            if let vPrev = variation(for: direction) {
                                self.action.registerLongPressActionEnd(vPrev.longPressActions)
                            }
                            self.lifecycle.state = .flickOneSuggested(d, Date())
                            reserveFlickLongPress(for: d)
                        }
                    }
                case .longPressed:
                    // When long-press (all suggestions) is showing, and the finger moves sufficiently
                    // to a flickable direction, transition to one-direction suggest like original FlickKeyView.
                    if self.lifecycle.lockedOutcome == .allFlickSuggest,
                       self.model.isFlickAble(to: d, variableStates: variableStates),
                       startLocation.distance(to: value.location) > self.model.flickSensitivity(to: d),
                       !self.flickMap().isEmpty {
                        if case .flick = self.flickSuggestType {} else {
                            // 一方向サジェストに切り替えるので小バブルを閉じる
                            self.qwertySuggestType = nil
                            self.flickSuggestType = .flick(d)
                            self.isSuggesting = true
                            // Enter one-direction suggested state
                            self.lifecycle.state = .flickOneSuggested(d, Date())
                            self.lifecycle.state = .flickOneSuggested(d, Date())
                            // End long-press reservation now that we moved into a direction
                            self.action.registerLongPressActionEnd(self.model.longPressActions(variableStates: variableStates))
                            self.lifecycle.flickAllSuggestTask?.cancel()
                            reserveFlickLongPress(for: d)
                        }
                    }
                case .linearVariations:
                    // HaniWord: iPad のキーフリック。長押しのアクセントの一覧が出たあとでも、しきい値まで下へ引けば上の字 (純正の実測 12-05: a を 0.7 秒押してから下へ → @)
                    if self.usesNativePadKeyFlick,
                       HaniWordKeyFlick.commits(dx: Double(value.location.x - startLocation.x), dy: Double(value.location.y - startLocation.y), threshold: HaniWordKeyFlick.threshold) {
                        self.lifecycle.lockedOutcome = nil
                        self.qwertySuggestType = nil
                        self.flickSuggestType = .flick(.bottom)
                        self.isSuggesting = true
                        self.setNativePadFlickProgress(1)
                        self.lifecycle.state = .flickOneSuggested(.bottom, Date())
                    }
                }
            },
            onEnded: {
                // 離したら字を元の場所へ戻す。動きは付けない: 同じ出来事の中で変換と候補の差し替えが続くので、動きの途中の絵を残さないため。
                // 押している間にキーの中身が替わって (数字・記号の面への切り替えなど) 下へ引く字が無くなっていても戻す
                self.setNativePadFlickProgress(0)
                guard !self.flickMap().isEmpty else {
                    if self.flickSuggestType != nil {
                        self.flickSuggestType = nil
                    }
                    return
                }
                let dismiss: Task<Void, Never> = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 70_000_000)
                    self.qwertySuggestType = nil
                    self.flickSuggestType = nil
                    self.isSuggesting = false
                }
                self.lifecycle.flickSuggestDismissTask = dismiss
                self.lifecycle.longPressTask?.cancel()
                self.lifecycle.longPressTask = nil
                self.action.registerLongPressActionEnd(self.model.longPressActions(variableStates: variableStates))
                self.lifecycle.flickAllSuggestTask?.cancel()
                // End any reserved variation longpress for current direction
                switch lifecycle.state {
                case let .flickOneSuggested(direction, _):
                    if let v = variation(for: direction) { self.action.registerLongPressActionEnd(v.longPressActions) }
                case let .longFlicked(direction):
                    if let v = variation(for: direction) { self.action.registerLongPressActionEnd(v.longPressActions) }
                default:
                    break
                }
                switch lifecycle.state {
                case .idle:
                    break
                case .started:
                    self.action.registerActions(self.model.pressActions(variableStates: variableStates), variableStates: variableStates)
                case let .flickOneSuggested(direction, _):
                    if let v = variation(for: direction) {
                        self.action.registerActions(v.pressActions, variableStates: variableStates)
                    }
                case .longPressed:
                    break
                case .longFlicked:
                    do {
                        let map = flickMap()
                        // 長フリックで長押しが設定されていない場合はpressActions
                        // ここでは長押しは予約解除済みなので発火せず、pressのみ
                        // 長押しの有無までは表層から取れないため、pressのみ実施
                        // 既存FlickKeyViewに近い操作感を維持
                        // (詳細制御が必要になればUnifiedVariationにフラグを追加)
                        // fall through to oneDirection behavior when longpress is empty
                        if case let .longFlicked(direction) = lifecycle.state, let v = map[direction], v.longPressActions.isEmpty {
                            self.action.registerActions(v.pressActions, variableStates: variableStates)
                        }
                    }
                case let .linearVariations(selection):
                    let (arr, _) = linearVariations()
                    if !arr.isEmpty {
                        if let selection {
                            let sel = min(max(selection, 0), arr.count - 1)
                            self.action.registerActions(arr[sel].actions, variableStates: variableStates)
                        } else {
                            self.action.registerActions(self.model.pressActions(variableStates: variableStates), variableStates: variableStates)
                        }
                    } else {
                        self.action.registerActions(self.model.pressActions(variableStates: variableStates), variableStates: variableStates)
                    }
                }
                // keep dismiss task alive; don't cancel it here
                self.lifecycle.reset(cancelTasks: false)
            }
        )
    }

    // MARK: Linear (Qwerty) gesture
    private var qwertyGesture: KeyPressHandlers {
        KeyPressHandlers(
            onChanged: { value in
                // For keys with flick variations, allow linear handling only when linear mode is locked/active
                if !self.flickMap().isEmpty && lifecycle.lockedOutcome != .linearVariation {
                    if case .linearVariations = lifecycle.state {} else {
                        return
                    }
                }
                // Linear handler for non-flick keys; UI follows fixed policy
                if lifecycle.mode == .none {
                    lifecycle.mode = .linear
                }
                switch self.lifecycle.state {
                case .idle:
                    self.resetStaleTrackpadState()
                    self.lifecycle.lockedOutcome = nil
                    self.lifecycle.lastLocation = value.location
                    self.model.feedback(variableStates: variableStates)
                    // 単押しバブル（ジェスチャ非依存）
                    if self.model.showsTapBubble(variableStates: variableStates), !usesNativePadMetrics {
                        self.qwertySuggestType = .normal
                        self.isSuggesting = true
                    }
                    let now = Date()
                    // lifecycle handles started and double-press tracking
                    self.lifecycle.state = .started(now)
                    self.lifecycle.doublePress.update(touchDownDate: now)
                    // HaniWord: 押した瞬間を自分で受けるキー (iPad の純正の shift) は、長押しも 2 回押しも見ない
                    if self.model.handlesPressLifecycle(variableStates: variableStates) {
                        self.model.pressBegan(variableStates: variableStates, at: now)
                        return
                    }
                    let firesOnTouchDown = self.model.firesOnTouchDown(variableStates: variableStates)
                    if firesOnTouchDown {
                        self.action.registerActions(self.model.pressActions(variableStates: variableStates), variableStates: variableStates)
                    }
                    if self.decideLongPressOutcome() == .action {
                        let duration = firesOnTouchDown ? Self.touchDownRepeatDelay : longpressDuration
                        self.action.reserveLongPressAction(self.model.longPressActions(variableStates: variableStates), taskStartDuration: duration, variableStates: variableStates, onStart: {
                            guard case .started = lifecycle.state else {
                                return false
                            }
                            self.lifecycle.lockedOutcome = .action
                            self.lifecycle.state = .longPressed
                            return true
                        })
                        return
                    }
                    // HaniWord: トラックパッドになるキー (iPad の空白キー) は、純正の実測に合わせて 0.45 秒で入る
                    let waitDuration = self.model.usesTrackpad(variableStates: variableStates) ? HaniWordTrackpad.activationDelay : longpressDuration
                    let task = Task { [waitDuration] in
                        do {
                            try await Task.sleep(nanoseconds: UInt64(waitDuration * 1_000_000_000))
                        } catch {
                            return
                        }
                        if !Task.isCancelled && self.lifecycle.state.isActive {
                            if self.lifecycle.lockedOutcome == nil {
                                if let outcome = decideLongPressOutcome() {
                                    self.lifecycle.lockedOutcome = outcome
                                    switch outcome {
                                    case .linearVariation:
                                        let (arr, _) = linearVariations()
                                        if !arr.isEmpty {
                                            self.qwertySuggestType = .variation(selection: nil)
                                            self.isSuggesting = true
                                            self.lifecycle.state = .linearVariations(selection: nil)
                                        } else {
                                            self.lifecycle.state = .longPressed
                                        }
                                    case .action:
                                        self.lifecycle.state = .longPressed
                                    case .allFlickSuggest:
                                        if !self.flickMap().isEmpty {
                                            self.qwertySuggestType = nil
                                            self.flickSuggestType = .all
                                            self.isSuggesting = true
                                            self.lifecycle.state = .longPressed
                                        } else {
                                            self.lifecycle.state = .longPressed
                                        }
                                    }
                                } else {
                                    self.lifecycle.state = .longPressed
                                    if self.model.usesTrackpad(variableStates: variableStates) {
                                        // 純正の iPad: 空白キーの長押しで、キーボードがトラックパッドになる
                                        let point = self.lifecycle.lastLocation ?? .zero
                                        self.lifecycle.trackpad.begin(x: Double(point.x), y: Double(point.y), time: Date())
                                        self.action.trackpadDidBegin(variableStates: variableStates)
                                        self.variableStates.boolStates.isNativePadTrackpadActive = true
                                        KeyboardFeedback<Extension>.impactOnMainActor(intensity: 0.7)
                                    }
                                }
                            }
                        }
                    }
                    self.lifecycle.longPressTask = task
                case .started:
                    self.lifecycle.lastLocation = value.location
                case .longPressed:
                    if self.variableStates.boolStates.isNativePadTrackpadActive {
                        // HaniWord: 指の動きを字の数・行の数に (速く動かすと大きく進む。上下は改行の行をまたぐ)
                        let step = self.lifecycle.trackpad.move(x: Double(value.location.x), y: Double(value.location.y), time: value.time)
                        if !step.isZero {
                            self.action.moveCursorByTrackpad(columns: step.columns, lines: step.lines, variableStates: variableStates)
                        }
                    }
                case .linearVariations:
                    let dx = value.location.x - value.startLocation.x
                    let (arr, direction) = linearVariations()
                    let selection: Int = QwertyVariationsModel(arr, direction: direction).getSelection(dx: dx, tabDesign: tabDesign)

                    self.qwertySuggestType = .variation(selection: selection)
                    self.isSuggesting = true
                    self.lifecycle.state = .linearVariations(selection: selection)
                case .flickOneSuggested:
                    break
                case .longFlicked:
                    break
                }
            },
            onEnded: {
                // Commit only if linear mode is active or key has no flicks
                if !self.flickMap().isEmpty && lifecycle.lockedOutcome != .linearVariation {
                    if case .linearVariations = lifecycle.state {} else {
                        return
                    }
                }
                // Linear専用ハンドラ
                if self.variableStates.boolStates.isNativePadTrackpadActive {
                    self.variableStates.boolStates.isNativePadTrackpadActive = false
                }
                let endDate = Date()
                self.lifecycle.doublePress.update(touchUpDate: endDate)
                self.action.registerLongPressActionEnd(self.model.longPressActions(variableStates: variableStates))
                self.qwertySuggestType = nil
                self.isSuggesting = false
                self.lifecycle.longPressTask?.cancel()
                self.lifecycle.longPressTask = nil
                if self.model.handlesPressLifecycle(variableStates: variableStates) {
                    if self.lifecycle.state.isActive {
                        self.model.pressEnded(variableStates: variableStates, at: endDate)
                    }
                    self.lifecycle.reset(preserveDoublePress: true)
                    return
                }
                switch self.lifecycle.state {
                case .idle:
                    break
                case .started:
                    let doublePressActions = self.model.doublePressActions(variableStates: variableStates)
                    if self.model.firesOnTouchDown(variableStates: variableStates) {
                        // 押したときに済んでいる
                        break
                    } else if !doublePressActions.isEmpty, lifecycle.doublePress.secondPressCompleted {
                        self.action.registerActions(doublePressActions, variableStates: variableStates)
                        self.lifecycle.doublePress.reset()
                    } else {
                        self.action.registerActions(self.model.pressActions(variableStates: variableStates), variableStates: variableStates)
                    }
                case .longPressed:
                    break
                case let .linearVariations(selection):
                    let (arr, _) = linearVariations()
                    if !arr.isEmpty {
                        if let selection {
                            let sel = min(max(selection, 0), arr.count - 1)
                            self.action.registerActions(arr[sel].actions, variableStates: variableStates)
                        } else {
                            self.action.registerActions(self.model.pressActions(variableStates: variableStates), variableStates: variableStates)
                        }
                    } else {
                        self.action.registerActions(self.model.pressActions(variableStates: variableStates), variableStates: variableStates)
                    }
                case .flickOneSuggested:
                    break
                case .longFlicked:
                    break
                }
                // ダブルタップ判定のため、直近のUp情報は維持
                self.lifecycle.reset(preserveDoublePress: true)
            }
        )
    }

    /// 新しく押したときにトラックパッドの印が残っていれば消す（指が離れたことを受け損ねたときの保険）
    private func resetStaleTrackpadState() {
        if self.variableStates.boolStates.isNativePadTrackpadActive {
            self.variableStates.boolStates.isNativePadTrackpadActive = false
        }
    }

    /// HaniWord: iPad の純正の並びの、下へ引くだけのキーフリック (下の向きの字だけを持つキー)
    private var usesNativePadKeyFlick: Bool {
        guard usesNativePadMetrics else {
            return false
        }
        let map = self.flickMap()
        return map.count == 1 && map[.bottom] != nil
    }

    /// HaniWord: iPad のキーフリック。引き具合を見た目にし、しきい値まで引いたら上の字、途中で戻したら元の字に。
    /// 下へ引き始めたら長押しのアクセントの一覧は出さない (HaniWordKeyFlick)
    private func updateNativePadKeyFlick(startLocation: CGPoint, location: CGPoint) {
        let dx = Double(location.x - startLocation.x)
        let dy = Double(location.y - startLocation.y)
        // 純正の実測のしきい値 (HaniWordKeyFlick.threshold)。azooKey のフリックの感度の設定は、iPad の純正の並びの下へ引く字には当てない
        let threshold = HaniWordKeyFlick.threshold
        if HaniWordKeyFlick.cancelsLongPress(dx: dx, dy: dy), self.lifecycle.longPressTask != nil {
            self.lifecycle.longPressTask?.cancel()
            self.lifecycle.longPressTask = nil
            self.lifecycle.flickAllSuggestTask?.cancel()
        }
        let progress = HaniWordKeyFlick.progress(dx: dx, dy: dy, threshold: threshold)
        self.setNativePadFlickProgress(CGFloat(HaniWordKeyFlick.visualProgress(dx: dx, dy: dy, threshold: threshold)))
        switch lifecycle.state {
        case .started:
            if progress >= 1 {
                self.lifecycle.longPressTask?.cancel()
                self.lifecycle.longPressTask = nil
                self.qwertySuggestType = nil
                self.flickSuggestType = .flick(.bottom)
                self.isSuggesting = true
                self.lifecycle.state = .flickOneSuggested(.bottom, Date())
                self.lifecycle.flickSuggestDismissTask?.cancel()
                self.action.registerLongPressActionEnd(self.model.longPressActions(variableStates: variableStates))
                self.lifecycle.flickAllSuggestTask?.cancel()
            }
        case .flickOneSuggested:
            if progress < 1 {
                // 途中で戻した: 純正と同じく取り消し (離しても何も入らない。12-05 の実測)。見た目の引き具合は指に合わせて戻す
                self.flickSuggestType = nil
                self.isSuggesting = false
                self.lifecycle.state = .longPressed
            }
        default:
            break
        }
    }

    /// 引き具合の見た目を替える。いつも動きなしで、替わるときだけ書く (ふつうのタップではキーの字を描き直さない)
    private func setNativePadFlickProgress(_ progress: CGFloat) {
        guard self.nativePadFlickProgress != progress else {
            return
        }
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            self.nativePadFlickProgress = progress
        }
    }

    private func cancelPress() {
        if self.lifecycle.state.isActive, self.model.handlesPressLifecycle(variableStates: variableStates) {
            self.model.pressEnded(variableStates: variableStates, at: Date())
        }
        if self.variableStates.boolStates.isNativePadTrackpadActive {
            self.variableStates.boolStates.isNativePadTrackpadActive = false
        }
        self.action.registerLongPressActionEnd(self.model.longPressActions(variableStates: variableStates))
        switch lifecycle.state {
        case let .flickOneSuggested(direction, _), let .longFlicked(direction):
            if let variation = variation(for: direction) {
                self.action.registerLongPressActionEnd(variation.longPressActions)
            }
        default:
            break
        }
        self.lifecycle.reset()
        self.flickSuggestType = nil
        self.qwertySuggestType = nil
        self.isSuggesting = false
        self.setNativePadFlickProgress(0)
    }

    // MARK: background/label
    private var usesNativePadMetrics: Bool {
        Design.usesNativePadMetrics(context: variableStates.layoutContext)
    }

    /// HaniWord: iPad の純正の並びで、触れている位置を覚え、離したとき (字が入る前) に HaniWordTouchRecorder へ渡す。
    /// iOS 27 の UIKit の道は、押せる面の中の位置からキーの中心からのずれを出す。古い道は窓の座標 (.global) とキーの枠 (.global) で比べる
    private func recordingNativePadTouch(_ handlers: KeyPressHandlers) -> KeyPressHandlers {
        guard usesNativePadMetrics else {
            return handlers
        }
        let box = self.touchBox
        let landscape = variableStates.layoutContext.orientation == .horizontal
        let keySize = self.size
        return KeyPressHandlers(
            onChanged: { value in
                box.location = value.location
                box.fromKeyCenter = value.fromKeyCenter
                handlers.onChanged(value)
            },
            onEnded: {
                if let fromKeyCenter = box.fromKeyCenter {
                    HaniWordTouchRecorder.record(fromKeyCenter: fromKeyCenter, keySize: keySize, landscape: landscape)
                } else if let location = box.location {
                    HaniWordTouchRecorder.record(location: location, keyFrame: box.frame, landscape: landscape)
                }
                box.location = nil
                box.fromKeyCenter = nil
                handlers.onEnded()
            }
        )
    }

    /// 向きに合った、純正の並びの字の置き方の寸法
    private var nativePadLabelMetrics: NativePadKeyLabelMetrics {
        NativePadKeyLabelMetrics.forOrientation(variableStates.layoutContext.orientation)
    }

    private var keyBackgroundStyle: UnifiedKeyBackgroundStyleValue {
        let isActive: Bool = lifecycle.state.isActive
        if isActive,
           theme == Extension.ThemeExtension.nativePad,
           theme != Extension.ThemeExtension.native,
           model.usesSpecialPressedColor(variableStates: variableStates) {
            // iPad の純正: 削除などの特殊キーは押すと濃い灰になる（文字キーは地と同じ灰に沈む）
            return (Design.colors.nativePadSpecialPressedKeyColor, .normal)
        }
        return if isActive {
            model.backgroundStyleWhenPressed(theme: theme)
        } else {
            model.backgroundStyleWhenUnpressed(states: variableStates, theme: theme)
        }
    }

    @ViewBuilder
    private var labelView: some View {
        if usesNativePadMetrics {
            switch model.nativePadLabelPlacement(variableStates: variableStates) {
            case let .letter(main, hint):
                // 純正のキーフリック: 下へ引くにつれて上の小さな字が大きく黒くなりながらキーの中央へ降り、元の字は薄れて下へ消える
                NativePadLetterLabel(
                    main: main,
                    hint: hint,
                    textColor: theme.textColor.color,
                    metrics: nativePadLabelMetrics,
                    flickProgress: self.usesNativePadKeyFlick ? self.nativePadFlickProgress : (self.nativePadFlickedText != nil ? 1 : 0),
                    keyHeight: size.height
                )
            case let .stacked(top, bottom):
                if let flickedText = self.nativePadFlickedText {
                    Text(flickedText)
                        .font(.system(size: nativePadLabelMetrics.mainFontSize))
                        .foregroundStyle(theme.textColor.color)
                        .allowsHitTesting(false)
                } else {
                    NativePadStackedLabel(top: top, bottom: bottom, textColor: theme.textColor.color, metrics: nativePadLabelMetrics)
                }
            case .corner:
                self.cornerLabel
                    .textSize(.small)
                    .padding(.horizontal, nativePadLabelMetrics.cornerHorizontalPadding)
                    .padding(.bottom, nativePadLabelMetrics.cornerBottomPadding)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: isTrailingHalf ? .bottomTrailing : .bottomLeading)
            case .cornerText:
                self.model.label(width: size.width, theme: theme, states: variableStates, color: nil)
                    .textSize(nativePadLabelMetrics.cornerTextSize)
                    .padding(.horizontal, nativePadLabelMetrics.cornerTextHorizontalPadding)
                    .padding(.bottom, nativePadLabelMetrics.cornerTextBottomPadding)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: isTrailingHalf ? .bottomTrailing : .bottomLeading)
            case let .space(text):
                NativePadSpaceLabel(text: text, metrics: nativePadLabelMetrics)
            case .center:
                if let flickedText = self.nativePadFlickedText {
                    Text(flickedText)
                        .font(.system(size: nativePadLabelMetrics.mainFontSize))
                        .foregroundStyle(theme.textColor.color)
                        .allowsHitTesting(false)
                } else {
                    self.model.label(width: size.width, theme: theme, states: variableStates, color: nil)
                }
            }
        } else {
            self.model.label(width: size.width, theme: theme, states: variableStates, color: nil)
        }
    }

    /// 特殊キーの印。純正の iPad の削除キーは、押している間は印が塗りつぶしに替わる
    private var cornerLabel: KeyLabel<Extension> {
        if lifecycle.state.isActive && self.model.firesOnTouchDown(variableStates: variableStates) {
            return KeyLabel(.image("delete.left.fill"), width: size.width)
        }
        return self.model.label(width: size.width, theme: theme, states: variableStates, color: nil)
    }

    /// キーフリックで選ばれている字（iPad の純正の並び）
    private var nativePadFlickedText: String? {
        guard case let .flick(direction)? = flickSuggestType,
              let variation = self.flickMap()[direction],
              case let .text(text) = variation.label else {
            return nil
        }
        return text
    }

    public var body: some View {
        #if HANIWORD_DRAW_COUNT
        let _ = (HaniWordDrawCount.keys += 1)
        #endif
        let hitRect = hitRect ?? CGRect(
            x: -tabDesign.horizontalSpacing / 2,
            y: -tabDesign.verticalSpacing / 2,
            width: size.width + tabDesign.horizontalSpacing,
            height: size.height + tabDesign.verticalSpacing
        )
        KeyBackground(
            backgroundColor: keyBackgroundStyle.color,
            borderColor: theme.borderColor.color,
            borderWidth: theme.borderWidth,
            size: size,
            shadow: (
                color: theme.keyShadow?.color.color ?? .clear,
                radius: theme.keyShadow?.radius ?? 0.0,
                x: theme.keyShadow?.x ?? 0,
                y: theme.keyShadow?.y ?? 0
            ),
            blendMode: keyBackgroundStyle.blendMode,
            cornerRadius: usesNativePadMetrics ? Design.NativePadMetrics.forOrientation(variableStates.layoutContext.orientation).keyCornerRadius : 6
        )
        .modifier(KeyPressGestureModifier(
            hitSize: hitRect.size,
            hitOffset: CGSize(width: hitRect.midX - size.width / 2, height: hitRect.midY - size.height / 2),
            // 触れた位置は、先に呼ばれる flick の側で覚える (字のキーの入力は flick の onEnded で起きる)
            flick: self.recordingNativePadTouch(flickGesture),
            linear: qwertyGesture,
            onCancelled: cancelPress,
            slidesToKeyOnRelease: self.model.handlesPressLifecycle(variableStates: variableStates),
            acceptsSlideIn: usesNativePadMetrics && !self.model.usesSpecialPressedColor(variableStates: variableStates)
        ))
        .onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .global)
        } action: { [touchBox, model, variableStates] frame in
            touchBox.frame = frame
            // HaniWord: 削除キーの場所 (真上の候補を押し間違えたときの取り消しの見分け)
            if model.pressActions(variableStates: variableStates) == [.delete(1)] {
                HaniWordCandidateTap.noteDeleteKey(frame: frame)
            }
        }
        .opacity(variableStates.boolStates.isNativePadTrackpadActive ? 0.5 : 1)
        .overlay {
            self.labelView
                // トラックパッドの間はキーの字を消す（純正は約 70ms で薄れる）
                .opacity(variableStates.boolStates.isNativePadTrackpadActive ? 0 : 1)
        }
        .animation(.easeOut(duration: 0.07), value: variableStates.boolStates.isNativePadTrackpadActive)
        .overlay(alignment: .center) {
            // iPad の純正の並びでは、フリックの吹き出しを出さず、キーの中の字を替える（labelView）
            if let flickSuggestType, !self.flickMap().isEmpty, !usesNativePadMetrics {
                UnifiedFlickSuggestView<Extension>(model: model, tabDesign: tabDesign, size: size, suggestType: flickSuggestType)
            }
        }
        .overlay(alignment: .bottom) {
            if let qwertySuggestType {
                let (arr, direction) = linearVariations()
                let variationsModel = QwertyVariationsModel(arr, direction: direction)
                let baseLabel = self.model.label(width: size.width, theme: theme, states: variableStates, color: nil)
                UnifiedQwertySuggestView<Extension>(baseLabel: baseLabel, variationsModel: variationsModel, tabDesign: tabDesign, size: size, suggestType: qwertySuggestType)
            }
        }
    }
}
