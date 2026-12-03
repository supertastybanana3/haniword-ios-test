#!/usr/bin/env python3
"""HaniWord の中継 (PC の側)。

この窓に焦点がある間に押したキーを、iPad の HaniWord のキーボードに送る。
iPad の側は、キーボードが見えている間だけ TCP のポート 47890 で待っている (こちらからつなぎに行く。PC の側は待ち受けないので、
Windows のファイアウォールの窓は出ない)。

  py -3 haniword_relay.py                 窓を出す (送り先は窓で選ぶ。relay_config.json に覚える)
  python3 haniword_relay.py --selftest --host 127.0.0.1 --code 246810 --wait 600
                                          窓を出さずに、決まったキーの並びを送って確かめる (組み立ての試験で使う)

送るのはキーだけ。打った中身はファイルにも画面の記録にも残さない (数だけを出す)。
やりとりの形は AzooKeyCore/Sources/HaniWordRelay/HaniWordRelayServer.swift の頭に書いてある。
"""

import argparse
import json
import os
import queue
import select
import shutil
import socket
import subprocess
import sys
import threading
import time

PORT = 47890
CONFIG_PATH = os.path.join(os.path.dirname(os.path.abspath(__file__)), "relay_config.json")
PING_INTERVAL = 2.0
PONG_TIMEOUT = 7.0
RETRY_INTERVAL = 1.0

# Windows の仮想キーコード (Tk の event.keycode)。日本語のキーボードの、日本語入力を切り替えるキー
KEYCODE_KEYS = {
    0x1C: "kana",    # 変換
    0x1D: "eisu",    # 無変換
    0x19: "toggle",  # 半角/全角 (漢字)
    0xF3: "toggle",  # 半角/全角
    0xF4: "toggle",  # 半角/全角
    0xF0: "eisu",    # 英数
    0xF2: "kana",    # カタカナ/ひらがな
}
VK_PROCESSKEY = 0xE5  # Windows の日本語入力がキーを取ったとき

KEYSYM_KEYS = {
    "BackSpace": "bs",
    "Delete": "del",
    "Return": "enter",
    "KP_Enter": "enter",
    "Tab": "tab",
    "ISO_Left_Tab": "tab",
    "Escape": "esc",
    "Left": "left",
    "Right": "right",
    "Up": "up",
    "Down": "down",
    "F6": "f6",
    "F7": "f7",
    "F8": "f8",
    "Henkan": "kana",
    "Henkan_Mode": "kana",
    "Muhenkan": "eisu",
    "Kanji": "toggle",
    "Zenkaku_Hankaku": "toggle",
    "Hiragana_Katakana": "kana",
    "Eisu_toggle": "eisu",
}

# Tk の event.state のビット (Windows)
STATE_SHIFT = 0x0001
STATE_CONTROL = 0x0004
STATE_ALT = 0x20000


def translate(keysym, char, keycode, state):
    """Tk のキーの知らせ 1 つを、送る行 ("t a"・"k bs" など) にする。送らないキーは None"""
    shift = bool(state & STATE_SHIFT)
    control = bool(state & STATE_CONTROL)
    alt = bool(state & STATE_ALT)
    if keycode in KEYCODE_KEYS:
        return "k " + KEYCODE_KEYS[keycode]
    if keysym == "space":
        if control and not alt:
            return "k toggle"
        if alt:
            return None
        return "k sspace" if shift else "k space"
    if keysym in KEYSYM_KEYS:
        if alt or control:
            return None
        return "k " + KEYSYM_KEYS[keysym]
    printable = bool(char) and len(char) == 1 and char.isprintable() and char != " "
    # Ctrl だけ・Alt だけの組み合わせは送らない (AltGr = Ctrl+Alt で出る字は送る)
    if (control or alt) and not (control and alt and printable):
        return None
    if printable:
        return "t " + char
    return None


def load_config():
    try:
        with open(CONFIG_PATH, encoding="utf-8") as f:
            data = json.load(f)
        if isinstance(data, dict):
            return data
    except (OSError, ValueError):
        pass
    return {}


