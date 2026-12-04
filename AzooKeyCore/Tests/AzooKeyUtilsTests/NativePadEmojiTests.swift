import AzooKeyUtils
import KanaKanjiConverterModule
import KeyboardExtensionUtils
@testable import KeyboardViews
import SwiftUI
import UIKit
import XCTest

/// HaniWord: iPad の絵文字の面と、絵文字の検索欄に字が入るまでの道をシミュレーターで確かめる。
/// 絵は SNAPSHOT_DIR に PNG で残し (成否は判定しない)、検索欄の道は HANIWORD_EMOJI の行に記録して判定する。
@MainActor
final class NativePadEmojiTests: XCTestCase {
    private let portraitWidth: CGFloat = 834
    private let topMargin: CGFloat = 40

    /// リポジトリの根 (このファイルは AzooKeyCore/Tests/AzooKeyUtilsTests にある)
    nonisolated private static var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    nonisolated private static func emojiFile(_ name: String) -> URL {
        repositoryRoot.appendingPathComponent("azooKey_emoji_dictionary_storage/EmojiDictionary/\(name)", isDirectory: false)
    }

    /// キーボードの拡張の操作の代わり。押された操作と、文字を入れる先の切り替えを記録し、入れる先を DisplayedTextManager に渡す
    private final class RecordingActionManager: UserActionManager, @unchecked Sendable {
        var actions: [ActionType] = []
        var proxyEvents: [String] = []
        var displayedTextManager: DisplayedTextManager?

        override func registerAction(_ action: ActionType, variableStates: VariableStates) {
            actions.append(action)
        }

        override func registerActions(_ actions: [ActionType], variableStates: VariableStates) {
            self.actions += actions
        }

        override func setTextDocumentProxy(_ proxy: AnyTextDocumentProxy) {
            switch proxy {
            case let .ikTextFieldProxy(_, value):
                proxyEvents.append(value == nil ? "ik(nil)" : "ik(set)")
            case let .preference(preference):
                proxyEvents.append(preference == .ikTextField ? "pref(ik)" : "pref(main)")
            case .mainProxy:
                proxyEvents.append("main")
            }
            displayedTextManager?.setTextDocumentProxy(proxy)
        }

        var searchQueries: [String] {
            actions.compactMap {
                if case let .setSearchQuery(query, _) = $0 {
                    return query
                }
                return nil
            }
        }
    }

    /// ホストのアプリの入力欄の代わり
    private final class HostProxy: NSObject, UITextDocumentProxy {
        private(set) var committedText = ""
        private(set) var markedText: String?
        var documentIdentifier = UUID()
        var documentInputMode: UITextInputMode? { nil }
        var selectedText: String? { nil }
        var hasText: Bool { !committedText.isEmpty || markedText != nil }
        var documentContextBeforeInput: String? { committedText + (markedText ?? "") }
        var documentContextAfterInput: String? { "" }
        func insertText(_ text: String) {
            markedText = nil
            committedText += text
        }
        func deleteBackward() {
            if markedText != nil {
                markedText = nil
            } else if !committedText.isEmpty {
                committedText.removeLast()
            }
        }
        func adjustTextPosition(byCharacterOffset offset: Int) {}
        func setMarkedText(_ markedText: String, selectedRange: NSRange) {
            self.markedText = markedText
        }
        func unmarkText() {
            if let markedText {
                committedText += markedText
                self.markedText = nil
            }
        }
    }

    private func makeStates(tab: KeyboardTab.ExistentialTab) -> VariableStates {
        let states = VariableStates(
            interfaceWidth: portraitWidth,
            orientation: .vertical,
            clipboardHistoryManagerConfig: ClipboardHistoryManagerConfig(),
            tabManagerConfig: TabManagerConfig(),
            userDefaults: UserDefaults(suiteName: "NativePadEmojiTests.\(UUID().uuidString)")!,
            layoutIdiom: .pad
        )
        states.setTabForPreview(tab)
        return states
    }

