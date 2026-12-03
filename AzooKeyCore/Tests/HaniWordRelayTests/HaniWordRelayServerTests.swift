//
//  HaniWordRelayServerTests.swift
//  HaniWord: 中継の受け口 (HaniWordRelayServer) を、同じ機器の中 (127.0.0.1) から BSD のソケットでつないで確かめる。
//
//  testExternalClient は、環境変数 HANIWORD_RELAY_EXTERNAL=1 のときだけ (xcodebuild には TEST_RUNNER_HANIWORD_RELAY_EXTERNAL=1 で渡す)、
//  PC の側の中継 (tools/relay/haniword_relay.py --selftest) が外からつなぎに来るのを待ち、届いた操作の並びを確かめる。
//  シミュレーターは Mac とネットワークを共にするので、Mac の上の Python からシミュレーターの中の受け口につなげる。
//

import Foundation
@testable import HaniWordRelay
import XCTest
#if canImport(Darwin)
import Darwin
#endif

/// 受け口から届いたものを溜める (裏の糸から足す)
private final class EventBox: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [HaniWordRelayServer.Event] = []

    func append(_ event: HaniWordRelayServer.Event) {
        self.lock.lock()
        self.events.append(event)
        self.lock.unlock()
    }

    var all: [HaniWordRelayServer.Event] {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.events
    }

    var commands: [HaniWordRelayCommand] {
        self.all.compactMap {
            if case .command(let command) = $0 { return command }
            return nil
        }
    }

    var states: [HaniWordRelayServer.State] {
        self.all.compactMap {
            if case .state(let state) = $0 { return state }
            return nil
        }
    }

    /// condition が真になるまで待つ (真になったら true)
    func wait(timeout: TimeInterval = 5, until condition: (Snapshot) -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition(Snapshot(states: self.states, commands: self.commands)) {
                return true
            }
            usleep(10_000)
        }
        return condition(Snapshot(states: self.states, commands: self.commands))
    }
}

private struct Snapshot {
    var states: [HaniWordRelayServer.State]
    var commands: [HaniWordRelayCommand]

    var isConnected: Bool {
        self.states.contains { state in
            if case .connected = state {
                return true
            }
            return false
        }
    }

    var hasAskedForCode: Bool {
        self.states.contains { state in
            if case .pairing = state {
                return true
            }
            return false
        }
    }

    func connectedPeers() -> [String] {
        self.states.compactMap { state in
            if case .connected(let peer) = state {
                return peer
            }
            return nil
        }
    }
}

/// 試験の側の、つなぎに行く相手 (PC の中継の代わり)
private final class TestClient {
    let fd: Int32
    private var pending: [UInt8] = []

    init?(port: UInt16) {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var yes: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else {
            close(fd)
            return nil
        }
        self.fd = fd
    }

    deinit {
        close(self.fd)
    }

    func sendLine(_ line: String) {
        let bytes = Array((line + "\n").utf8)
        let fd = self.fd
        _ = bytes.withUnsafeBytes { send(fd, $0.baseAddress, $0.count, 0) }
    }

    /// 1 行読む。切れたら nil
    func readLine() -> String? {
        var buffer = [UInt8](repeating: 0, count: 1024)
        while true {
            if let newline = self.pending.firstIndex(of: 0x0A) {
                let line = String(decoding: self.pending[..<newline], as: UTF8.self)
                self.pending.removeSubrange(...newline)
                return line
            }
            let count = recv(self.fd, &buffer, buffer.count, 0)
            if count <= 0 {
                return nil
            }
            self.pending.append(contentsOf: buffer[0 ..< count])
        }
    }
}

final class HaniWordRelayServerTests: XCTestCase {
    func testCommandParsing() {
        XCTAssertEqual(HaniWordRelayCommand(line: "t a"), .text("a"))
        XCTAssertEqual(HaniWordRelayCommand(line: "t A"), .text("A"))
        XCTAssertEqual(HaniWordRelayCommand(line: "t ,"), .text(","))
        XCTAssertEqual(HaniWordRelayCommand(line: "t  "), .text(" "))
        XCTAssertEqual(HaniWordRelayCommand(line: "k bs"), .key(.backspace))
        XCTAssertEqual(HaniWordRelayCommand(line: "k sspace"), .key(.shiftSpace))
        XCTAssertEqual(HaniWordRelayCommand(line: "k toggle"), .key(.toggle))
        XCTAssertNil(HaniWordRelayCommand(line: "t "))
        XCTAssertNil(HaniWordRelayCommand(line: "t \u{07}"))
        XCTAssertNil(HaniWordRelayCommand(line: "t \t"))
        XCTAssertNil(HaniWordRelayCommand(line: "k nothing"))
        XCTAssertNil(HaniWordRelayCommand(line: "hello"))
        XCTAssertNil(HaniWordRelayCommand(line: ""))
    }