def save_config(config):
    tmp = CONFIG_PATH + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(config, f, ensure_ascii=False, indent=1)
    os.replace(tmp, CONFIG_PATH)


def tailscale_ios_peers():
    """tailscale status から iOS の機器 (iPad) の "IP 名前" を並べる。tailscale が無ければ空"""
    exe = shutil.which("tailscale")
    if not exe and sys.platform == "win32":
        candidate = os.path.join(os.environ.get("ProgramFiles", r"C:\Program Files"), "Tailscale", "tailscale.exe")
        if os.path.exists(candidate):
            exe = candidate
    if not exe:
        return []
    flags = 0x08000000 if sys.platform == "win32" else 0  # CREATE_NO_WINDOW
    try:
        out = subprocess.run([exe, "status"], capture_output=True, text=True, timeout=8,
                             stdin=subprocess.DEVNULL, creationflags=flags).stdout
    except (OSError, subprocess.SubprocessError):
        return []
    peers = []
    for line in out.splitlines():
        cols = line.split()
        if len(cols) >= 4 and cols[3] == "iOS" and cols[0].count(".") == 3:
            state = " ".join(cols[4:])
            mark = "" if "offline" not in state else " (offline)"
            peers.append(f"{cols[0]} {cols[1]}{mark}")
    return peers


class Connection:
    """iPad の受け口との 1 本のつながり"""

    def __init__(self, host, port, timeout=3.0):
        self.sock = socket.create_connection((host, port), timeout=timeout)
        self.sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        self.buffer = b""

    def read_line(self, timeout):
        deadline = time.monotonic() + timeout
        while b"\n" not in self.buffer:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise TimeoutError("返事が来ない")
            self.sock.settimeout(remaining)
            data = self.sock.recv(4096)
            if not data:
                raise ConnectionError("iPad の側が切った")
            self.buffer += data
        line, self.buffer = self.buffer.split(b"\n", 1)
        return line.decode("utf-8", "replace").rstrip("\r")

    def send_line(self, line):
        self.sock.sendall((line + "\n").encode("utf-8"))

    def handshake(self, code):
        """番号を渡す。"ok" なら True、番号が要る・違うなら False"""
        greeting = self.read_line(3.0)
        if not greeting.startswith("HANIWORD_RELAY"):
            raise ConnectionError("HaniWord の中継でない相手")
        self.send_line(f"hello {code}".rstrip())
        reply = self.read_line(3.0)
        if reply == "ok":
            return True
        if reply == "code":
            return False
        raise ConnectionError(f"知らない返事 ({len(reply)} 字)")

    def close(self):
        try:
            self.sock.close()
        except OSError:
            pass