    /// 窓に載せて描き、PNG に残す。窓は返す (描いたあとも中を調べるため)
    private func host(
        states: VariableStates,
        tab: KeyboardTab.ExistentialTab,
        action: UserActionManager,
        name: String?
    ) async throws -> (UIWindow, UIViewController) {
        let keyboardHeight = Design.keyboardScreenHeight(context: states.layoutContext, upsideComponent: states.upsideComponent)
        let totalHeight = keyboardHeight + topMargin
        let root = VStack(spacing: 0) {
            Spacer(minLength: 0)
            KeyboardView<AzooKeyKeyboardViewExtension>(defaultTab: tab)
                .themeEnvironment(AzooKeySpecificTheme.nativePad)
                .environment(\.showMessage, false)
                .environment(\.userActionManager, action)
                .environmentObject(states)
        }
        .frame(width: portraitWidth, height: totalHeight)
        .background(Color.white)

        let controller = UIHostingController(rootView: root)
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window: UIWindow = if let scene {
            UIWindow(windowScene: scene)
        } else {
            UIWindow(frame: .zero)
        }
        window.frame = CGRect(x: 0, y: 0, width: portraitWidth, height: totalHeight)
        window.overrideUserInterfaceStyle = .light
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.view.frame = window.bounds
        controller.view.layoutIfNeeded()
        try await Task.sleep(nanoseconds: 800_000_000)
        controller.view.layoutIfNeeded()
        if let name {
            try snapshot(controller.view, name: name)
            // 窓に載せずに描く形も残す (この版のシミュレーターでは窓の描き写しが透明になることがある。UIKit の部品は描かれない)
            let renderer = ImageRenderer(content: root.environment(\.colorScheme, .light))
            renderer.scale = 2
            if let rendered = renderer.uiImage?.pngData() {
                try save(rendered, name: name + "_renderer")
            }
        }
        return (window, controller)
    }

    private func snapshot(_ view: UIView, name: String) throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let image = UIGraphicsImageRenderer(bounds: view.bounds, format: format).image { _ in
            _ = view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
        }
        try save(try XCTUnwrap(image.pngData()), name: name)
        // 層を直に描く形も残す (窓の描き写しが透明になるときのため)
        let layerImage = UIGraphicsImageRenderer(bounds: view.bounds, format: format).image { context in
            view.layer.render(in: context.cgContext)
        }
        try save(try XCTUnwrap(layerImage.pngData()), name: name + "_layer")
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

    private func findSearchTextField(in view: UIView) -> UISearchTextField? {
        if let field = view as? UISearchTextField {
            return field
        }
        for subview in view.subviews {
            if let field = findSearchTextField(in: subview) {
                return field
            }
        }
        return nil
    }

    private func log(_ text: String) {
        print("HANIWORD_EMOJI " + text)
    }

    /// 絵文字の面 (下の段の ☺ で開く面) に絵文字が並ぶか
    func testRenderEmojiTab() async throws {
        let genreFile = Self.emojiFile("emoji_genre_E17.0.txt")
        log("genre file exists=\(FileManager.default.fileExists(atPath: genreFile.path))")
        EmojiTabResources.genreFileURLOverride = genreFile
        defer { EmojiTabResources.genreFileURLOverride = nil }
        let tab: KeyboardTab.ExistentialTab = .special(.emoji)
        let states = makeStates(tab: tab)
        let counts = EmojiTab<AzooKeyKeyboardViewExtension>.emojiCountsForTesting(keyboardInternalSettingManager: states.keyboardInternalSettingManager)
        log("emoji tab counts=\(counts.sorted { $0.key < $1.key })")
        XCTAssertGreaterThan(counts.values.reduce(0, +), 1000, "絵文字の面に絵文字が並ばない")
        let action = RecordingActionManager()
        let (window, _) = try await host(states: states, tab: tab, action: action, name: "pad_emoji_light")
        window.isHidden = true
    }