    func testPairingCodeIsKept() {
        let defaults = UserDefaults(suiteName: "HaniWordRelayTests.\(UUID().uuidString)")!
        let code = HaniWordRelayServer.pairingCode(in: defaults)
        XCTAssertEqual(code.count, 6)
        XCTAssertTrue(code.allSatisfy(\.isNumber))
        XCTAssertEqual(HaniWordRelayServer.pairingCode(in: defaults), code)
    }

    func testPairingThenCommands() throws {
        let box = EventBox()
        let port: UInt16 = 47_991
        let server = HaniWordRelayServer(port: port, pairingCode: "135790") { box.append($0) }
        server.start()
        defer { server.stop() }
        XCTAssertTrue(box.wait { $0.states.contains(.listening(port: port)) }, "\(box.states)")

        // 番号が違う → "code" を返して切り、番号を出す
        do {
            let client = try XCTUnwrap(TestClient(port: port))
            XCTAssertEqual(client.readLine(), "HANIWORD_RELAY 1")
            client.sendLine("hello 000000")
            XCTAssertEqual(client.readLine(), "code")
            XCTAssertNil(client.readLine())
        }
        XCTAssertTrue(box.wait { $0.states.contains(.pairing(code: "135790")) }, "\(box.states)")

        // 番号が合う → ok、操作が順に届く、p には p を返す
        let client = try XCTUnwrap(TestClient(port: port))
        XCTAssertEqual(client.readLine(), "HANIWORD_RELAY 1")
        client.sendLine("hello 135790")
        XCTAssertEqual(client.readLine(), "ok")
        XCTAssertTrue(box.wait { $0.connectedPeers() == ["127.0.0.1"] }, "\(box.states)")
        for line in ["t i", "t P", "t a", "t d", "k space", "t \u{07}", "k enter", "k bs", "k left", "t 、", "k eisu"] {
            client.sendLine(line)
        }
        client.sendLine("p")
        XCTAssertEqual(client.readLine(), "p")
        let expected: [HaniWordRelayCommand] = [
            .text("i"), .text("P"), .text("a"), .text("d"), .key(.space), .key(.enter), .key(.backspace), .key(.left), .text("、"), .key(.eisu),
        ]
        XCTAssertTrue(box.wait { $0.commands == expected }, "\(box.commands)")

        // 閉じると相手から見てすぐ切れる
        server.stop()
        XCTAssertNil(client.readLine())
        XCTAssertTrue(box.wait { $0.states.last == .stopped }, "\(box.states)")
    }

    func testManyWrongCodesStopListening() throws {
        let box = EventBox()
        let port: UInt16 = 47_992
        let server = HaniWordRelayServer(port: port, pairingCode: "111111") { box.append($0) }
        server.start()
        defer { server.stop() }
        XCTAssertTrue(box.wait { $0.states.contains(.listening(port: port)) })
        for _ in 0 ..< HaniWordRelayServer.maxPairingFailures {
            let client = try XCTUnwrap(TestClient(port: port))
            XCTAssertEqual(client.readLine(), "HANIWORD_RELAY 1")
            client.sendLine("hello")
            XCTAssertEqual(client.readLine(), "code")
        }
        XCTAssertTrue(box.wait { $0.states.contains(.failed("番号の間違いが多い")) }, "\(box.states)")
        XCTAssertTrue(box.wait { $0.states.last == .stopped }, "\(box.states)")
        XCTAssertNil(TestClient(port: port), "番号の間違いが多いのに、まだ待っている")
    }

    /// 閉じてすぐ同じポートでまた開ける (キーボードを隠してすぐ出したとき)
    func testRestartOnSamePort() throws {
        let port: UInt16 = 47_993
        for round in 0 ..< 3 {
            let box = EventBox()
            let server = HaniWordRelayServer(port: port, pairingCode: "222222") { box.append($0) }
            server.start()
            XCTAssertTrue(box.wait { $0.states.contains(.listening(port: port)) }, "round \(round): \(box.states)")
            let client = try XCTUnwrap(TestClient(port: port))
            XCTAssertEqual(client.readLine(), "HANIWORD_RELAY 1")
            client.sendLine("hello 222222")
            XCTAssertEqual(client.readLine(), "ok")
            server.stop()
            XCTAssertTrue(box.wait { $0.states.last == .stopped }, "round \(round): \(box.states)")
        }
    }