class RelayWorker(threading.Thread):
    """裏の糸。つなぐ・送る・生きているかの確かめ・切れたらつなぎ直す"""

    def __init__(self):
        super().__init__(daemon=True)
        self.lock = threading.Lock()
        self.target = None  # (host, port, code)
        self.enabled = False
        self.connected = False
        self.outbox = queue.Queue()
        self.notices = queue.Queue()  # 窓へ: (種類, 文)
        self.sent = 0

    def configure(self, host, port, code, enabled=True):
        with self.lock:
            self.target = (host, port, code)
            self.enabled = enabled

    def disable(self):
        with self.lock:
            self.enabled = False

    def send(self, line):
        if not self.connected:
            return False
        self.outbox.put(line)
        return True

    def _notice(self, kind, text=""):
        self.notices.put((kind, text))

    def run(self):
        last_error = None
        while True:
            with self.lock:
                enabled, target = self.enabled, self.target
            if not enabled or not target:
                time.sleep(0.2)
                continue
            host, port, code = target
            try:
                conn = Connection(host, port)
            except OSError as e:
                message = "iPad のキーボードが出ていない・つながらない"
                if message != last_error:
                    self._notice("waiting", message)
                    print(f"[relay] connect failed: {type(e).__name__}", flush=True)
                    last_error = message
                time.sleep(RETRY_INTERVAL)
                continue
            last_error = None
            try:
                if not conn.handshake(code):
                    conn.close()
                    self.disable()
                    self._notice("need_code", "")
                    print("[relay] pairing code needed", flush=True)
                    continue
                self.connected = True
                self._notice("connected", host)
                print(f"[relay] connected", flush=True)
                self._pump(conn)
            except (OSError, ConnectionError, TimeoutError) as e:
                self._notice("disconnected", str(e) if isinstance(e, (ConnectionError, TimeoutError)) else type(e).__name__)
                print(f"[relay] disconnected: {type(e).__name__}", flush=True)
            finally:
                self.connected = False
                conn.close()
                # 切れていた間のキーは捨てる (つなぎ直したときにまとめて打たれないように)
                dropped = 0
                while not self.outbox.empty():
                    self.outbox.get_nowait()
                    dropped += 1
                if dropped:
                    print(f"[relay] dropped {dropped} keys", flush=True)
            time.sleep(RETRY_INTERVAL)

    def _pump(self, conn):
        last_ping = time.monotonic()
        last_pong = time.monotonic()
        conn.sock.setblocking(True)
        while True:
            with self.lock:
                if not self.enabled:
                    raise ConnectionError("切った")
            # 送る
            try:
                while True:
                    line = self.outbox.get(timeout=0.02)
                    conn.send_line(line)
                    self.sent += 1
            except queue.Empty:
                pass
            now = time.monotonic()
            if now - last_ping >= PING_INTERVAL:
                conn.send_line("p")
                last_ping = now
            readable, _, _ = select.select([conn.sock], [], [], 0)
            if readable:
                data = conn.sock.recv(4096)
                if not data:
                    raise ConnectionError("iPad の側が切った (キーボードが隠れた)")
                conn.buffer += data
                while b"\n" in conn.buffer:
                    line, conn.buffer = conn.buffer.split(b"\n", 1)
                    if line.strip() == b"p":
                        last_pong = time.monotonic()
            if time.monotonic() - last_pong > PONG_TIMEOUT:
                raise TimeoutError("iPad から応答が無い")


# ---- 窓を出さない確かめ (組み立ての試験で、シミュレーターの中の受け口に送る) ----

SELFTEST_EVENTS = [
    # (keysym, char, keycode, state)
    ("i", "i", 0x49, 0),
    ("P", "P", 0x50, STATE_SHIFT),
    ("a", "a", 0x41, 0),
    ("d", "d", 0x44, 0),
    ("Shift_L", "", 0x10, STATE_SHIFT),  # 送らない
    ("w", "w", 0x57, 0),
    ("o", "o", 0x4F, 0),
    ("space", " ", 0x20, 0),
    ("Return", "\r", 0x0D, 0),
    ("BackSpace", "\x08", 0x08, 0),
    ("Left", "", 0x25, 0),
    ("Right", "", 0x27, 0),
    ("c", "\x03", 0x43, STATE_CONTROL),  # Ctrl+C は送らない
    ("comma", ",", 0xBC, 0),
    ("period", ".", 0xBE, 0),
    ("1", "1", 0x31, 0),
    ("exclam", "!", 0x31, STATE_SHIFT),
    ("at", "@", 0xC0, 0),
    ("Muhenkan", "", 0x1D, 0),
    ("Henkan", "", 0x1C, 0),
    ("Zenkaku_Hankaku", "", 0xF3, 0),
    ("space", " ", 0x20, STATE_CONTROL),
    ("F7", "", 0x76, 0),
    ("F4", "", 0x73, STATE_ALT),  # Alt+F4 は送らない
    ("space", " ", 0x20, STATE_SHIFT),
    ("Tab", "\t", 0x09, 0),
]


