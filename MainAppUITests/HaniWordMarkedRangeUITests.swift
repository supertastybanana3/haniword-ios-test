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

    private func launch(mode: String, cursor: Int, tapOffset: Int? = nil, live: Bool? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        var arguments = ["-HaniWordTextProbe", mode, "-HaniWordTextProbeText", Self.document.replacingOccurrences(of: "\n", with: "⏎"), "-HaniWordTextProbeCursor", "\(cursor)"]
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

    // MARK: - 寸法の測り (操作の数の物差しの画面の数値)

    /// キーボードのあたり (画面の下 6 割) の要素を、種類・字・枠で記録に出す (打つ字は自作の短い語)
    private func dumpKeyboardArea(_ app: XCUIApplication, label: String) {
        let screen = app.frame
        print("HANIWORD_BAR \(label) screen=\(screen.size.width)x\(screen.size.height)")
        for element in app.cells.allElementsBoundByIndex.prefix(120) + app.buttons.allElementsBoundByIndex.prefix(60) {
            let frame = element.frame
            guard frame.minY > screen.height * 0.4, frame.width > 0, frame.width < screen.width else {
                continue
            }
            print("HANIWORD_BAR \(label) type=\(element.elementType.rawValue) label=\(element.label.prefix(16)) frame=\(Int(frame.minX)),\(Int(frame.minY)),\(Int(frame.width)),\(Int(frame.height))")
        }
    }

    /// iPhone の下の帯の地球儀 (キーボードの枠の左下) を押す
    private func tapPhoneGlobe(_ app: XCUIApplication, keyboard: CGRect) {
        tap(app, CGPoint(x: keyboard.minX + keyboard.width * 0.104, y: keyboard.minY + keyboard.height * 0.893))
        Thread.sleep(forTimeInterval: 1.2)
    }

    /// 今のキーボードが純正の日本語 (ローマ字) か (a で下線の「あ」が出る。確かめたあと消す)
    private func isNativeJapanese(_ app: XCUIApplication) -> Bool {
        let key = app.keyboards.keys["a"]
        guard key.exists else {
            return false
        }
        key.tap()
        let after = stableState(app)
        app.typeText(XCUIKeyboardKey.delete.rawValue)
        _ = stableState(app)
        return after.markedText == "あ"
    }

    /// 手で起こす job (bar_metrics、環境変数 HANIWORD_BAR_METRICS=1) のときだけ: 純正の日本語 (ローマ字) キーボードと HaniWord で自作の語を打ち、
    /// 候補欄と広げた欄を撮る。純正はキーボードのあたりの要素の枠も記録に出す。
    /// iPhone: 地球儀は下の帯 (キーボードの枠の左下)、HaniWord は 12 キーのかなの面 (白い板の 4 段 × 3 を拾い、各行の頭の字だけで打つ)
    func test10_BarMetrics() throws {
        guard ProcessInfo.processInfo.environment["HANIWORD_BAR_METRICS"] == "1" else {
            throw XCTSkip("寸法の測りのときだけ")
        }
        let scenario = "bar"
        let app = launch(mode: "uikit", cursor: 0)
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline, stableState(app).keyboard.height < 100 {
            Thread.sleep(forTimeInterval: 0.3)
        }
        Thread.sleep(forTimeInterval: 1.0)
        dismissKeyboardTips(app, scenario: scenario)
        let keyboard = stableState(app).keyboard
        print("HANIWORD_BAR screen=\(app.frame.size.width)x\(app.frame.size.height) keyboard=\(keyboard)")
        // 純正の日本語 (ローマ字) へ
        var native = false
        for attempt in 0 ..< 6 {
            if isNativeJapanese(app) {
                native = true
                break
            }
            snapshot("\(scenario)_switch\(attempt)")
            tapPhoneGlobe(app, keyboard: stableState(app).keyboard)
            dismissKeyboardTips(app, scenario: scenario)
        }
        if native {
            for word in ["kyouha", "asitanoasamoharerusouda"] {
                typeWord(app, .native, word)
                Thread.sleep(forTimeInterval: 1.5)
                snapshot("\(scenario)_native_\(word.count)")
                dumpKeyboardArea(app, label: "native_\(word.count)")
                let buttons = app.descendants(matching: .button).allElementsBoundByIndex.filter { $0.frame.minY > app.frame.height * 0.4 }
                print("HANIWORD_BAR native_\(word.count) buttons=\(buttons.map(\.label).joined(separator: "|"))")
                let names = ["候補", "展開", "candidate", "Candidate", "More", "more", "expand", "Expand", "chevron"]
                if let expand = buttons.first(where: { button in names.contains { button.label.contains($0) } }) {
                    // 開くと名前が替わる (Close more suggestions) ので、閉じるのは同じ所を押す
                    let point = CGPoint(x: expand.frame.midX, y: expand.frame.midY)
                    expand.tap()
                    Thread.sleep(forTimeInterval: 1.0)
                    snapshot("\(scenario)_native_\(word.count)_open")
                    dumpKeyboardArea(app, label: "native_\(word.count)_open")
                    tap(app, point)
                    Thread.sleep(forTimeInterval: 0.8)
                }
                pressReturn(app, .native)
            }
        } else {
            print("HANIWORD_BAR no native keyboard")
        }
        // HaniWord (純正でも英語でもないキーボード) へ
        var rows: [[KeyBox]] = []
        for attempt in 0 ..< 6 {
            let current = stableState(app).keyboard
            if !app.keyboards.keys["a"].exists, current.height > 100 {
                rows = detectKeyRows(app, keyboard: current)
                if rows.count >= 3, rows.prefix(3).allSatisfy({ $0.count == 3 }) {
                    break
                }
            }
            snapshot("\(scenario)_hw_switch\(attempt)")
            tapPhoneGlobe(app, keyboard: current)
        }
        guard rows.count >= 3, rows.prefix(3).allSatisfy({ $0.count == 3 }) else {
            snapshot("\(scenario)_nohaniword")
            print("HANIWORD_BAR no HaniWord kana keys rows=\(rows.map(\.count))")
            return
        }
        let kana: [Character: CGPoint] = [
            "あ": rows[0][0].center, "か": rows[0][1].center, "さ": rows[0][2].center,
            "た": rows[1][0].center, "な": rows[1][1].center, "は": rows[1][2].center,
            "ま": rows[2][0].center, "や": rows[2][1].center, "ら": rows[2][2].center,
        ]
        let current = stableState(app).keyboard
        let enter = CGPoint(x: current.minX + current.width * 0.9, y: (rows[2][0].center.y + (rows.count > 3 ? rows[3][0].center.y : rows[2][0].center.y + 60)) / 2)
        for word in ["さかな", "やまなかたかはまさかなか"] {
            for character in word {
                if let point = kana[character] {
                    tap(app, point)
                    Thread.sleep(forTimeInterval: 0.45)
                }
            }
            Thread.sleep(forTimeInterval: 2.0)
            snapshot("\(scenario)_haniword_\(word.count)")
            tap(app, enter)
            Thread.sleep(forTimeInterval: 0.6)
        }
    }
}
