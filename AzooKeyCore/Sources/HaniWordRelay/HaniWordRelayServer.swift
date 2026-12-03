//
//  HaniWordRelayServer.swift
//  HaniWord: 外の機器 (PC など) で受けたキーを、ネットワークでキーボードの拡張に届ける「中継」の受け口。
//
//  キーボードの拡張が見えている間だけ、TCP のポートを開いて待つ (PC の側からつなぎに来る)。
//  iOS のローカルネットワークの許可は、待ち受けて受け入れる TCP には要らない (TN3179 の表) ので、許可の窓を出せない拡張でも開ける。
//  ネットワークを使うので、キーボードのフルアクセスは要る。
//
//  やりとりは 1 行ずつの UTF-8 (行の終わりは \n):
//    受け口 → PC : "HANIWORD_RELAY 1"          (つながったとき)
//    PC → 受け口 : "hello <番号>"               (最初の行。番号は拡張が覚えている 6 桁)
//    受け口 → PC : "ok" か "code"              (code は番号が違う。受け口は番号を候補欄に出して切る)
//    PC → 受け口 : "t <字>" (字を打つ)・"k <キーの名前>" (特別なキー)・"p" (生きているかの確かめ、受け口は "p" を返す)
//  打った中身は記録しない (NSLog には状態と、キーの種類ごとの数だけを出す)。
//

import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// 中継で届いた 1 つの操作
public enum HaniWordRelayCommand: Equatable, Sendable {
    /// 字を打つ (画面の文字キーを押したのと同じ)
    case text(String)
    /// 特別なキー
    case key(Key)

    public enum Key: String, CaseIterable, Sendable {
        case backspace = "bs"
        case delete = "del"
        case enter
        case space
        case shiftSpace = "sspace"
        case tab
        case escape = "esc"
        case left
        case right
        case up
        case down
        /// 日本語 (ローマ字かな) の面へ
        case kana
        /// 英字の面へ
        case eisu
        /// 日本語と英字を切り替える
        case toggle
        /// 入力中の文字列を ひらがな・カタカナ・半角カタカナ で確定する
        case f6
        case f7
        case f8
    }

    /// 1 行を読む。知らない形は nil
    public init?(line: String) {
        if line.hasPrefix("t ") {
            let text = String(line.dropFirst(2))
            // 1 回に打つのは数字 (キー 1 つ分)。改行などの制御文字は受けない (改行は k enter で送る)
            guard !text.isEmpty, text.count <= 8,
                  !text.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else {
                return nil
            }
            self = .text(text)
        } else if line.hasPrefix("k ") {
            guard let key = Key(rawValue: String(line.dropFirst(2))) else {
                return nil
            }
            self = .key(key)
        } else {
            return nil
        }
    }
}

/// 中継の受け口。start で裏の糸を立てて待ち、stop で閉じる。1 つの物は 1 回だけ使う (もう一度開くときは新しく作る)
public final class HaniWordRelayServer: @unchecked Sendable {
    public static let defaultPort: UInt16 = 47_890
    /// 番号の間違いがこの回数になったら、その回は待つのをやめる (キーボードを出し直すとまた待つ)
    public static let maxPairingFailures = 5

    public enum State: Equatable, Sendable {
        /// 待っている (つながっている相手は無い)
        case listening(port: UInt16)
        /// 番号が無い・違う相手が来た。番号を候補欄に出して、PC の側で入れてもらう
        case pairing(code: String)
        /// つながっている (peer は相手のアドレス)
        case connected(peer: String)
        /// 開けなかった・やめた
        case failed(String)
        case stopped
    }

    public enum Event: Equatable, Sendable {
        case state(State)
        case command(HaniWordRelayCommand)
    }

    public let port: UInt16
    private let pairingCode: String
    /// 裏の糸から呼ぶ (呼ぶ側が主の糸へ回す)
    private let onEvent: @Sendable (Event) -> Void

    private let lock = NSLock()
    private var started = false
    private var stopRequested = false
    /// stop から起こすための管 (読む側・書く側)
    private var wakeRead: Int32 = -1
    private var wakeWrite: Int32 = -1
    /// 今つながっている相手 (stop ですぐに切るため、lock の中で触る)
    private var clientFD: Int32 = -1

    public init(port: UInt16 = HaniWordRelayServer.defaultPort, pairingCode: String, onEvent: @escaping @Sendable (Event) -> Void) {
        self.port = port
        self.pairingCode = pairingCode
        self.onEvent = onEvent
    }

    /// 拡張の自分の置き場 (UserDefaults) に覚えた 6 桁の番号。無ければ作って覚える
    public static func pairingCode(in defaults: UserDefaults, key: String = "haniword_relay_pairing_code") -> String {
        if let code = defaults.string(forKey: key), code.count == 6, code.allSatisfy(\.isASCII), code.allSatisfy(\.isNumber) {
            return code
        }
        let code = String(format: "%06ld", Int.random(in: 0 ..< 1_000_000))
        defaults.set(code, forKey: key)
        return code
    }