    /// 絵文字の面の上の帯の検索欄を押したとき、指を受けるのは何か (UIKit の入力欄が受けると、SwiftUI の押した動作の前に入力欄が編集を始める)
    func testEmojiTabSearchBarTapTarget() async throws {
        EmojiTabResources.genreFileURLOverride = Self.emojiFile("emoji_genre_E17.0.txt")
        defer { EmojiTabResources.genreFileURLOverride = nil }
        let tab: KeyboardTab.ExistentialTab = .special(.emoji)
        let states = makeStates(tab: tab)
        let action = RecordingActionManager()
        let (window, controller) = try await host(states: states, tab: tab, action: action, name: nil)
        defer { window.isHidden = true }
        if let field = findSearchTextField(in: controller.view) {
            let center = field.convert(CGPoint(x: field.bounds.midX, y: field.bounds.midY), to: window)
            var chain: [String] = []
            var hit = window.hitTest(center, with: nil)
            while let view = hit, chain.count < 4 {
                chain.append(String(describing: type(of: view)))
                hit = view.superview
            }
            log("emoji tab search bar: UIKit field present, hitTest=\(chain) firstResponder=\(field.isFirstResponder) proxyEvents=\(action.proxyEvents)")
        } else {
            log("emoji tab search bar: no UIKit field (SwiftUI button) proxyEvents=\(action.proxyEvents)")
        }
    }

    /// 絵文字の検索欄を出した形 (日本語の面の上に検索欄)
    func testRenderEmojiSearch() async throws {
        let tab: KeyboardTab.ExistentialTab = .qwerty_hira
        let states = makeStates(tab: tab)
        states.upsideComponent = .search([.emoji])
        let action = RecordingActionManager()
        let (window, _) = try await host(states: states, tab: tab, action: action, name: "pad_emoji_search")
        window.isHidden = true
    }

    /// 検索欄を出し、キーボードが打った字 (未確定の字・ライブ変換の字) が検索欄に入って、検索の問い合わせになるか
    func testSearchFieldReceivesComposingText() async throws {
        let tab: KeyboardTab.ExistentialTab = .qwerty_hira
        let states = makeStates(tab: tab)
        states.upsideComponent = .search([.emoji])
        let action = RecordingActionManager()
        let displayed = DisplayedTextManager(isLiveConversionEnabled: true, isMarkedTextEnabled: true)
        let hostProxy = HostProxy()
        displayed.setTextDocumentProxy(.mainProxy(hostProxy))
        action.displayedTextManager = displayed
        let (window, controller) = try await host(states: states, tab: tab, action: action, name: nil)
        defer { window.isHidden = true }

        let field = try XCTUnwrap(findSearchTextField(in: controller.view), "検索欄が見つからない")
        log("after appear: firstResponder=\(field.isFirstResponder) proxyEvents=\(action.proxyEvents)")

        // ローマ字で n e k o と打ったときの、キーボードの未確定の字 (ライブ変換なし)
        var composing = ComposingText()
        for key in "neko" {
            composing.insertAtCursorPosition(String(key), inputStyle: .roman2kana)
            displayed.updateComposingText(composingText: composing, newLiveConversionText: nil)
            try await Task.sleep(nanoseconds: 100_000_000)
            log("typed=\(composing.convertTarget) field=\(field.text ?? "nil") host=\(hostProxy.committedText)|\(hostProxy.markedText ?? "") queries=\(action.searchQueries)")
        }
        try snapshot(controller.view, name: "pad_emoji_search_typed")
        XCTAssertEqual(field.text, "ねこ", "キーボードの字が検索欄に入っていない")
        XCTAssertEqual(hostProxy.committedText + (hostProxy.markedText ?? ""), "", "キーボードの字がホストの入力欄に入った")
        XCTAssertEqual(action.searchQueries.last, "ねこ", "検索の問い合わせが出ていない")

        // ライブ変換で漢字になったとき (検索欄には変換した字が入る)
        displayed.updateComposingText(composingText: composing, newLiveConversionText: "猫")
        try await Task.sleep(nanoseconds: 100_000_000)
        log("live conversion: field=\(field.text ?? "nil") queries=\(action.searchQueries)")

        // 検索の表 (絵文字の一覧) で引いた結果
        let allFile = Self.emojiFile("emoji_all_E17.0.txt")
        let replacer = TextReplacer { allFile }
        for query in ["ね", "ねこ", "猫", "ねk", "わらい", "笑い", "はーと", "ハート"] {
            let results = replacer.getSearchResult(query: query, target: [.emoji])
            log("lookup query=\(query) count=\(results.count) first=\(results.prefix(5).map(\.text).joined())")
        }
    }
}
