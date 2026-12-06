import AzooKeyUtils
@testable import KeyboardViews
import SwiftUI
import UIKit
import XCTest

/// iPad（縦・横）の純正に寄せたキーボードを描いて PNG に残す。
/// 実機に入れる前に、純正の画面の取り込みと並べて寸法と色を確かめるためのもの（成否は判定しない）。
/// 環境変数 SNAPSHOT_DIR があれば、そこに PNG を書く（xcodebuild では TEST_RUNNER_SNAPSHOT_DIR で渡す）。
@MainActor
final class NativePadSnapshotTests: XCTestCase {
    /// 11 インチ iPad Pro の縦の幅（pt）
    private let portraitWidth: CGFloat = 834
    /// 11 インチ iPad Pro の横の幅（pt）
    private let landscapeWidth: CGFloat = 1210
    /// キーボードの上に残す本文の代わりの白い余白（pt）
    private let topMargin: CGFloat = 40

    /// 候補欄を描くための候補
    private struct CandidateMock: ResultViewItemData {
        let inputable = true
        let text: String
        var label: ResultViewItemLabelStyle { .text(text) }
        #if DEBUG
        func getDebugInformation() -> String { text }
        #endif
    }

    /// 候補の前の番号 (頭の 5 つに 1〜5、続く 4 つに薄い 6〜9)
    private static let sampleNumbers: [Int: ResultNumberLabel] = Dictionary(uniqueKeysWithValues: (0..<9).map { ($0, ResultNumberLabel(number: $0 + 1, dimmed: $0 >= 5)) })

    /// 候補欄に並べる自作の候補 (同じ読みの語)
    private static let sampleCandidates: [any ResultViewItemData] = ["天気", "転機", "電気", "伝記", "天機", "てんき", "テンキ", "転記", "店気", "添記"].map { CandidateMock(text: $0) }

    private func render(
        tab: KeyboardTab.ExistentialTab,
        style: UIUserInterfaceStyle,
        name: String,
        orientation: KeyboardOrientation = .vertical,
        expandedResults: Bool = false,
        configure: (VariableStates) -> Void = { _ in }
    ) async throws {
        let width = orientation == .vertical ? portraitWidth : landscapeWidth
        let states = VariableStates(
            interfaceWidth: width,
            orientation: orientation,
            clipboardHistoryManagerConfig: ClipboardHistoryManagerConfig(),
            tabManagerConfig: TabManagerConfig(),
            userDefaults: UserDefaults(suiteName: "NativePadSnapshotTests.\(UUID().uuidString)")!,
            layoutIdiom: .pad
        )
        states.setTabForPreview(tab)
        configure(states)
        let keyboardHeight = Design.keyboardScreenHeight(context: states.layoutContext, upsideComponent: nil)
        let totalHeight = keyboardHeight + topMargin
        let root = VStack(spacing: 0) {
            Spacer(minLength: 0)
            if expandedResults {
                // 候補を広げた一覧 (KeyboardView の中の広げた形と同じ部品)
                ExpandedResultView<AzooKeyKeyboardViewExtension>(isResultViewExpanded: .constant(true))
                    .themeEnvironment(AzooKeySpecificTheme.nativePad)
                    .environmentObject(states)
            } else {
                KeyboardView<AzooKeyKeyboardViewExtension>(defaultTab: tab)
                    .themeEnvironment(AzooKeySpecificTheme.nativePad)
                    .environment(\.showMessage, false)
                    .environmentObject(states)
            }
        }
        .frame(width: width, height: totalHeight)
        .background(style == .dark ? Color.black : Color.white)

        let controller = UIHostingController(rootView: root)
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window: UIWindow
        if let scene {
            window = UIWindow(windowScene: scene)
        } else {
            window = UIWindow(frame: .zero)
        }
        window.frame = CGRect(x: 0, y: 0, width: width, height: totalHeight)
        window.overrideUserInterfaceStyle = style
        window.rootViewController = controller
        window.isHidden = false
        controller.view.frame = window.bounds
        controller.view.layoutIfNeeded()
        try await Task.sleep(nanoseconds: 600_000_000)
        controller.view.layoutIfNeeded()

        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let image = UIGraphicsImageRenderer(bounds: controller.view.bounds, format: format).image { _ in
            _ = controller.view.drawHierarchy(in: controller.view.bounds, afterScreenUpdates: true)
        }
        // 候補欄の写しは層から描く形も残す (横に送る一覧の中身は層から描くと出る)
        let layerImage = expandedResults || states.resultModel.displayState != .nothing ? UIGraphicsImageRenderer(bounds: controller.view.bounds, format: format).image { context in
            controller.view.layer.render(in: context.cgContext)
        } : nil
        window.isHidden = true
        window.rootViewController = nil

        try save(try XCTUnwrap(image.pngData()), name: name)
        if let layerImage {
            try save(try XCTUnwrap(layerImage.pngData()), name: name + "_layer")
        }

        // 窓に載せずに描く形も残す（UIKit の部品は描かれない）
        let renderer = ImageRenderer(content: root.environment(\.colorScheme, style == .dark ? .dark : .light))
        renderer.scale = 2
        if let rendered = renderer.uiImage?.pngData() {
            try save(rendered, name: name + "_renderer")
        }
    }

