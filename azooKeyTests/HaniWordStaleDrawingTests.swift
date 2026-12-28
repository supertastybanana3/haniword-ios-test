import AzooKeyUtils
@testable import KeyboardViews
import SwiftUI
import UIKit
import XCTest

/// HaniWord: 指が少し下へずれたタップを続けて打ち、変換でメインの糸が詰まっても、手を止めたあとのキーの字と候補の字が古い絵のまま残らないか。
/// 使い続けたキーボードと、同じ状態から新しく作ったキーボードを、画素で比べる (同じ状態なら同じ絵になるはず)。
/// 記録は HANIWORD_FREEZE の行、違いが出た絵は環境変数 SNAPSHOT_DIR に
@MainActor
final class HaniWordStaleDrawingTests: XCTestCase {
    private struct CandidateMock: ResultViewItemData {
        let inputable = true
        let text: String
        var label: ResultViewItemLabelStyle { .text(text) }
        #if DEBUG
        func getDebugInformation() -> String { text }
        #endif
    }

    /// 打鍵を受けて、変換の代わりにメインの糸を止め、候補を差し替える
    @MainActor private final class StallingActions: UserActionManager, @unchecked Sendable {
        /// 離した出来事の中で止める秒数 (打鍵ごとの変換)
        var stall: TimeInterval = 0
        /// 離してから 60ms あとに、別の出来事として止める秒数 (手が止まってからの変換し直し)。0 なら無し
        var lateStall: TimeInterval = 0
        private(set) var strokes = 0
        private var seed: UInt64 = 20_261_228

        private static let words = ["天気", "転機が", "電気店の前", "伝記", "☀️", "てんき", "テンキ", "転記した", "🌧️", "店", "山と川", "朝の空気", "⛰️", "音楽", "図書館で", "7月"]

        private func random(_ upper: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((seed >> 33) % UInt64(upper))
        }

        func nextCandidates() -> [any ResultViewItemData] {
            (0 ..< 6 + random(6)).map { _ in CandidateMock(text: Self.words[random(Self.words.count)]) }
        }