    /// 閉じた直後 (前の受け口がまだ閉じきらないうち) に開いても、少し待って開ける
    func testImmediateRestart() throws {
        let port: UInt16 = 47_995
        let first = EventBox()
        let a = HaniWordRelayServer(port: port, pairingCode: "444444") { first.append($0) }
        a.start()
        XCTAssertTrue(first.wait { $0.states.contains(.listening(port: port)) })
        a.stop()
        let second = EventBox()
        let b = HaniWordRelayServer(port: port, pairingCode: "444444") { second.append($0) }
        b.start()
        defer { b.stop() }
        XCTAssertTrue(second.wait { $0.states.contains(.listening(port: port)) }, "\(second.states)")
        let client = try XCTUnwrap(TestClient(port: port))
        XCTAssertEqual(client.readLine(), "HANIWORD_RELAY 1")
    }

    /// 新しい相手が来たら、前の相手を切って替える
    func testNewClientReplacesOld() throws {
        let box = EventBox()
        let port: UInt16 = 47_994
        let server = HaniWordRelayServer(port: port, pairingCode: "333333") { box.append($0) }
        server.start()
        defer { server.stop() }
        XCTAssertTrue(box.wait { $0.states.contains(.listening(port: port)) })
        let first = try XCTUnwrap(TestClient(port: port))
        XCTAssertEqual(first.readLine(), "HANIWORD_RELAY 1")
        first.sendLine("hello 333333")
        XCTAssertEqual(first.readLine(), "ok")
        let second = try XCTUnwrap(TestClient(port: port))
        XCTAssertEqual(second.readLine(), "HANIWORD_RELAY 1")
        XCTAssertNil(first.readLine(), "前の相手が切れていない")
        second.sendLine("hello 333333")
        XCTAssertEqual(second.readLine(), "ok")
        second.sendLine("t x")
        XCTAssertTrue(box.wait { $0.commands == [.text("x")] }, "\(box.commands)")
    }

    /// PC の側の中継 (Python) が外からつなぎに来るのを待つ。HANIWORD_RELAY_EXTERNAL=1 のときだけ
    func testExternalClient() throws {
        guard ProcessInfo.processInfo.environment["HANIWORD_RELAY_EXTERNAL"] == "1" else {
            throw XCTSkip("HANIWORD_RELAY_EXTERNAL=1 のときだけ")
        }
        let box = EventBox()
        let server = HaniWordRelayServer(port: HaniWordRelayServer.defaultPort, pairingCode: "246810") { box.append($0) }
        server.start()
        defer { server.stop() }
        NSLog("HANIWORD_RELAY_TEST waiting for external client on port %d", Int(HaniWordRelayServer.defaultPort))
        // Python の --selftest が打つ並び (tools/relay/haniword_relay.py の SELFTEST_EVENTS と合わせる)
        let expected: [HaniWordRelayCommand] = [
            .text("i"), .text("P"), .text("a"), .text("d"), .text("w"), .text("o"),
            .key(.space), .key(.enter), .key(.backspace), .key(.left), .key(.right),
            .text(","), .text("."), .text("1"), .text("!"), .text("@"),
            .key(.eisu), .key(.kana), .key(.toggle), .key(.toggle), .key(.f7), .key(.shiftSpace), .key(.tab),
        ]
        let done = box.wait(timeout: 900) { $0.commands.count >= expected.count }
        // 最後に Python が切るのを少し待って、記録 (種類ごとの数) を出させる
        _ = box.wait(timeout: 5) { $0.states.filter { $0 == .listening(port: HaniWordRelayServer.defaultPort) }.count >= 2 }
        NSLog("HANIWORD_RELAY_TEST states=%@", "\(box.states)")
        NSLog("HANIWORD_RELAY_TEST received=%d expected=%d", box.commands.count, expected.count)
        XCTAssertTrue(done, "外からの中継が来なかった")
        XCTAssertEqual(box.commands, expected)
        let snapshot = Snapshot(states: box.states, commands: box.commands)
        XCTAssertTrue(snapshot.hasAskedForCode, "番号なしでつないだときに番号を求めていない")
        XCTAssertTrue(snapshot.isConnected)
    }
}