    private func save(_ data: Data, name: String) throws {
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let directory = ProcessInfo.processInfo.environment["SNAPSHOT_DIR"], !directory.isEmpty {
            try data.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png"))
        }
    }

    func testRenderNativePadKeyboards() async throws {
        try await render(tab: .qwerty_hira, style: .light, name: "pad_hira_light")
        try await render(tab: .qwerty_hira, style: .dark, name: "pad_hira_dark")
        try await render(tab: .qwerty_abc, style: .light, name: "pad_abc_light")
        try await render(tab: .qwerty_numbers, style: .light, name: "pad_numbers_light")
        try await render(tab: .qwerty_symbols, style: .light, name: "pad_symbols_light")
        try await render(tab: .qwerty_hira, style: .light, name: "pad_hira_trackpad") { states in
            states.boolStates.isNativePadTrackpadActive = true
        }
        // HaniWord: shift の 1 回押し (塗った矢印) と固定 (下線つき)。純正の英語の shift は kb_v09_en_shift.png
        try await render(tab: .qwerty_abc, style: .light, name: "pad_abc_shift") { states in
            states.boolStates.isShifted = true
        }
        try await render(tab: .qwerty_abc, style: .light, name: "pad_abc_capslock") { states in
            states.boolStates.isCapsLocked = true
        }
        try await render(tab: .qwerty_hira, style: .light, name: "pad_hira_shift") { states in
            states.boolStates.isShifted = true
        }
        // 候補欄: 変換の候補 (広げるボタンつき)・予測 (タブバーのボタンつき)・広げた一覧
        try await render(tab: .qwerty_hira, style: .light, name: "pad_hira_results") { states in
            states.resultModel.setResults(Self.sampleCandidates)
        }
        try await render(tab: .qwerty_hira, style: .light, name: "pad_hira_predictions") { states in
            states.resultModel.setPredictionResults(Self.sampleCandidates)
        }
        try await render(tab: .qwerty_abc, style: .light, name: "pad_abc_results") { states in
            states.resultModel.setResults(Self.sampleCandidates)
        }
        try await render(tab: .qwerty_hira, style: .light, name: "pad_hira_expanded", expandedResults: true) { states in
            states.resultModel.setResults(Self.sampleCandidates)
        }
        // 番号つきの候補 (1〜5 と、薄い 6〜9)。1 段目の左のキーで切り替えた配列で
        try await render(tab: .qwerty_hira, style: .light, name: "pad_hira_numbered") { states in
            states.boolStates.isModeK = true
            states.resultModel.setResults(Self.sampleCandidates, numberLabels: Self.sampleNumbers)
        }
        try await render(tab: .qwerty_hira, style: .dark, name: "pad_hira_numbered_dark") { states in
            states.boolStates.isModeK = true
            states.resultModel.setResults(Self.sampleCandidates, numberLabels: Self.sampleNumbers)
        }
        try await render(tab: .qwerty_hira, style: .light, name: "pad_hira_numbered_expanded", expandedResults: true) { states in
            states.resultModel.setResults(Self.sampleCandidates, numberLabels: Self.sampleNumbers)
        }
    }

    func testRenderNativePadKeyboardsLandscape() async throws {
        try await render(tab: .qwerty_hira, style: .light, name: "padL_hira_light", orientation: .horizontal)
        try await render(tab: .qwerty_hira, style: .dark, name: "padL_hira_dark", orientation: .horizontal)
        try await render(tab: .qwerty_abc, style: .light, name: "padL_abc_light", orientation: .horizontal)
        try await render(tab: .qwerty_numbers, style: .light, name: "padL_numbers_light", orientation: .horizontal)
        try await render(tab: .qwerty_symbols, style: .light, name: "padL_symbols_light", orientation: .horizontal)
        try await render(tab: .qwerty_hira, style: .light, name: "padL_hira_results", orientation: .horizontal) { states in
            states.resultModel.setResults(Self.sampleCandidates)
        }
        try await render(tab: .qwerty_hira, style: .light, name: "padL_hira_predictions", orientation: .horizontal) { states in
            states.resultModel.setPredictionResults(Self.sampleCandidates)
        }
        try await render(tab: .qwerty_hira, style: .light, name: "padL_hira_expanded", orientation: .horizontal, expandedResults: true) { states in
            states.resultModel.setResults(Self.sampleCandidates)
        }
        try await render(tab: .qwerty_hira, style: .light, name: "padL_hira_numbered", orientation: .horizontal) { states in
            states.boolStates.isModeK = true
            states.resultModel.setResults(Self.sampleCandidates, numberLabels: Self.sampleNumbers)
        }
    }
}