    /// 待ち受けを始める (裏の糸)。開けなかったら .failed を知らせる
    public func start() {
        self.lock.lock()
        guard !self.started else {
            self.lock.unlock()
            return
        }
        self.started = true
        var fds: [Int32] = [-1, -1]
        if pipe(&fds) == 0 {
            self.wakeRead = fds[0]
            self.wakeWrite = fds[1]
        }
        self.lock.unlock()
        let thread = Thread { [self] in
            self.run()
        }
        thread.name = "HaniWordRelay"
        thread.start()
    }

    /// 閉じる。つながっている相手はすぐ切る (相手から見ると、キーボードが隠れたらすぐに切れる)
    public func stop() {
        self.lock.lock()
        defer { self.lock.unlock() }
        guard !self.stopRequested else {
            return
        }
        self.stopRequested = true
        if self.clientFD >= 0 {
            _ = shutdown(self.clientFD, Int32(SHUT_RDWR))
        }
        if self.wakeWrite >= 0 {
            var byte: UInt8 = 1
            _ = write(self.wakeWrite, &byte, 1)
        }
    }

    private var isStopRequested: Bool {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.stopRequested
    }

    private func setClient(_ fd: Int32) {
        self.lock.lock()
        self.clientFD = fd
        self.lock.unlock()
    }

    private static func log(_ message: String) {
        NSLog("HANIWORD_RELAY %@", message)
    }

    // MARK: 裏の糸

    /// 1 つの相手とのやりとりの状態
    private struct Client {
        var fd: Int32
        var peer: String
        var buffer: [UInt8] = []
        var paired = false
        var textCount = 0
        var keyCounts: [String: Int] = [:]
        var pingCount = 0
    }

    private func run() {
        let listenFD = self.openListener()
        guard listenFD >= 0 else {
            self.closeWake()
            return
        }
        Self.log("listen port=\(self.port)")
        self.onEvent(.state(.listening(port: self.port)))

        var client: Client?
        var failures = 0
        var buffer = [UInt8](repeating: 0, count: 4096)

        loop: while !self.isStopRequested {
            var pollFDs: [pollfd] = [
                pollfd(fd: listenFD, events: Int16(POLLIN), revents: 0),
                pollfd(fd: self.wakeRead, events: Int16(POLLIN), revents: 0),
            ]
            if let client {
                pollFDs.append(pollfd(fd: client.fd, events: Int16(POLLIN), revents: 0))
            }
            let ready = poll(&pollFDs, nfds_t(pollFDs.count), 1000)
            if ready < 0 {
                if errno == EINTR {
                    continue
                }
                Self.log("poll failed errno=\(errno)")
                self.onEvent(.state(.failed("poll \(errno)")))
                break
            }
            if self.isStopRequested {
                break
            }
            // 新しい相手。前の相手は切って替える (PC が眠って切れずに残った相手が居ても、つなぎ直せるように)
            if pollFDs[0].revents & Int16(POLLIN) != 0 {
                if let accepted = self.acceptClient(listenFD) {
                    if let old = client {
                        self.closeClient(old, reason: "replaced")
                    }
                    client = Client(fd: accepted.fd, peer: accepted.peer)
                    self.setClient(accepted.fd)
                    Self.log("accept peer=\(accepted.peer)")
                    self.sendLine("HANIWORD_RELAY 1", to: accepted.fd)
                }
                continue
            }
            guard var current = client, pollFDs.count > 2, pollFDs[2].revents != 0 else {
                continue
            }
            let count = recv(current.fd, &buffer, buffer.count, 0)
            if count <= 0 {
                self.closeClient(current, reason: count == 0 ? "eof" : "recv errno=\(errno)")
                client = nil
                self.onEvent(.state(.listening(port: self.port)))
                continue
            }
            current.buffer.append(contentsOf: buffer[0 ..< count])
            // 行の長さに上限 (おかしな相手で溜め込まない)
            if current.buffer.count > 16_384 {
                self.closeClient(current, reason: "line too long")
                client = nil
                self.onEvent(.state(.listening(port: self.port)))
                continue
            }
            var keep = true
            while keep, let newline = current.buffer.firstIndex(of: 0x0A) {
                let lineBytes = current.buffer[current.buffer.startIndex ..< newline]
                current.buffer.removeSubrange(current.buffer.startIndex ... newline)
                var line = String(decoding: lineBytes, as: UTF8.self)
                if line.hasSuffix("\r") {
                    line.removeLast()
                }
                if !current.paired {
                    // 最初の行は "hello <番号>"
                    let code = line.hasPrefix("hello") ? line.dropFirst(5).trimmingCharacters(in: .whitespaces) : ""
                    if code == self.pairingCode {
                        current.paired = true
                        self.sendLine("ok", to: current.fd)
                        Self.log("paired peer=\(current.peer)")
                        self.onEvent(.state(.connected(peer: current.peer)))
                    } else {
                        failures += 1
                        self.sendLine("code", to: current.fd)
                        Self.log("pairing needed peer=\(current.peer) given=\(code.isEmpty ? "none" : "wrong") failures=\(failures)")
                        self.closeClient(current, reason: "pairing")
                        keep = false
                        if failures >= Self.maxPairingFailures {
                            Self.log("too many pairing failures, stop listening")
                            self.onEvent(.state(.failed("番号の間違いが多い")))
                            client = nil
                            break loop
                        }
                        self.onEvent(.state(.pairing(code: self.pairingCode)))
                    }
                    continue
                }
                if line == "p" {
                    current.pingCount += 1
                    self.sendLine("p", to: current.fd)
                    continue
                }
                guard let command = HaniWordRelayCommand(line: line) else {
                    current.keyCounts["unknown", default: 0] += 1
                    continue
                }
                switch command {
                case .text:
                    current.textCount += 1
                case .key(let key):
                    current.keyCounts[key.rawValue, default: 0] += 1
                }
                self.onEvent(.command(command))
            }
            client = keep ? current : nil
        }

        if let client {
            self.closeClient(client, reason: "stop")
        }
        close(listenFD)
        self.closeWake()
        Self.log("stopped")
        self.onEvent(.state(.stopped))
    }