def selftest(host, port, code, wait):
    lines = [line for line in (translate(*e) for e in SELFTEST_EVENTS) if line]
    print(f"[selftest] {len(SELFTEST_EVENTS)} events -> {len(lines)} lines", flush=True)
    deadline = time.monotonic() + wait
    # 受け口が立つまで待つ (組み立ての間は断られる)
    while True:
        try:
            conn = Connection(host, port)
            break
        except OSError:
            if time.monotonic() > deadline:
                print("[selftest] FAIL: could not connect", flush=True)
                return 1
            time.sleep(1.0)
    # 番号なし → "code" を返して切られる
    ok = conn.handshake("")
    conn.close()
    if ok:
        print("[selftest] FAIL: accepted without a pairing code", flush=True)
        return 1
    print("[selftest] pairing code was requested", flush=True)
    conn = Connection(host, port)
    if not conn.handshake(code):
        print("[selftest] FAIL: pairing code was rejected", flush=True)
        return 1
    for line in lines:
        conn.send_line(line)
    conn.send_line("p")
    while conn.read_line(5.0) != "p":
        pass
    print(f"[selftest] sent {len(lines)} lines, pong received", flush=True)
    time.sleep(1.0)
    conn.close()
    print("[selftest] OK", flush=True)
    return 0


# ---- 窓 ----

def disable_windows_ime():
    """この窓では Windows の日本語入力を使わない (キーを日本語入力に取られずに、そのまま受ける)"""
    if sys.platform != "win32":
        return
    import ctypes
    try:
        ctypes.windll.imm32.ImmDisableIME(0)
    except (AttributeError, OSError):
        pass
    try:
        ctypes.windll.shcore.SetProcessDpiAwareness(1)
    except (AttributeError, OSError):
        pass


def detach_ime_from_window(widget):
    if sys.platform != "win32":
        return
    import ctypes
    try:
        hwnd = ctypes.c_void_p(widget.winfo_id())
        ctypes.windll.imm32.ImmAssociateContextEx(hwnd, None, 0)
    except Exception:  # noqa: BLE001 (日本語入力を外せなくても窓は使える)
        pass