        override func registerActions(_ actions: [ActionType], variableStates: VariableStates) {
            strokes += 1
            if stall > 0 {
                Thread.sleep(forTimeInterval: stall)
            }
            variableStates.resultModel.setResults(nextCandidates())
            if lateStall > 0 {
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 60_000_000)
                    self.blockAndReplace(variableStates)
                }
            }
        }

        private func blockAndReplace(_ variableStates: VariableStates) {
            Thread.sleep(forTimeInterval: lateStall)
            variableStates.resultModel.setResults(nextCandidates())
        }
    }

    private struct Condition {
        var name: String
        /// 押している間に下へずれる距離 (pt)
        var drag: CGFloat
        var stall: TimeInterval = 0
        var lateStall: TimeInterval = 0
        /// 次のキーを、前のキーを離す前に押す
        var rollover = false
    }

    private let width: CGFloat = 834
    private let scale: CGFloat = 2

    // MARK: - 画面

    private func activeScene() async throws -> UIWindowScene {
        for _ in 0 ..< 100 {
            if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first(where: { $0.activationState == .foregroundActive }) {
                return scene
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        return try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first, "画面が無い")
    }

    private func makeWindow(scene: UIWindowScene, states: VariableStates, actions: UserActionManager, dark: Bool) -> UIWindow {
        let height = Design.keyboardScreenHeight(context: states.layoutContext, upsideComponent: nil)
        let root = KeyboardView<AzooKeyKeyboardViewExtension>(defaultTab: .qwerty_hira)
            .themeEnvironment(AzooKeySpecificTheme.nativePad)
            .environment(\.showMessage, false)
            .environment(\.userActionManager, actions)
            .environmentObject(states)
            .frame(width: width, height: height)
            .background(dark ? Color.black : Color.white)
            .ignoresSafeArea()
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 200, width: width, height: height)
        window.overrideUserInterfaceStyle = dark ? .dark : .light
        window.windowLevel = .alert
        window.rootViewController = UIHostingController(rootView: root)
        window.isHidden = false
        window.layoutIfNeeded()
        return window
    }

    private struct Picture {
        var image: UIImage
        var pixels: [UInt8]
        var width: Int
        var height: Int
    }

    /// 今画面に出ている絵 (描き直しを起こさない)
    private func capture(_ window: UIWindow) throws -> Picture {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.preferredRange = .standard
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
        }
        let source = try XCTUnwrap(image.cgImage)
        let (w, h) = (source.width, source.height)
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        pixels.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            context?.draw(source, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return Picture(image: image, pixels: pixels, width: w, height: h)
    }

    private func save(_ picture: Picture, name: String) {
        guard let data = picture.image.pngData() else {
            return
        }
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let directory = ProcessInfo.processInfo.environment["SNAPSHOT_DIR"], !directory.isEmpty {
            try? data.write(to: URL(fileURLWithPath: directory).appendingPathComponent("freeze_\(name).png"))
        }
    }

    // MARK: - キー

    @available(iOS 27.0, *)
    private func surfaces(in view: UIView) -> [ImmediateKeyGesture.TouchSurface] {
        view.subviews.flatMap { child in
            (child as? ImmediateKeyGesture.TouchSurface).map { [$0] } ?? surfaces(in: child)
        }
    }

    /// 字のキー (下へ引くと上の字が入るキー) を、上の段の左から
    @available(iOS 27.0, *)
    private func letterKeys(_ window: UIWindow) -> [(surface: ImmediateKeyGesture.TouchSurface, frame: CGRect)] {
        let keys = surfaces(in: window)
            .filter(\.recognizer.acceptsSlideIn)
            .map { (surface: $0, frame: $0.convert($0.bounds, to: window)) }
        let widths = keys.map(\.frame.width).sorted()
        guard !widths.isEmpty else {
            return []
        }
        let median = widths[widths.count / 2]
        return keys
            .filter { abs($0.frame.width - median) < median * 0.3 }
            .sorted { abs($0.frame.minY - $1.frame.minY) > 10 ? $0.frame.minY < $1.frame.minY : $0.frame.minX < $1.frame.minX }
    }

    @available(iOS 27.0, *)
    private func touch(_ key: (surface: ImmediateKeyGesture.TouchSurface, frame: CGRect), dy: CGFloat) {
        let start = CGPoint(x: key.frame.midX, y: key.frame.midY)
        key.surface.recognizer.onChanged?(KeyPressValue(time: Date(), startLocation: start, location: CGPoint(x: start.x, y: start.y + dy), fromKeyCenter: CGPoint(x: 0, y: dy)))
    }

    private func pause(_ milliseconds: UInt64) async throws {
        try await Task.sleep(nanoseconds: milliseconds * 1_000_000)
    }

    // MARK: - 比べる

    private struct Difference {
        /// 字が違うキーの番号
        var keys: [Int] = []
        /// 候補欄で違う画素の数
        var barPixels = 0
        var isEmpty: Bool { keys.isEmpty && barPixels == 0 }
    }

    private func difference(_ a: Picture, _ b: Picture, keys: [CGRect]) -> Difference {
        guard a.width == b.width, a.height == b.height else {
            XCTFail("絵の大きさが違う")
            return Difference()
        }
        func count(_ rect: CGRect) -> Int {
            let x0 = max(0, Int(rect.minX * scale)), x1 = min(a.width, Int(rect.maxX * scale))
            let y0 = max(0, Int(rect.minY * scale)), y1 = min(a.height, Int(rect.maxY * scale))
            var total = 0
            for y in y0 ..< max(y0, y1) {
                for x in x0 ..< max(x0, x1) {
                    let index = (y * a.width + x) * 4
                    for channel in 0 ..< 3 where abs(Int(a.pixels[index + channel]) - Int(b.pixels[index + channel])) > 40 {
                        total += 1
                        break
                    }
                }
            }
            return total
        }
        var result = Difference()
        result.keys = keys.indices.filter { count(keys[$0]) > 12 }
        let top = keys.map(\.minY).min() ?? 0
        let bar = count(CGRect(x: 0, y: 0, width: width, height: top))
        result.barPixels = bar > 12 ? bar : 0
        return result
    }

    /// 同じ状態から新しく作ったキーボードの絵
    private func referencePicture(scene: UIWindowScene, states: VariableStates, dark: Bool) async throws -> Picture {
        let window = makeWindow(scene: scene, states: states, actions: UserActionManager(), dark: dark)
        try await pause(500)
        let picture = try capture(window)
        window.isHidden = true
        window.rootViewController = nil
        return picture
    }

    @available(iOS 27.0, *)
    private func run(_ condition: Condition, bursts: Int, dark: Bool) async throws -> (keys: Int, bars: Int) {
        let scene = try await activeScene()
        let suite = "HaniWordStaleDrawingTests.\(UUID().uuidString)"
        let states = VariableStates(
            interfaceWidth: width,
            orientation: .vertical,
            clipboardHistoryManagerConfig: ClipboardHistoryManagerConfig(),
            tabManagerConfig: TabManagerConfig(),
            userDefaults: try XCTUnwrap(UserDefaults(suiteName: suite)),
            layoutIdiom: .pad
        )
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        states.setTabForPreview(.qwerty_hira)
        let actions = StallingActions()
        actions.stall = condition.stall
        actions.lateStall = condition.lateStall
        let window = makeWindow(scene: scene, states: states, actions: actions, dark: dark)
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        try await pause(800)
        let keys = letterKeys(window)
        let frames = keys.map(\.frame)
        XCTAssertGreaterThanOrEqual(keys.count, 26, "字のキーが拾えない")
        guard keys.count >= 26 else {
            return (0, 0)
        }

        // 比べ方の確かめ: 打つ前は同じ絵、引いている途中のキーと、片方だけ候補を替えた欄は違う絵
        let before = difference(try capture(window), try await referencePicture(scene: scene, states: states, dark: dark), keys: frames)
        XCTAssertTrue(before.isEmpty, "\(condition.name): 打つ前から違う \(before)")
        touch(keys[4], dy: 0)
        touch(keys[4], dy: 30)
        try await pause(300)
        let pulled = difference(try capture(window), try await referencePicture(scene: scene, states: states, dark: dark), keys: frames)
        XCTAssertTrue(pulled.keys.contains(4), "\(condition.name): 引いている途中のキーの違いが拾えない \(pulled)")
        let empty = try capture(window)
        keys[4].surface.recognizer.onEnded?()
        try await pause(1000)
        XCTAssertGreaterThan(difference(try capture(window), empty, keys: frames).barPixels, 0, "\(condition.name): 候補の違いが拾えない")

        var seed: UInt64 = 7
        func random(_ upper: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((seed >> 33) % UInt64(upper))
        }
        var staleKeys = 0
        var staleBars = 0
        for burst in 0 ..< bursts {
            // 2 回に 1 回は、確定したあとのように候補の無い所から打ち始める (候補欄が出る時の動きも重なる)
            if burst % 2 == 1 {
                states.resultModel.setResults([])
                try await pause(400)
            }
            var held: Int?
            for _ in 0 ..< 8 {
                var index = random(keys.count)
                while index == held {
                    index = random(keys.count)
                }
                touch(keys[index], dy: 0)
                try await pause(16)
                if let previous = held {
                    keys[previous].surface.recognizer.onEnded?()
                    held = nil
                    try await pause(8)
                }
                for step in 1 ... 3 {
                    touch(keys[index], dy: condition.drag * CGFloat(step) / 3)
                    try await pause(12)
                }
                if condition.rollover {
                    held = index
                } else {
                    keys[index].surface.recognizer.onEnded?()
                }
                try await pause(UInt64(20 + random(100)))
            }
            if let previous = held {
                keys[previous].surface.recognizer.onEnded?()
            }
            try await pause(1200)
            let used = try capture(window)
            let reference = try await referencePicture(scene: scene, states: states, dark: dark)
            let found = difference(used, reference, keys: frames)
            guard !found.isEmpty else {
                continue
            }
            staleKeys += found.keys.count
            staleBars += found.barPixels > 0 ? 1 : 0
            // もう 2 秒待っても残るか
            try await pause(2000)
            let later = difference(try capture(window), reference, keys: frames)
            print("HANIWORD_FREEZE \(condition.name) burst=\(burst) keys=\(found.keys) bar=\(found.barPixels) later_keys=\(later.keys) later_bar=\(later.barPixels)")
            if staleKeys + staleBars <= 6 {
                save(used, name: "\(condition.name)_\(burst)_used")
                save(reference, name: "\(condition.name)_\(burst)_new")
            }
        }
        print("HANIWORD_FREEZE total \(condition.name) bursts=\(bursts) strokes=\(actions.strokes) stale_keys=\(staleKeys) stale_bars=\(staleBars)")
        save(try capture(window), name: "\(condition.name)_end")
        return (staleKeys, staleBars)
    }

    private func check(_ condition: Condition, bursts: Int = 30, dark: Bool = false) async throws {
        guard #available(iOS 27.0, *) else { throw XCTSkip("指を直に受ける道は iOS 27 から") }
        let result = try await run(condition, bursts: bursts, dark: dark)
        XCTAssertEqual(result.keys, 0, "\(condition.name): キーの字が古い絵のまま残った")
        XCTAssertEqual(result.bars, 0, "\(condition.name): 候補が古い絵のまま残った")
    }

    func testStraightTaps() async throws {
        try await check(Condition(name: "tap", drag: 0))
    }

    func testStraightTapsWithStall() async throws {
        try await check(Condition(name: "tap_stall", drag: 0, stall: 0.2))
    }

    func testSlightDrag() async throws {
        try await check(Condition(name: "drag", drag: 8))
    }

    func testSlightDragWithStall() async throws {
        try await check(Condition(name: "drag_stall", drag: 8, stall: 0.2))
    }

    func testSlightDragWithLateStall() async throws {
        try await check(Condition(name: "drag_late", drag: 8, stall: 0.1, lateStall: 0.15), dark: true)
    }

    func testDeepDragRollover() async throws {
        try await check(Condition(name: "deep_rollover", drag: 24, stall: 0.3, rollover: true))
    }

    func testFlickWithStall() async throws {
        try await check(Condition(name: "flick_stall", drag: 60, stall: 0.2), dark: true)
    }
}
