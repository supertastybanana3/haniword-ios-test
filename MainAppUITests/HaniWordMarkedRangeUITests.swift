import UIKit
import XCTest

/// HaniWord: 本物のキーボード (拡張) を入れたシミュレーターで、前後に字がある所へ打ったときの下線 (marked text) の範囲を見る。
/// 入力欄は MainApp の試験用の欄 (組み立ての条件 HANIWORD_TEXT_PROBE、起動の引数 -HaniWordTextProbe)。
/// キーの位置は画面の絵から白いキーの板を拾って決める。記録は HANIWORD_E2E の行、絵は環境変数 SNAPSHOT_DIR に
@MainActor
final class HaniWordMarkedRangeUITests: XCTestCase {
    private static let before = "あいうえお。"
    private static let after = "かきくけこ。さしすせそ。"
    private static let secondLine = "なにぬねの。"
    private static let document = before + after + "\n" + secondLine

    private struct ProbeState {
        var raw: String
        var marked: (start: Int, length: Int)?
        var keyboard: CGRect = .zero
        var tap: CGPoint?
        var first = false
        var markedText = ""
        var text = ""

        init(_ raw: String) {
            self.raw = raw
            func token(_ name: String) -> String? {
                guard let range = raw.range(of: name + "=") else {
                    return nil
                }
                let rest = raw[range.upperBound...]
                return String(rest.prefix { $0 != " " })
            }
            func pair(_ value: String?) -> (Int, Int)? {
                guard let value, value != "none" else {
                    return nil
                }
                let parts = value.split(separator: "+").compactMap { Int($0) }
                return parts.count == 2 ? (parts[0], parts[1]) : nil
            }
            self.marked = pair(token("marked")).map { (start: $0.0, length: $0.1) }
            if let kb = token("kb")?.split(separator: ",").compactMap({ Double($0) }), kb.count == 4 {
                self.keyboard = CGRect(x: kb[0], y: kb[1], width: kb[2], height: kb[3])
            }
            if let tap = token("tap")?.split(separator: ",").compactMap({ Double($0) }), tap.count == 2 {
                self.tap = CGPoint(x: tap[0], y: tap[1])
            }
            self.first = token("first") == "1"
            if let m = raw.range(of: " mtext="), let t = raw.range(of: " text=", range: m.upperBound..<raw.endIndex) {
                self.markedText = String(raw[m.upperBound..<t.lowerBound]).replacingOccurrences(of: "⏎", with: "\n")
                self.text = String(raw[t.upperBound...]).replacingOccurrences(of: "⏎", with: "\n")
            }
        }
    }