def run_window(smoke=False):
    disable_windows_ime()
    import tkinter as tk
    from tkinter import simpledialog, ttk

    config = {} if smoke else load_config()
    worker = RelayWorker()
    worker.start()

    root = tk.Tk()
    if smoke:
        root.withdraw()  # 確かめでは窓を見せない
    root.title("HaniWord 中継")
    root.geometry("560x360")
    root.minsize(460, 300)

    top = ttk.Frame(root, padding=8)
    top.pack(fill="x")
    ttk.Label(top, text="iPad:").pack(side="left")
    host_var = tk.StringVar(value=config.get("host", ""))
    host_box = ttk.Combobox(top, textvariable=host_var, width=32)
    host_box.pack(side="left", padx=4)
    connect_button = ttk.Button(top, text="つなぐ")
    connect_button.pack(side="left", padx=4)

    status_var = tk.StringVar(value="iPad の Tailscale の IP (100.x) か LAN の IP を選んで「つなぐ」")
    ttk.Label(root, textvariable=status_var, padding=(8, 0)).pack(fill="x")

    capture = tk.Label(root, text="ここをクリックしてから打つ", relief="groove", font=("Yu Gothic UI", 16),
                       takefocus=1, bg="#f4f4f4", fg="#555")
    capture.pack(fill="both", expand=True, padx=8, pady=8)
    count_var = tk.StringVar(value="")
    ttk.Label(root, textvariable=count_var, padding=(8, 0)).pack(fill="x")
    ttk.Label(root, text="変換 = 日本語　無変換 = 英字　半角/全角・Ctrl+Space = 切り替え　Space = 次候補　↑↓ = 候補　F6/F7/F8 = ひらがな/カタカナ/半角カナで確定",
              padding=8, wraplength=540, foreground="#666").pack(fill="x")
    detach_ime_from_window(capture)

    state = {"connecting": False, "dropped": 0, "ime_warned": False}

    def parse_host():
        text = host_var.get().strip()
        return text.split()[0] if text else ""

    def start_connect():
        host = parse_host()
        if not host:
            status_var.set("送り先 (iPad の IP) を入れてください")
            return
        config["host"] = host
        config.setdefault("port", PORT)
        save_config(config)
        worker.configure(host, int(config.get("port", PORT)), config.get("code", ""))
        state["connecting"] = True
        connect_button.configure(text="切る")
        status_var.set("つないでいます…（iPad で HaniWord のキーボードを出しておく）")
        capture.focus_set()

    def stop_connect():
        worker.disable()
        state["connecting"] = False
        connect_button.configure(text="つなぐ")
        status_var.set("切りました")

    connect_button.configure(command=lambda: stop_connect() if state["connecting"] else start_connect())
    host_box.bind("<Return>", lambda e: start_connect())

    def on_key(event):
        if event.keycode == VK_PROCESSKEY:
            if not state["ime_warned"]:
                status_var.set("Windows の日本語入力がキーを取っています。Windows の入力を英数 (半角) にしてください")
                state["ime_warned"] = True
            return "break"
        line = translate(event.keysym, event.char, event.keycode, event.state)
        if line is None:
            return None if event.keysym not in ("Tab", "ISO_Left_Tab") else "break"
        if worker.send(line):
            count_var.set(f"送ったキー {worker.sent + worker.outbox.qsize()}")
        else:
            state["dropped"] += 1
            count_var.set(f"つながっていないので送らなかったキー {state['dropped']}")
        return "break"

    capture.bind("<KeyPress>", on_key)
    capture.bind("<Button-1>", lambda e: capture.focus_set())
    capture.bind("<FocusIn>", lambda e: capture.configure(bg="#e6f0ff", text="打てます（この窓に焦点がある間、キーを iPad に送る）"))
    capture.bind("<FocusOut>", lambda e: capture.configure(bg="#f4f4f4", text="ここをクリックしてから打つ"))

    def on_need_code():
        stop_connect()
        code = simpledialog.askstring("HaniWord 中継", "iPad の候補欄の左に出た 6 桁の番号を入れてください", parent=root)
        if code and code.strip().isdigit():
            config["code"] = code.strip()
            save_config(config)
            start_connect()
        else:
            status_var.set("番号が要ります。iPad の候補欄の「中継 番号 ……」を見て、もう一度「つなぐ」")

    def poll_notices():
        try:
            while True:
                kind, text = worker.notices.get_nowait()
                if kind == "connected":
                    status_var.set(f"つながっています ({text})。この窓で打つと iPad に入ります")
                    capture.focus_set()
                elif kind == "disconnected":
                    if state["connecting"]:
                        status_var.set(f"切れました ({text})。つなぎ直しています…")
                elif kind == "waiting":
                    if state["connecting"]:
                        status_var.set(f"{text}。iPad で HaniWord のキーボードを出すと、つながります")
                elif kind == "need_code":
                    on_need_code()
                elif kind == "peers":
                    host_box.configure(values=text)
                    if text and not host_var.get():
                        host_var.set(text[0])
        except queue.Empty:
            pass
        root.after(100, poll_notices)

    def fill_peers():
        # 窓の部品は主の糸でだけ触る (知らせの列で渡す)
        worker.notices.put(("peers", tailscale_ios_peers()))

    threading.Thread(target=fill_peers, daemon=True).start()
    root.after(100, poll_notices)
    if smoke:
        # 窓を組み立てて、キーの知らせ 1 つを通して閉じる (つながっていないので数えるだけ)
        class FakeEvent:
            keysym, char, keycode, state = "a", "a", 0x41, 0

        def finish():
            result = on_key(FakeEvent())
            print(f"[smoke] window built, on_key={result}, status={status_var.get()!r}, count={count_var.get()!r}", flush=True)
            root.destroy()

        root.after(1500, finish)
    elif config.get("host"):
        root.after(300, start_connect)
    root.mainloop()


def main():
    parser = argparse.ArgumentParser(description="HaniWord の中継 (PC で押したキーを iPad の HaniWord に送る)")
    parser.add_argument("--selftest", action="store_true", help="窓を出さずに決まったキーの並びを送って確かめる")
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=PORT)
    parser.add_argument("--code", default="")
    parser.add_argument("--wait", type=float, default=30.0, help="--selftest で受け口が立つのを待つ秒")
    parser.add_argument("--smoke", action="store_true", help=argparse.SUPPRESS)
    args = parser.parse_args()
    if args.selftest:
        sys.exit(selftest(args.host, args.port, args.code, args.wait))
    run_window(smoke=args.smoke)


if __name__ == "__main__":
    main()