    private func closeWake() {
        self.lock.lock()
        defer { self.lock.unlock() }
        if self.wakeRead >= 0 {
            close(self.wakeRead)
            self.wakeRead = -1
        }
        if self.wakeWrite >= 0 {
            close(self.wakeWrite)
            self.wakeWrite = -1
        }
    }

    /// 相手を切る。打った中身は残さず、種類ごとの数だけを記録に出す
    private func closeClient(_ client: Client, reason: String) {
        self.lock.lock()
        if self.clientFD == client.fd {
            self.clientFD = -1
        }
        self.lock.unlock()
        close(client.fd)
        let keys = client.keyCounts.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ",")
        Self.log("closed peer=\(client.peer) reason=\(reason) text=\(client.textCount) keys=[\(keys)] pings=\(client.pingCount)")
    }

    private func sendLine(_ line: String, to fd: Int32) {
        let bytes = Array((line + "\n").utf8)
        #if canImport(Darwin)
        let flags: Int32 = 0  // SIGPIPE は SO_NOSIGPIPE で止めている
        #else
        let flags = Int32(MSG_NOSIGNAL)
        #endif
        _ = bytes.withUnsafeBytes { raw in
            send(fd, raw.baseAddress, raw.count, flags)
        }
    }

    /// IPv6 と IPv4 の両方で待つ (Tailscale の 100.x も、LAN の 192.168.x も、同じ機器の中の 127.0.0.1 も)
    private func openListener() -> Int32 {
        #if canImport(Darwin)
        let fd = socket(AF_INET6, SOCK_STREAM, 0)
        #else
        let fd = socket(AF_INET6, Int32(SOCK_STREAM.rawValue), 0)
        #endif
        guard fd >= 0 else {
            Self.log("socket failed errno=\(errno)")
            self.onEvent(.state(.failed("socket \(errno)")))
            return -1
        }
        var yes: Int32 = 1
        var no: Int32 = 0
        let size = socklen_t(MemoryLayout<Int32>.size)
        _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, size)
        _ = setsockopt(fd, Int32(IPPROTO_IPV6), IPV6_V6ONLY, &no, size)
        var address = sockaddr_in6()
        #if canImport(Darwin)
        address.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        #endif
        address.sin6_family = sa_family_t(AF_INET6)
        address.sin6_port = self.port.bigEndian
        // sin6_addr は 0 のまま (どのアドレスでも受ける)
        // 前の受け口 (キーボードを隠してすぐ出したとき) がまだ閉じきっていなければ、少し待って結び直す
        var bound: Int32 = -1
        for _ in 0 ..< 20 {
            bound = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size))
                }
            }
            if bound == 0 || errno != EADDRINUSE || self.isStopRequested {
                break
            }
            usleep(100_000)
        }
        guard bound == 0, listen(fd, 4) == 0 else {
            let error = errno
            close(fd)
            Self.log("bind/listen failed port=\(self.port) errno=\(error)")
            self.onEvent(.state(.failed("ポート \(self.port) を開けない (\(error))")))
            return -1
        }
        return fd
    }

    private func acceptClient(_ listenFD: Int32) -> (fd: Int32, peer: String)? {
        var storage = sockaddr_storage()
        var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
        let fd = withUnsafeMutablePointer(to: &storage) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                accept(listenFD, $0, &length)
            }
        }
        guard fd >= 0 else {
            Self.log("accept failed errno=\(errno)")
            return nil
        }
        #if canImport(Darwin)
        var yes: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        #endif
        var host = [CChar](repeating: 0, count: 256)
        let named = withUnsafePointer(to: &storage) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getnameinfo($0, length, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            }
        }
        var peer = named == 0 ? host.withUnsafeBufferPointer { String(cString: $0.baseAddress!) } : "?"
        if peer.hasPrefix("::ffff:") {
            peer.removeFirst(7)
        }
        return (fd: fd, peer: peer)
    }
}