    override func setUp() async throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
    }

    // MARK: - 道具

    private func launch(mode: String, cursor: Int, tapOffset: Int? = nil, live: Bool? = nil, document: String = HaniWordMarkedRangeUITests.document) -> XCUIApplication {
        let app = XCUIApplication()
        var arguments = ["-HaniWordTextProbe", mode, "-HaniWordTextProbeText", document.replacingOccurrences(of: "\n", with: "⏎"), "-HaniWordTextProbeCursor", "\(cursor)"]
        if let tapOffset {
            arguments += ["-HaniWordTextProbeTapOffset", "\(tapOffset)"]
        }
        if let live {
            arguments += ["-HaniWordTextProbeLive", live ? "1" : "0"]
        }
        app.launchArguments = arguments
        app.launch()
        return app
    }

    private func state(_ app: XCUIApplication) -> ProbeState {
        let label = app.staticTexts["probe-state"]
        guard label.waitForExistence(timeout: 5) else {
            return ProbeState("missing")
        }
        return ProbeState(label.label)
    }

    /// 札が 0.6 秒変わらなくなるまで待つ (キーボードからの知らせは遅れて届く)
    private func stableState(_ app: XCUIApplication, timeout: TimeInterval = 6) -> ProbeState {
        let start = Date()
        var last = state(app)
        var lastChange = Date()
        while Date().timeIntervalSince(start) < timeout {
            Thread.sleep(forTimeInterval: 0.2)
            let now = state(app)
            if now.raw != last.raw {
                last = now
                lastChange = Date()
            } else if Date().timeIntervalSince(lastChange) >= 0.6 {
                break
            }
        }
        return last
    }

    private func history(_ app: XCUIApplication) -> String {
        app.staticTexts["probe-history"].label
    }

    private func tap(_ app: XCUIApplication, _ point: CGPoint) {
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: point.x, dy: point.y)).tap()
    }

    private func snapshot(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let directory = ProcessInfo.processInfo.environment["SNAPSHOT_DIR"], !directory.isEmpty {
            try? shot.pngRepresentation.write(to: URL(fileURLWithPath: directory).appendingPathComponent("e2e_\(name).png"))
        }
    }

    private func log(_ scenario: String, _ step: String, _ state: ProbeState) {
        print("HANIWORD_E2E \(scenario) \(step) \(state.raw.replacingOccurrences(of: "\n", with: "⏎"))")
    }

    // MARK: - キーの位置 (画面の絵の白い板)

    private struct KeyBox {
        var center: CGPoint
        var size: CGSize
    }

    /// キーボードの枠の中の白い板を拾って、段ごとに左から並べる (点の単位)
    private func detectKeyRows(_ app: XCUIApplication, keyboard: CGRect) -> [[KeyBox]] {
        let shot = XCUIScreen.main.screenshot()
        guard let image = shot.image.cgImage else {
            return []
        }
        let scale = CGFloat(image.width) / max(app.frame.width, 1)
        let area = keyboard.height > 50 ? keyboard : CGRect(x: 0, y: app.frame.height * 0.5, width: app.frame.width, height: app.frame.height * 0.5)
        let y0 = max(0, Int(area.minY * scale))
        let y1 = min(image.height, Int(area.maxY * scale))
        let width = image.width
        let height = y1 - y0
        guard height > 10, let cropped = image.cropping(to: CGRect(x: 0, y: y0, width: width, height: height)) else {
            return []
        }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                return false
            }
            context.draw(cropped, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else {
            return []
        }
        var white = [Bool](repeating: false, count: width * height)
        for index in 0 ..< width * height {
            let r = pixels[index * 4], g = pixels[index * 4 + 1], b = pixels[index * 4 + 2]
            white[index] = min(r, min(g, b)) >= 248
        }
        var seen = [Bool](repeating: false, count: width * height)
        var boxes: [KeyBox] = []
        let minSide = Int(22 * scale)
        for startIndex in 0 ..< width * height where white[startIndex] && !seen[startIndex] {
            var stack = [startIndex]
            seen[startIndex] = true
            var count = 0
            var minX = Int.max, maxX = 0, minY = Int.max, maxY = 0
            while let index = stack.popLast() {
                count += 1
                let x = index % width, y = index / width
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                for next in [x > 0 ? index - 1 : -1, x < width - 1 ? index + 1 : -1, y > 0 ? index - width : -1, y < height - 1 ? index + width : -1] where next >= 0 && white[next] && !seen[next] {
                    seen[next] = true
                    stack.append(next)
                }
            }
            let w = maxX - minX + 1, h = maxY - minY + 1
            guard w >= minSide, h >= minSide, Double(count) >= 0.6 * Double(w * h), h < Int(120 * scale) else {
                continue
            }
            boxes.append(KeyBox(
                center: CGPoint(x: CGFloat(minX + maxX) / 2 / scale, y: (CGFloat(minY + maxY) / 2 + CGFloat(y0)) / scale),
                size: CGSize(width: CGFloat(w) / scale, height: CGFloat(h) / scale)
            ))
        }
        boxes.sort { $0.center.y < $1.center.y }
        var rows: [[KeyBox]] = []
        for box in boxes {
            if let last = rows.last?.last, abs(last.center.y - box.center.y) < 15 {
                rows[rows.count - 1].append(box)
            } else {
                rows.append([box])
            }
        }
        return rows.map { $0.sorted { $0.center.x < $1.center.x } }
    }

    /// 文字のキーと、空白・改行・削除・下げるキーの位置
    private func keyMap(_ app: XCUIApplication, scenario: String) -> [String: CGPoint]? {
        let current = state(app)
        let rows = detectKeyRows(app, keyboard: current.keyboard)
        print("HANIWORD_E2E \(scenario) rows \(rows.map(\.count)) kb=\(current.keyboard)")
        // 字の 3 段 (数字の段があれば下の 3 段)。白くない飾りのキー (tab・削除・改行など) は拾えないことがある
        let letterRows = Array(rows.filter { $0.count >= 7 }.suffix(3))
        guard letterRows.count == 3 else {
            return nil
        }
        let widths = letterRows.flatMap { $0.map(\.size.width) }.sorted()
        let median = widths[widths.count / 2]
        func letters(_ row: [KeyBox], _ names: String) -> [String: CGPoint]? {
            let candidates = row.filter { abs($0.size.width - median) < median * 0.2 }
            guard candidates.count >= names.count else {
                return nil
            }
            return Dictionary(uniqueKeysWithValues: zip(names.map(String.init), candidates.prefix(names.count).map(\.center)))
        }
        guard let top = letters(letterRows[0], "qwertyuiop"),
              let middle = letters(letterRows[1], "asdfghjkl"),
              let bottom = letters(letterRows[2], "zxcvbnm") else {
            return nil
        }
        var map = top.merging(middle) { a, _ in a }.merging(bottom) { a, _ in a }
        let q = top["q"]!, p = top["p"]!, a = middle["a"]!, l = middle["l"]!, z = bottom["z"]!, b = bottom["b"]!
        let pitch = (p.x - q.x) / 9
        let rowPitch = a.y - q.y
        // 飾りのキーは、拾えた白い板が字より広ければそれを、無ければ字の並びから見積もる (字のすぐ右・左)
        func wide(_ box: KeyBox?) -> CGPoint? {
            guard let box, box.size.width > median * 1.2 else {
                return nil
            }
            return box.center
        }
        map["{del}"] = wide(letterRows[0].last) ?? CGPoint(x: p.x + pitch * 1.2, y: p.y)
        map["{ret}"] = wide(letterRows[1].last) ?? CGPoint(x: l.x + pitch * 1.3, y: l.y)
        map["{mode}"] = wide(letterRows[1].first) ?? CGPoint(x: a.x - pitch * 1.3, y: a.y)
        let bottomY = z.y + rowPitch
        let spaceRow = rows.first { ($0.first?.center.y ?? 0) > z.y + 10 } ?? []
        if let space = spaceRow.max(by: { $0.size.width < $1.size.width }), space.size.width > median * 2 {
            map["{space}"] = space.center
        } else {
            map["{space}"] = CGPoint(x: b.x, y: bottomY)
        }
        let detectedBottom = spaceRow.count >= 3
        map["{hide}"] = (detectedBottom ? spaceRow.last?.center : nil) ?? CGPoint(x: app.frame.width - pitch * 0.8, y: bottomY)
        map["{globe}"] = (detectedBottom ? spaceRow.first?.center : nil) ?? CGPoint(x: pitch * 0.8, y: bottomY)
        print("HANIWORD_E2E \(scenario) keys q=\(q) p=\(p) a=\(a) z=\(z) del=\(map["{del}"]!) ret=\(map["{ret}"]!) space=\(map["{space}"]!) hide=\(map["{hide}"]!)")
        return map
    }

    private func type(_ app: XCUIApplication, _ keys: [String: CGPoint], _ text: String) {
        for character in text {
            guard let point = keys[String(character)] else {
                XCTFail("キーが無い: \(character)")
                return
            }
            tap(app, point)
            Thread.sleep(forTimeInterval: 0.15)
        }
    }

    private func press(_ app: XCUIApplication, _ keys: [String: CGPoint], _ name: String) {
        guard let point = keys[name] else {
            XCTFail("キーが無い: \(name)")
            return
        }
        tap(app, point)
        Thread.sleep(forTimeInterval: 0.3)
    }

    /// はじめてキーボードを替えたときにシステムが出す案内 (Quickly Change Keyboards の Continue) を閉じる
    private func dismissKeyboardTips(_ app: XCUIApplication, scenario: String) {
        for label in ["Continue", "続ける"] {
            let button = app.descendants(matching: .button).matching(NSPredicate(format: "label == %@", label)).firstMatch
            if button.exists, button.isHittable {
                print("HANIWORD_E2E \(scenario) dismiss tip \(label)")
                button.tap()
                Thread.sleep(forTimeInterval: 1.0)
            }
        }
    }

    /// HaniWord のキーボードに切り替えて、キーの位置を返す。「a」を叩いて下線の字が出ればこのキーボード
    private func ensureHaniWordKeyboard(_ app: XCUIApplication, scenario: String) -> [String: CGPoint]? {
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            let current = state(app)
            if current.first, current.keyboard.height > 100 {
                break
            }
            Thread.sleep(forTimeInterval: 0.3)
        }
        Thread.sleep(forTimeInterval: 1.0)
        for attempt in 0 ..< 8 {
            dismissKeyboardTips(app, scenario: scenario)
            let keys = keyMap(app, scenario: scenario)
            // システムのキーボード (純正) はキーが見える。HaniWord のキーは見えない
            let systemKeyboard = app.keyboards.keys["a"].exists || app.keyboards.keys["A"].exists
            if !systemKeyboard, let keys, let a = keys["a"] {
                let before = stableState(app)
                tap(app, a)
                let after = stableState(app)
                log(scenario, "probe\(attempt)", after)
                if after.marked != nil {
                    // 下線の字が出た = HaniWord (システムの英字のキーボードは下線を付けない)
                    if let del = keys["{del}"] {
                        tap(app, del)
                    }
                    let cleared = stableState(app)
                    log(scenario, "probe\(attempt)-cleared", cleared)
                    if after.markedText == "a", let mode = keys["{mode}"] {
                        // 英字の入力になっていた。かなに戻す
                        tap(app, mode)
                        Thread.sleep(forTimeInterval: 0.5)
                        continue
                    }
                    return keys
                }
                if after.text != before.text, let del = keys["{del}"] {
                    tap(app, del)
                    _ = stableState(app)
                }
            }
            snapshot("\(scenario)_switch\(attempt)")
            let globe = app.keyboards.buttons.matching(NSPredicate(format: "label IN %@", ["Next keyboard", "次のキーボード", "globe", "Next Keyboard"] as NSArray)).firstMatch
            if globe.exists {
                globe.tap()
            } else if let point = keys?["{globe}"] {
                tap(app, point)
            } else {
                print("HANIWORD_E2E \(scenario) no globe key; keyboards=\(app.keyboards.count)")
            }
            Thread.sleep(forTimeInterval: 1.5)
        }
        return nil
    }

    /// 設定の App で HaniWord のキーボードを足す (起動の前に書いた設定が効かなかったときの代わり)
    private func addKeyboardInSettings(scenario: String) {
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        settings.launch()
        func tapFirst(_ labels: [String], prefix: Bool = false) -> Bool {
            for _ in 0 ..< 3 {
                for label in labels {
                    let predicate = prefix ? NSPredicate(format: "label BEGINSWITH %@", label) : NSPredicate(format: "label == %@", label)
                    let element = settings.descendants(matching: .any).matching(predicate).firstMatch
                    if element.waitForExistence(timeout: 2), element.isHittable {
                        element.tap()
                        Thread.sleep(forTimeInterval: 1.0)
                        return true
                    }
                }
                settings.swipeUp()
            }
            return false
        }
        let steps: [([String], Bool)] = [
            (["General", "一般"], false),
            (["Keyboard", "キーボード"], false),
            (["Keyboards", "キーボード"], true),
            (["Add New Keyboard", "新しいキーボードを追加"], true),
            (["HaniWord"], false),
        ]
        for (index, step) in steps.enumerated() {
            let ok = tapFirst(step.0, prefix: step.1)
            print("HANIWORD_E2E \(scenario) settings step\(index) \(step.0.first ?? "") ok=\(ok)")
            snapshot("\(scenario)_settings\(index)")
            if !ok {
                break
            }
        }
        // 中に複数のキーボードがあるときの一覧
        let inner = settings.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "HaniWord")).firstMatch
        if inner.waitForExistence(timeout: 2), inner.isHittable {
            inner.tap()
        }
        settings.terminate()
    }

    /// 打つ手: HaniWord (画面の絵から拾ったキーの位置を叩く) か、純正の日本語 (ローマ字) キーボード
    private enum Typist {
        case haniword([String: CGPoint])
        case native
    }

    private func typeWord(_ app: XCUIApplication, _ typist: Typist, _ text: String) {
        switch typist {
        case .haniword(let keys):
            type(app, keys, text)
        case .native:
            for character in text {
                let key = app.keyboards.keys[String(character)]
                if key.exists {
                    key.tap()
                } else {
                    app.typeText(String(character))
                }
                Thread.sleep(forTimeInterval: 0.15)
            }
        }
    }

    private func pressReturn(_ app: XCUIApplication, _ typist: Typist) {
        switch typist {
        case .haniword(let keys):
            press(app, keys, "{ret}")
        case .native:
            let labels = ["確定", "Confirm", "confirm", "Return", "return", "改行", "Enter", "enter"] as NSArray
            let button = app.keyboards.buttons.matching(NSPredicate(format: "label IN %@", labels)).firstMatch
            let key = app.keyboards.keys.matching(NSPredicate(format: "label IN %@", labels)).firstMatch
            if button.exists {
                button.tap()
            } else if key.exists {
                key.tap()
            } else {
                app.typeText("\n")
            }
            Thread.sleep(forTimeInterval: 0.3)
        }
    }

    /// 純正の日本語 (ローマ字) キーボードに切り替える。「a」で下線の「あ」が出て、キーが見えるキーボード
    private func ensureNativeJapaneseKeyboard(_ app: XCUIApplication, scenario: String) -> Bool {
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            let current = state(app)
            if current.first, current.keyboard.height > 100 {
                break
            }
            Thread.sleep(forTimeInterval: 0.3)
        }
        Thread.sleep(forTimeInterval: 1.0)
        for attempt in 0 ..< 8 {
            dismissKeyboardTips(app, scenario: scenario)
            let key = app.keyboards.keys["a"]
            if key.exists {
                let before = stableState(app)
                key.tap()
                let after = stableState(app)
                log(scenario, "native-probe\(attempt)", after)
                if after.markedText == "あ" {
                    app.typeText(XCUIKeyboardKey.delete.rawValue)
                    log(scenario, "native-probe\(attempt)-cleared", stableState(app))
                    snapshot("\(scenario)_native_ready")
                    return true
                }
                if after.text != before.text || after.marked != nil {
                    app.typeText(XCUIKeyboardKey.delete.rawValue)
                    _ = stableState(app)
                }
                let globe = app.keyboards.buttons.matching(NSPredicate(format: "label IN %@", ["Next keyboard", "次のキーボード", "globe", "Next Keyboard"] as NSArray)).firstMatch
                if globe.exists {
                    globe.tap()
                } else {
                    print("HANIWORD_E2E \(scenario) native: no globe button")
                }
            } else if app.keyboards.buttons.matching(NSPredicate(format: "label IN %@", ["Next keyboard", "次のキーボード", "globe", "Next Keyboard"] as NSArray)).firstMatch.exists {
                // 絵文字などシステムのキーボード
                app.keyboards.buttons.matching(NSPredicate(format: "label IN %@", ["Next keyboard", "次のキーボード", "globe", "Next Keyboard"] as NSArray)).firstMatch.tap()
            } else if let keys = keyMap(app, scenario: scenario), let globe = keys["{globe}"] {
                // HaniWord のキーボード: 左下の地球儀で次へ
                tap(app, globe)
            } else {
                print("HANIWORD_E2E \(scenario) native: no keyboard")
            }
            snapshot("\(scenario)_native_switch\(attempt)")
            Thread.sleep(forTimeInterval: 1.5)
        }
        return false
    }

    /// 打った字だけに下線がかかり、後ろの字はそのまま
    private func checkComposing(_ state: ProbeState, scenario: String, step: String, at start: Int, typedMax: Int, trailing: String) {
        guard let marked = state.marked else {
            XCTFail("\(scenario) \(step): 下線の字が無い \(state.raw)")
            return
        }
        XCTAssertEqual(marked.start, start, "\(scenario) \(step): 下線の頭 \(state.raw)")
        XCTAssertLessThanOrEqual(marked.length, typedMax, "\(scenario) \(step): 下線が打った字より長い (後ろの字にかかる) \(state.raw)")
        XCTAssertFalse(state.markedText.contains("か") || state.markedText.contains("な") || state.markedText.contains("\n"), "\(scenario) \(step): 下線の字に後ろの字が入っている \(state.raw)")
        XCTAssertTrue(state.text.hasSuffix(trailing), "\(scenario) \(step): 後ろの字が変わった \(state.raw)")
    }

    // MARK: - 場面

    /// 文の途中に打って、変換して確定し、続けてもう 1 語
    private func runInsertion(scenario: String, mode: String, live: Bool?, startAtEnd: Bool, refocus: Bool = false, native: Bool = false) {
        let insertAt = Self.before.utf16.count
        var app = launch(mode: mode, cursor: startAtEnd ? Self.document.utf16.count : insertAt, tapOffset: insertAt, live: live)
        // Web の欄は、指で叩くまでキーボードが出ない
        func focusWebIfNeeded() {
            guard mode.hasPrefix("web") else {
                return
            }
            let deadline = Date().addingTimeInterval(10)
            while Date() < deadline, state(app).tap == nil {
                Thread.sleep(forTimeInterval: 0.3)
            }
            if let point = state(app).tap {
                tap(app, point)
            }
        }
        focusWebIfNeeded()
        let typist: Typist
        if native {
            guard ensureNativeJapaneseKeyboard(app, scenario: scenario) else {
                snapshot("\(scenario)_nonative")
                XCTFail("\(scenario): 純正の日本語キーボードに切り替えられない")
                return
            }
            typist = .native
        } else {
            var found = ensureHaniWordKeyboard(app, scenario: scenario)
            if found == nil {
                app.terminate()
                addKeyboardInSettings(scenario: scenario)
                app = launch(mode: mode, cursor: startAtEnd ? Self.document.utf16.count : insertAt, tapOffset: insertAt, live: live)
                focusWebIfNeeded()
                found = ensureHaniWordKeyboard(app, scenario: scenario)
            }
            guard let keys = found else {
                snapshot("\(scenario)_nokeyboard")
                XCTFail("\(scenario): HaniWord のキーボードに切り替えられない")
                return
            }
            typist = .haniword(keys)
        }
        log(scenario, "ready", stableState(app))
        let trailing = Self.after + "\n" + Self.secondLine
        if mode.hasPrefix("web") {
            // Web の欄は指で叩いた所が語の端に寄ることがあるので、釦で決めた所へ
            app.buttons["probe-move"].tap()
            log(scenario, "web-placed", stableState(app))
        }
        if startAtEnd {
            // 文の終わりで 1 語打って確定してから、文の途中へ動かす (ふだんの書き直しの動き)
            typeWord(app, typist, "neko")
            log(scenario, "end-typed", stableState(app))
            pressReturn(app, typist)
            log(scenario, "end-enter", stableState(app))
            if refocus {
                // 欄を離してキーボードを下げ、戻す (キーボードを出した時の道)
                app.buttons["probe-resign"].tap()
                log(scenario, "resigned", stableState(app))
                snapshot("\(scenario)_resigned")
            }
            app.buttons["probe-move"].tap()
            Thread.sleep(forTimeInterval: refocus ? 1.5 : 0.5)
            let moved = stableState(app)
            log(scenario, "moved", moved)
            snapshot("\(scenario)_moved")
        }
        let cursorBefore = state(app)
        let start = Int(cursorBefore.raw.components(separatedBy: "sel=").last?.split(separator: "+").first ?? "") ?? insertAt
        let tail = String(cursorBefore.text.utf16.dropFirst(start)) ?? trailing
        XCTAssertFalse(tail.isEmpty, "\(scenario): 後ろに字が無い (文の途中でない) \(cursorBefore.raw)")
        typeWord(app, typist, "kyouha")
        let typed = stableState(app)
        log(scenario, "typed", typed)
        snapshot("\(scenario)_typed")
        checkComposing(typed, scenario: scenario, step: "typed", at: start, typedMax: 4, trailing: tail)
        pressReturn(app, typist)
        let committed = stableState(app)
        log(scenario, "enter", committed)
        snapshot("\(scenario)_enter")
        XCTAssertNil(committed.marked, "\(scenario): 確定したのに下線が残る \(committed.raw)")
        XCTAssertTrue(committed.text.hasSuffix(tail), "\(scenario): 確定で後ろの字が変わった \(committed.raw)")
        let secondStart = committed.text.utf16.count - tail.utf16.count
        typeWord(app, typist, "ame")
        let typed2 = stableState(app)
        log(scenario, "typed2", typed2)
        snapshot("\(scenario)_typed2")
        checkComposing(typed2, scenario: scenario, step: "typed2", at: secondStart, typedMax: 2, trailing: tail)
        pressReturn(app, typist)
        let committed2 = stableState(app)
        log(scenario, "enter2", committed2)
        snapshot("\(scenario)_enter2")
        XCTAssertNil(committed2.marked, "\(scenario): 2 語目の確定のあとに下線が残る \(committed2.raw)")
        XCTAssertTrue(committed2.text.hasSuffix(tail), "\(scenario): 2 語目で後ろの字が変わった \(committed2.raw)")
        print("HANIWORD_E2E \(scenario) history \(history(app).replacingOccurrences(of: "\n", with: " | "))")
        app.terminate()
    }

    /// 折り返す長さの文のいちばん前に、英字で始まる語を打つ (下線は打っている分だけに付くはず)
    private func runHeadEnglish(scenario: String, mode: String) {
        let document = "かきくけこさしすせそたちつてと。なにぬねのはひふへほまみむめも。らりるれろわをん、あいうえお。"
        var app = launch(mode: mode, cursor: document.utf16.count, tapOffset: 0, live: true, document: document)
        var found = ensureHaniWordKeyboard(app, scenario: scenario)
        if found == nil {
            app.terminate()
            addKeyboardInSettings(scenario: scenario)
            app = launch(mode: mode, cursor: document.utf16.count, tapOffset: 0, live: true, document: document)
            found = ensureHaniWordKeyboard(app, scenario: scenario)
        }
        guard let keys = found else {
            snapshot("\(scenario)_nokeyboard")
            XCTFail("\(scenario): HaniWord のキーボードに切り替えられない")
            return
        }
        typeWord(app, .haniword(keys), "neko")
        pressReturn(app, .haniword(keys))
        app.buttons["probe-move"].tap()
        Thread.sleep(forTimeInterval: 0.5)
        let moved = stableState(app)
        log(scenario, "moved", moved)
        let tail = moved.text
        for (k, part) in ["goog", "le", "h", "a"].enumerated() {
            typeWord(app, .haniword(keys), part)
            log(scenario, "typed\(k)-now", state(app))
            snapshot("\(scenario)_typed\(k)_now")
            let typed = stableState(app)
            log(scenario, "typed\(k)", typed)
            snapshot("\(scenario)_typed\(k)")
            checkComposing(typed, scenario: scenario, step: "typed\(k)", at: 0, typedMax: 8, trailing: tail)
        }
        pressReturn(app, .haniword(keys))
        let committed = stableState(app)
        log(scenario, "enter", committed)
        snapshot("\(scenario)_enter")
        XCTAssertNil(committed.marked, "\(scenario): 確定したのに下線が残る \(committed.raw)")
        XCTAssertTrue(committed.text.hasSuffix(tail), "\(scenario): 確定で後ろの字が変わった \(committed.raw)")
        print("HANIWORD_E2E \(scenario) history \(history(app).replacingOccurrences(of: "\n", with: " | "))")
        app.terminate()
    }

    func test18_UIKitHeadEnglish() {
        runHeadEnglish(scenario: "head_english", mode: "uikit")
    }

    func test19_UIKitAttributesHeadEnglish() {
        runHeadEnglish(scenario: "head_english_attr", mode: "uikit_attr")
    }

    /// かなで書いた語の途中に 1 字差し込むと、打っている途中の仮表示はかなのまま (辞書だけの変換。左右の文脈は入力を始めたときに読む)
    func test10_UIKitInsideKanaWord() {
        let scenario = "inside_kana"
        let document = "にわはゆがまう。"
        let at = "にわはゆ".utf16.count
        var app = launch(mode: "uikit", cursor: at, tapOffset: at, live: true, document: document)
        var found = ensureHaniWordKeyboard(app, scenario: scenario)
        if found == nil {
            app.terminate()
            addKeyboardInSettings(scenario: scenario)
            app = launch(mode: "uikit", cursor: at, tapOffset: at, live: true, document: document)
            found = ensureHaniWordKeyboard(app, scenario: scenario)
        }
        guard let keys = found else {
            snapshot("\(scenario)_nokeyboard")
            XCTFail("\(scenario): HaniWord のキーボードに切り替えられない")
            return
        }
        log(scenario, "ready", stableState(app))
        typeWord(app, .haniword(keys), "ki")
        let typed = stableState(app)
        log(scenario, "typed", typed)
        snapshot("\(scenario)_typed")
        XCTAssertEqual(typed.markedText, "き", "\(scenario): 語の途中の仮表示がかなでない \(typed.raw)")
        XCTAssertTrue(typed.text.hasSuffix("がまう。"), "\(scenario): 後ろの字が変わった \(typed.raw)")
        app.terminate()
    }

    /// アプリの側が欄を空にする (チャットのアプリの送信ボタン) と、キーボードの中の入力中の字も捨てる。
    /// (イ) 手が止まって清書が走ったあとに送信、(ロ) 打ち終えてすぐ (清書を待つ間) に送信。どちらも欄は空のまま (清書を書き戻さない)、
    /// 次の 1 字は新しく打ち始めた字だけになる (前の字が下線ごと戻らない)
    func test11_UIKitHostClear() {
        let scenario = "host_clear"
        var app = launch(mode: "uikit", cursor: 0, live: true, document: "")
        var found = ensureHaniWordKeyboard(app, scenario: scenario)
        if found == nil {
            app.terminate()
            addKeyboardInSettings(scenario: scenario)
            app = launch(mode: "uikit", cursor: 0, live: true, document: "")
            found = ensureHaniWordKeyboard(app, scenario: scenario)
        }
        guard let keys = found else {
            snapshot("\(scenario)_nokeyboard")
            XCTFail("\(scenario): HaniWord のキーボードに切り替えられない")
            return
        }
        for (label, wait) in [("after_refine", 1.2), ("before_refine", 0.05)] {
            typeWord(app, .haniword(keys), "yuuyakenosora")
            Thread.sleep(forTimeInterval: wait)
            log(scenario, "\(label)_typed", state(app))
            app.buttons["probe-send"].tap()
            let cleared = stableState(app)
            log(scenario, "\(label)_sent", cleared)
            snapshot("\(scenario)_\(label)_sent")
            XCTAssertEqual(cleared.text, "", "\(scenario) \(label): 送信のあとに欄に字が残った \(cleared.raw)")
            typeWord(app, .haniword(keys), "a")
            let next = stableState(app)
            log(scenario, "\(label)_next", next)
            snapshot("\(scenario)_\(label)_next")
            XCTAssertEqual(next.text, "あ", "\(scenario) \(label): 次の 1 字で前の字が戻った \(next.raw)")
            // 次の段のために、打った 1 字も送信で消す
            app.buttons["probe-send"].tap()
            _ = stableState(app)
        }
        log(scenario, "history", ProbeState(history(app)))
        app.terminate()
    }

    /// 同じことを SwiftUI の欄で。アプリはつないだ変数を空にし、画面の字はそのあとで変わる
    func test16_SwiftUIHostClear() {
        let scenario = "host_clear_swiftui"
        var app = launch(mode: "swiftui", cursor: 0, live: true, document: "")
        var found = ensureHaniWordKeyboard(app, scenario: scenario)
        if found == nil {
            app.terminate()
            addKeyboardInSettings(scenario: scenario)
            app = launch(mode: "swiftui", cursor: 0, live: true, document: "")
            found = ensureHaniWordKeyboard(app, scenario: scenario)
        }
        guard let keys = found else {
            snapshot("\(scenario)_nokeyboard")
            XCTFail("\(scenario): HaniWord のキーボードに切り替えられない")
            return
        }
        for (label, wait) in [("after_refine", 1.2), ("before_refine", 0.05)] {
            typeWord(app, .haniword(keys), "yuuyakenosora")
            Thread.sleep(forTimeInterval: wait)
            log(scenario, "\(label)_typed", state(app))
            app.buttons["probe-send"].tap()
            let cleared = stableState(app)
            log(scenario, "\(label)_sent", cleared)
            snapshot("\(scenario)_\(label)_sent")
            XCTAssertEqual(cleared.text, "", "\(scenario) \(label): 送信のあとに欄に字が残った \(cleared.raw)")
            typeWord(app, .haniword(keys), "a")
            let next = stableState(app)
            log(scenario, "\(label)_next", next)
            snapshot("\(scenario)_\(label)_next")
            XCTAssertEqual(next.text, "あ", "\(scenario) \(label): 次の 1 字で前の字が戻った \(next.raw)")
            // 次の段のために、打った 1 字も送信で消す
            app.buttons["probe-send"].tap()
            _ = stableState(app)
        }
        log(scenario, "history", ProbeState(history(app)))
        app.terminate()
    }

    /// 上の行に字がある欄 (SwiftUI)
    func test17_SwiftUIHostClearSecondLine() {
        let scenario = "host_clear_swiftui2"
        var app = launch(mode: "swiftui", cursor: 7, live: true, document: "きょうの予定\n")
        var found = ensureHaniWordKeyboard(app, scenario: scenario)
        if found == nil {
            app.terminate()
            addKeyboardInSettings(scenario: scenario)
            app = launch(mode: "swiftui", cursor: 7, live: true, document: "きょうの予定\n")
            found = ensureHaniWordKeyboard(app, scenario: scenario)
        }
        guard let keys = found else {
            snapshot("\(scenario)_nokeyboard")
            XCTFail("\(scenario): HaniWord のキーボードに切り替えられない")
            return
        }
        for (label, wait) in [("after_refine", 1.2), ("before_refine", 0.05)] {
            typeWord(app, .haniword(keys), "yuuyakenosora")
            Thread.sleep(forTimeInterval: wait)
            log(scenario, "\(label)_typed", state(app))
            app.buttons["probe-send"].tap()
            let cleared = stableState(app)
            log(scenario, "\(label)_sent", cleared)
            snapshot("\(scenario)_\(label)_sent")
            XCTAssertEqual(cleared.text, "", "\(scenario) \(label): 送信のあとに欄に字が残った \(cleared.raw)")
            typeWord(app, .haniword(keys), "a")
            let next = stableState(app)
            log(scenario, "\(label)_next", next)
            snapshot("\(scenario)_\(label)_next")
            XCTAssertEqual(next.text, "あ", "\(scenario) \(label): 次の 1 字で前の字が戻った \(next.raw)")
            // 次の段のために、打った 1 字も送信で消す
            app.buttons["probe-send"].tap()
            _ = stableState(app)
        }
        log(scenario, "history", ProbeState(history(app)))
        app.terminate()
    }

    /// 上の行に字がある欄で、送信のすぐあとにキーボードの字が遅れて届いても、空の欄にその字だけが残らない
    func test15_UIKitHostClearLateText() {
        let scenario = "host_clear_late"
        let document = "きょうの予定\n"
        let cursor = (document as NSString).length
        var app = launch(mode: "uikit", cursor: cursor, live: true, document: document)
        var found = ensureHaniWordKeyboard(app, scenario: scenario)
        if found == nil {
            app.terminate()
            addKeyboardInSettings(scenario: scenario)
            app = launch(mode: "uikit", cursor: cursor, live: true, document: document)
            found = ensureHaniWordKeyboard(app, scenario: scenario)
        }
        guard let keys = found else {
            snapshot("\(scenario)_nokeyboard")
            XCTFail("\(scenario): HaniWord のキーボードに切り替えられない")
            return
        }
        typeWord(app, .haniword(keys), "yuuyakenosora")
        log(scenario, "typed", state(app))
        app.buttons["probe-send-late"].tap()
        let cleared = stableState(app)
        log(scenario, "sent", cleared)
        snapshot("\(scenario)_sent")
        log(scenario, "history", ProbeState(history(app)))
        XCTAssertEqual(cleared.text, "", "\(scenario): 送信のあとに欄に字が残った \(cleared.raw)")
        typeWord(app, .haniword(keys), "a")
        let next = stableState(app)
        log(scenario, "next", next)
        XCTAssertEqual(next.text, "あ", "\(scenario): 次の 1 字で前の字が戻った \(next.raw)")
        app.terminate()
    }

    /// 削除キーの真上の候補を押して確定した直後に削除キーを押すと、1 字消えるのでなく、確定する前の入力中に戻る。
    /// 左の候補を押したあとの削除キーは、ふつうに 1 字消す
    func test14_DeleteAfterCandidateAboveIt() {
        let scenario = "delete_above"
        var app = launch(mode: "uikit", cursor: 0, live: true, document: "")
        var found = ensureHaniWordKeyboard(app, scenario: scenario)
        if found == nil {
            app.terminate()
            addKeyboardInSettings(scenario: scenario)
            app = launch(mode: "uikit", cursor: 0, live: true, document: "")
            found = ensureHaniWordKeyboard(app, scenario: scenario)
        }
        guard let keys = found, let delete = keys["{del}"], let q = keys["q"], let a = keys["a"] else {
            snapshot("\(scenario)_nokeyboard")
            XCTFail("\(scenario): HaniWord のキーボードに切り替えられない")
            return
        }
        for (label, x, restores) in [("above", delete.x, true), ("left", q.x, false)] {
            typeWord(app, .haniword(keys), "haru")
            let typed = stableState(app)
            log(scenario, "\(label)_typed", typed)
            snapshot("\(scenario)_\(label)_typed")
            XCTAssertNotNil(typed.marked, "\(label): 入力中にならない \(typed.raw)")
            // 候補の字の高さ。列は 1 段目のすぐ上にあり、その上にはツールバーがある
            let first = app.descendants(matching: .any).matching(identifier: "keyboard-candidate-0").firstMatch
            // 枠がキーボードの中の位置で返る機械では使わず、キーの並びから決める
            let computed = q.y - (a.y - q.y) / 2 - 21
            let barY = first.exists && (first.frame.midY - computed).magnitude < 30 ? first.frame.midY : computed
            log(scenario, "\(label)_bar y=\(barY)", typed)
            tap(app, CGPoint(x: x, y: barY))
            let committed = state(app)
            log(scenario, "\(label)_committed", committed)
            tap(app, delete)
            let after = stableState(app)
            log(scenario, "\(label)_deleted", after)
            snapshot("\(scenario)_\(label)_deleted")
            XCTAssertNil(committed.marked, "\(label): 候補を押しても確定しない \(committed.raw)")
            XCTAssertFalse(committed.text.isEmpty, "\(label): 候補を押しても確定しない \(committed.raw)")
            if restores {
                XCTAssertEqual(after.markedText, typed.markedText, "\(label): 確定する前の入力中に戻らない \(after.raw)")
                XCTAssertEqual(after.text, typed.text, "\(label): 確定した字が残った \(after.raw)")
                // 続きの削除キーは、ふつうに消す
                tap(app, delete)
                let next = stableState(app)
                log(scenario, "\(label)_next", next)
                XCTAssertNotEqual(next.text, after.text, "\(label): 続きの削除キーが効かない \(next.raw)")
            } else {
                XCTAssertNil(after.marked, "\(label): 左の候補なのに入力中に戻った \(after.raw)")
                XCTAssertEqual(after.text, String(committed.text.dropLast()), "\(label): 1 字消えていない \(after.raw)")
            }
            app.buttons["probe-send"].tap()
            _ = stableState(app)
        }
        app.terminate()
    }

    /// 画面の絵の、点の単位の四角の中の画素
    private func pixels(_ shot: XCUIScreenshot, _ rect: CGRect, appWidth: CGFloat) -> [UInt8] {
        guard let image = shot.image.cgImage else {
            return []
        }
        let scale = CGFloat(image.width) / max(appWidth, 1)
        let area = CGRect(x: rect.minX * scale, y: rect.minY * scale, width: rect.width * scale, height: rect.height * scale).integral
        guard let cropped = image.cropping(to: area) else {
            return []
        }
        var result = [UInt8](repeating: 0, count: cropped.width * cropped.height * 4)
        result.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: cropped.width, height: cropped.height, bitsPerComponent: 8, bytesPerRow: cropped.width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            context?.draw(cropped, in: CGRect(x: 0, y: 0, width: cropped.width, height: cropped.height))
        }
        return result
    }

    /// 指が少し下へずれたタップで続けて打ち、手を止めたあと、キーの字が打つ前と同じ絵に戻っているか (下へ引く途中の形のまま残らないか)。
    /// 候補欄は絵を残して目で見る
    func test12_UIKitSlightDragDrawing() {
        let scenario = "slight_drag"
        var app = launch(mode: "uikit", cursor: 0, live: true, document: "")
        var found = ensureHaniWordKeyboard(app, scenario: scenario)
        if found == nil {
            app.terminate()
            addKeyboardInSettings(scenario: scenario)
            app = launch(mode: "uikit", cursor: 0, live: true, document: "")
            found = ensureHaniWordKeyboard(app, scenario: scenario)
        }
        guard let keys = found, let q = keys["q"], let w = keys["w"] else {
            snapshot("\(scenario)_nokeyboard")
            XCTFail("\(scenario): HaniWord のキーボードに切り替えられない")
            return
        }
        let letters = keys.keys.filter { $0.count == 1 }.sorted()
        let side = (w.x - q.x) * 0.7
        let width = app.frame.width
        func rect(_ name: String) -> CGRect {
            let center = keys[name]!
            return CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side)
        }
        Thread.sleep(forTimeInterval: 1.5)
        let first = XCUIScreen.main.screenshot()
        let baseline = Dictionary(uniqueKeysWithValues: letters.map { ($0, pixels(first, rect($0), appWidth: width)) })
        /// 打つ前と違うキー
        func changedKeys() -> [String] {
            let shot = XCUIScreen.main.screenshot()
            return letters.filter { name in
                let now = pixels(shot, rect(name), appWidth: width)
                guard let old = baseline[name], old.count == now.count else {
                    return true
                }
                let count = stride(from: 0, to: now.count, by: 4).count { index in
                    (0 ..< 3).contains { abs(Int(old[index + $0]) - Int(now[index + $0])) > 40 }
                }
                return count > 12
            }
        }
        let words = ["yamanoue", "hanagasaku", "mizuumide", "tegamiwo", "kitanomati", "sorawotobu", "yuugatani", "huyunoumi", "akaikutu", "bokutati"]
        var stale = 0
        var strokes = 0
        for round in 0 ..< 30 {
            let dy = [6.0, 12.0, 20.0][round % 3]
            for word in words[(round * 2) % words.count ..< (round * 2) % words.count + 2] {
                for character in word {
                    let point = keys[String(character)]!
                    let start = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: point.x, dy: point.y))
                    start.press(forDuration: 0.02, thenDragTo: start.withOffset(CGVector(dx: 0, dy: dy)), withVelocity: XCUIGestureVelocity(rawValue: 500), thenHoldForDuration: 0)
                    strokes += 1
                }
            }
            Thread.sleep(forTimeInterval: 1.2)
            let changed = changedKeys()
            snapshot("\(scenario)_\(round)")
            if !changed.isEmpty {
                stale += changed.count
                Thread.sleep(forTimeInterval: 2)
                print("HANIWORD_E2E \(scenario) round=\(round) dy=\(dy) stale=\(changed) later=\(changedKeys())")
            }
            log(scenario, "round\(round)", state(app))
            app.buttons["probe-send"].tap()
            _ = stableState(app)
        }
        print("HANIWORD_E2E \(scenario) total strokes=\(strokes) stale=\(stale)")
        XCTAssertEqual(stale, 0, "\(scenario): 手を止めたあともキーの字が元の形に戻らない")
        app.terminate()
    }

    /// 候補の列を本物の指の動きで送ると「一覧を替えずに待つ」の印が付き、先頭に戻す・新しい一覧が出ると外れること。
    /// 触っていなければ、1 番目の候補が候補欄より長くても付かないこと。拡張ではなく、アプリの中に出した候補欄を見る
    func test13_FingerScrollHolds() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-HaniWordTextProbe", "candidates"]
        app.launch()
        let label = app.staticTexts["probe-state"]
        XCTAssertTrue(label.waitForExistence(timeout: 10))
        func held() -> Bool { label.label.hasPrefix("held=1") }
        func history() -> String { app.staticTexts["probe-history"].label }
        app.buttons["probe-short"].tap()
        Thread.sleep(forTimeInterval: 1)
        let bar = try XCTUnwrap(label.label.components(separatedBy: "bar=").last?.split(separator: ",").compactMap { Double($0) })
        XCTAssertEqual(bar.count, 4, label.label)
        // 候補の列の高さは枠の上端から決め打ちにせず、出ている候補の字の場所から取る (キーボードは枠の真ん中に出る)
        let first = app.descendants(matching: .any).matching(identifier: "keyboard-candidate-0").firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 5), "候補が見つからない")
        let y = first.frame.midY
        XCTAssertTrue(y > bar[1] && y < bar[1] + bar[3], "候補の場所がおかしい \(first.frame)")
        /// 見えている候補の左端 (列が動いたかを見る)
        func positions() -> String {
            (0 ..< 12).compactMap { index -> String? in
                let item = app.descendants(matching: .any).matching(identifier: "keyboard-candidate-\(index)").firstMatch
                return item.exists ? "\(index):\(Int(item.frame.minX))" : nil
            }.joined(separator: ",")
        }
        func drag(from x0: Double, to x1: Double, at line: Double? = nil, hold: TimeInterval) {
            let origin = app.coordinate(withNormalizedOffset: .zero)
            let start = origin.withOffset(CGVector(dx: x0, dy: line ?? y))
            start.press(forDuration: 0.02, thenDragTo: origin.withOffset(CGVector(dx: x1, dy: line ?? y)), withVelocity: XCUIGestureVelocity(rawValue: 600), thenHoldForDuration: hold)
        }
        func check(_ step: String, _ expected: Bool, _ message: String) {
            print("HANIWORD_E2E finger_scroll \(step) \(label.label) y=\(Int(y)) \(history()) at=\(positions())")
            snapshot("finger_scroll_\(step)")
            XCTAssertEqual(held(), expected, "\(step): \(message) \(label.label)")
        }
        let width = bar[2]
        // iPadOS 27.2 の試験機では、アプリを開いてから 1 回目のなぞりが画面に届かなかった。それが試験機の癖か、候補の列の 1 回目だけ動かないのかを分けるため、
        // 先に候補の列でない所 (キーボードの下の空き) をなぞる。列の方の 1 回目は、このあともそのまま確かめる
        drag(from: width * 0.75, to: width * 0.35, at: bar[1] + bar[3] + 200, hold: 0.5)
        Thread.sleep(forTimeInterval: 1.5)
        // few: 候補が 2 つだけの (送れない) 一覧を出したあとの、ふつうの一覧
        for (kind, button) in [("short", "probe-short"), ("long", "probe-long"), ("few", "probe-short")] {
            if kind == "few" {
                app.buttons["probe-few"].tap()
                Thread.sleep(forTimeInterval: 1)
            }
            app.buttons[button].tap()
            Thread.sleep(forTimeInterval: 1)
            check("\(kind)_shown", false, "触っていないのに待っている")
            let shown = positions()
            drag(from: width * 0.75, to: width * 0.35, hold: 0.5)
            Thread.sleep(forTimeInterval: 1.5)
            XCTAssertNotEqual(positions(), shown, "\(kind): 指でなぞっても列が動いていない (なぞる場所の誤り)")
            check("\(kind)_scrolled", true, "指で送っても待たない")
            drag(from: width * 0.35, to: width * 0.35 + width * 0.4, hold: 0.5)
            Thread.sleep(forTimeInterval: 1.5)
            if held() {
                // 指の始まりの遊びの分だけ戻り足りないことがある
                drag(from: width * 0.4, to: width * 0.5, hold: 0.5)
                Thread.sleep(forTimeInterval: 1.5)
            }
            check("\(kind)_back", false, "先頭に戻しても待っている")
            app.buttons["probe-refined"].tap()
            Thread.sleep(forTimeInterval: 1)
            check("\(kind)_refined", false, "指で送ったあとに入れ替わった一覧で待っている")
            // 払う (滑っている間も、止まったあとも待つ)
            drag(from: width * 0.8, to: width * 0.3, hold: 0)
            Thread.sleep(forTimeInterval: 2.5)
            check("\(kind)_flicked", true, "払ったあとに待たない")
            app.buttons[button].tap()
            Thread.sleep(forTimeInterval: 1)
            check("\(kind)_typed", false, "打って新しい一覧が出ても待っている")
        }
        app.terminate()
    }

    func test1_UIKitLive() {
        runInsertion(scenario: "uikit", mode: "uikit", live: true, startAtEnd: false)
    }

    func test2_SwiftUI() {
        runInsertion(scenario: "swiftui", mode: "swiftui", live: true, startAtEnd: false)
    }

    func test3_UIKitMoveIntoMiddle() {
        runInsertion(scenario: "uikit_move", mode: "uikit", live: true, startAtEnd: true)
    }

    func test4_SwiftUIMoveIntoMiddle() {
        runInsertion(scenario: "swiftui_move", mode: "swiftui", live: true, startAtEnd: true)
    }

    func test5_UIKitRefocusThenMiddle() {
        runInsertion(scenario: "uikit_refocus", mode: "uikit", live: true, startAtEnd: true, refocus: true)
    }

    func test6_WebContentEditable() {
        runInsertion(scenario: "web_div", mode: "web", live: true, startAtEnd: false)
    }

    func test7_WebTextArea() {
        runInsertion(scenario: "web_textarea", mode: "webtextarea", live: true, startAtEnd: false)
    }

    func test8a_UIKitAttributes() {
        runInsertion(scenario: "uikit_attr", mode: "uikit_attr", live: true, startAtEnd: false)
    }

    func test8b_UIKitReassign() {
        runInsertion(scenario: "uikit_reassign", mode: "uikit_reassign", live: true, startAtEnd: false)
    }

    // 純正の日本語キーボードで同じ (比べ)。最後にまとめて流す
    func test9a_NativeUIKit() {
        runInsertion(scenario: "native_uikit", mode: "uikit", live: nil, startAtEnd: false, native: true)
    }

    func test9b_NativeUIKitAttributes() {
        runInsertion(scenario: "native_uikit_attr", mode: "uikit_attr", live: nil, startAtEnd: false, native: true)
    }

    func test9c_NativeSwiftUI() {
        runInsertion(scenario: "native_swiftui", mode: "swiftui", live: nil, startAtEnd: false, native: true)
    }

    func test9d_NativeWeb() {
        runInsertion(scenario: "native_web_div", mode: "web", live: nil, startAtEnd: false, native: true)
    }

    func test9e_NativeUIKitReassign() {
        runInsertion(scenario: "native_uikit_reassign", mode: "uikit_reassign", live: nil, startAtEnd: false, native: true)
    }
}
