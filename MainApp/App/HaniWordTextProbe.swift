#if HANIWORD_TEXT_PROBE
import AzooKeyUtils
import KeyboardViews
import SwiftUI
import UIKit
import WebKit

/// HaniWord: シミュレーターで本物のキーボード (拡張) を動かす試験 (azooKeyUITests の HaniWordMarkedRangeUITests) の入力欄。
/// 組み立ての条件 HANIWORD_TEXT_PROBE を付けたときだけ入る (配る版には入らない)。起動の引数 -HaniWordTextProbe uikit|swiftui で出す。
/// 下線の字 (marked text) の範囲・選択・文書・キーボードの枠を、試験が読める札 (probe-state) に出し、変わるたびに probe-history に足す
enum HaniWordTextProbe {
    static var mode: String? {
        UserDefaults.standard.string(forKey: "HaniWordTextProbe")
    }

    @MainActor static func applyLaunchSettings() {
        if let live = UserDefaults.standard.string(forKey: "HaniWordTextProbeLive") {
            LiveConversionInputMode.value = live == "1"
        }
    }
}

private struct HaniWordProbeCandidate: ResultViewItemData {
    let inputable = true
    let text: String
    var label: ResultViewItemLabelStyle { .text(text) }
    #if DEBUG
    func getDebugInformation() -> String { text }
    #endif
}

/// 候補の列を本物の指の動きで送ったとき、「一覧を替えずに待つ」の印が付いて外れるかを見る画面 (起動の引数 -HaniWordTextProbe candidates)。
/// アプリの中に候補欄とキーを出し、印を札 (probe-state) に、印の移り変わりを probe-history に出す
struct HaniWordCandidateScrollProbeView: View {
    @StateObject private var states: VariableStates
    @State private var held = false
    @State private var history = ""
    @State private var frame: CGRect = .zero
    private let size = CGSize(width: UIScreen.main.bounds.width, height: 400)

    init() {
        let states = VariableStates(
            interfaceWidth: UIScreen.main.bounds.width,
            orientation: .vertical,
            clipboardHistoryManagerConfig: ClipboardHistoryManagerConfig(),
            tabManagerConfig: TabManagerConfig(),
            userDefaults: UserDefaults.standard
        )
        states.setTabForPreview(.qwerty_hira)
        self._states = StateObject(wrappedValue: states)
    }

    private func show(_ count: Int = 50, long: Bool, typed: Bool) {
        if typed {
            states.candidateScroll.reset()
        }
        states.resultModel.setResults((0 ..< count).map {
            HaniWordProbeCandidate(text: long && $0 == 0 ? String(repeating: "山の上の空気", count: 12) : "候補\($0)")
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 24) {
                Button("short") { show(long: false, typed: true) }.accessibilityIdentifier("probe-short")
                Button("long") { show(long: true, typed: true) }.accessibilityIdentifier("probe-long")
                Button("few") { show(2, long: false, typed: true) }.accessibilityIdentifier("probe-few")
                Button("refined") { show(long: true, typed: false) }.accessibilityIdentifier("probe-refined")
            }
            Text("held=\(held ? 1 : 0) bar=\(Int(frame.minX)),\(Int(frame.minY)),\(Int(frame.width)),\(Int(frame.height))")
                .accessibilityIdentifier("probe-state")
            Text("history=\(history)")
                .accessibilityIdentifier("probe-history")
            KeyboardView<AzooKeyKeyboardViewExtension>(defaultTab: .qwerty_hira)
                .environmentObject(states)
                .themeEnvironment(AzooKeySpecificTheme.nativePad)
                .environment(\.showMessage, false)
                .frame(width: size.width, height: size.height)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
            Spacer()
        }
        .task {
            while !Task.isCancelled {
                let now = states.candidateScroll.isHeld
                if now != held {
                    held = now
                    history += now ? "1" : "0"
                }
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
        }
    }
}

struct HaniWordTextProbeView: UIViewControllerRepresentable {
    let mode: String

    func makeUIViewController(context: Context) -> HaniWordTextProbeViewController {
        HaniWordTextProbeViewController(mode: mode)
    }

    func updateUIViewController(_ controller: HaniWordTextProbeViewController, context: Context) {}
}

/// SwiftUI の複数行の欄 (よくある作りの入力欄の代わり)
@MainActor private final class HaniWordProbeSwiftUIModel: ObservableObject {
    @Published var text: String

    init(text: String) {
        self.text = text
    }
}

private struct HaniWordProbeSwiftUIField: View {
    @ObservedObject var model: HaniWordProbeSwiftUIModel

    var body: some View {
        TextField("", text: $model.text, axis: .vertical)
            .font(.system(size: 24))
            .lineLimit(1...6)
            .padding(8)
    }
}

final class HaniWordTextProbeViewController: UIViewController, UITextViewDelegate {
    private let mode: String
    /// 起動の引数では改行が渡らないので ⏎ で書く
    private let initialText = (UserDefaults.standard.string(forKey: "HaniWordTextProbeText") ?? "").replacingOccurrences(of: "⏎", with: "\n")
    private let initialCursor = UserDefaults.standard.integer(forKey: "HaniWordTextProbeCursor")
    /// 試験が指で叩く位置 (この字の数の所のカーソルの絵の真ん中)。既定は始めのカーソルの所
    private lazy var tapOffset = UserDefaults.standard.object(forKey: "HaniWordTextProbeTapOffset") == nil ? initialCursor : UserDefaults.standard.integer(forKey: "HaniWordTextProbeTapOffset")
    private let stateLabel = UILabel()
    private let historyLabel = UILabel()
    private var textView: UITextView?
    private var hosting: UIHostingController<HaniWordProbeSwiftUIField>?
    private lazy var swiftUIModel = HaniWordProbeSwiftUIModel(text: initialText)
    /// Web の欄 (web: contenteditable・webtextarea: textarea)。文書・選択・合成 (composition) は JavaScript から読む
    private var webView: WKWebView?
    private var webState: [String: Any] = [:]
    private var history: [String] = []
    private var keyboardFrame: CGRect = .zero
    private var timer: Timer?
    private var focused = false

    init(mode: String) {
        self.mode = mode
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let field: UIView
        if mode == "swiftui" {
            let hosting = UIHostingController(rootView: HaniWordProbeSwiftUIField(model: swiftUIModel))
            addChild(hosting)
            hosting.didMove(toParent: self)
            self.hosting = hosting
            field = hosting.view
        } else if mode == "web" || mode == "webtextarea" {
            let webView = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
            webView.loadHTMLString(Self.html(text: initialText, textarea: mode == "webtextarea"), baseURL: nil)
            self.webView = webView
            field = webView
        } else {
            let textView = UITextView()
            textView.font = .systemFont(ofSize: 24)
            textView.text = initialText
            textView.delegate = self
            textView.autocorrectionType = .no
            self.textView = textView
            field = textView
        }
        field.layer.borderWidth = 1
        field.layer.borderColor = UIColor.gray.cgColor
        for label in [stateLabel, historyLabel] {
            label.numberOfLines = 0
            label.font = .monospacedSystemFont(ofSize: 9, weight: .regular)
            label.textColor = .darkGray
        }
        stateLabel.accessibilityIdentifier = "probe-state"
        historyLabel.accessibilityIdentifier = "probe-history"
        // 試験が押す釦: カーソルを決めた所へ (指で文を叩くと語の端に寄るので)・欄を離す (キーボードを下げる)
        let moveButton = UIButton(type: .system)
        moveButton.setTitle("move", for: .normal)
        moveButton.accessibilityIdentifier = "probe-move"
        moveButton.addTarget(self, action: #selector(moveCaret), for: .touchUpInside)
        let resignButton = UIButton(type: .system)
        resignButton.setTitle("resign", for: .normal)
        resignButton.accessibilityIdentifier = "probe-resign"
        resignButton.addTarget(self, action: #selector(resign), for: .touchUpInside)
        // チャットのアプリの送信ボタンの真似: 欄を空にする (カーソルは欄に残す。キーボードは確定の手を経ない)
        let sendButton = UIButton(type: .system)
        sendButton.setTitle("send", for: .normal)
        sendButton.accessibilityIdentifier = "probe-send"
        sendButton.addTarget(self, action: #selector(sendAndClear), for: .touchUpInside)
        // 送信で欄を空にした直後に、キーボードの側の書き込み (手が止まったあとの清書) が遅れて届いた形の真似
        let sendLateButton = UIButton(type: .system)
        sendLateButton.setTitle("send-late", for: .normal)
        sendLateButton.accessibilityIdentifier = "probe-send-late"
        sendLateButton.addTarget(self, action: #selector(sendThenLateMarkedText), for: .touchUpInside)
        let buttons = UIStackView(arrangedSubviews: [moveButton, resignButton, sendButton, sendLateButton, UIView()])
        buttons.axis = .horizontal
        buttons.spacing = 24
        let stack = UIStackView(arrangedSubviews: [field, buttons, stateLabel, historyLabel])
        stack.axis = .vertical
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            field.heightAnchor.constraint(equalToConstant: 200),
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardFrameWillChange(_:)), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardFrameWillChange(_:)), name: UIResponder.keyboardDidShowNotification, object: nil)
        timer = Timer.scheduledTimer(timeInterval: 0.05, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            self?.focus()
        }
    }

    private func focus() {
        if webView != nil {
            // Web の欄は JavaScript から字の位置を決めるだけ (キーボードは試験が指で叩いて出す)
            webView?.evaluateJavaScript("place(\(initialCursor))")
            focused = true
            return
        }
        guard !focused, let input = findInput() else {
            if !focused {
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 200_000_000)
                    self?.focus()
                }
            }
            return
        }
        focused = true
        input.becomeFirstResponder()
        if let position = input.position(from: input.beginningOfDocument, offset: initialCursor) {
            input.selectedTextRange = input.textRange(from: position, to: position)
        }
    }

    /// uikit_attr: 文が変わるたびに全体の飾りを付け直す欄 (色付けなどをする入力欄によくある作り)。
    /// uikit_reassign: 文が変わるたびに文を入れ直す欄 (中の文を自分の値から書き戻す作り)
    func textViewDidChange(_ textView: UITextView) {
        if mode == "uikit_attr" {
            let storage = textView.textStorage
            storage.beginEditing()
            storage.setAttributes([.font: UIFont.systemFont(ofSize: 24), .foregroundColor: UIColor.label], range: NSRange(location: 0, length: storage.length))
            storage.endEditing()
        } else if mode == "uikit_reassign" {
            let selection = textView.selectedRange
            textView.attributedText = NSAttributedString(string: textView.text, attributes: [.font: UIFont.systemFont(ofSize: 24), .foregroundColor: UIColor.label])
            textView.selectedRange = selection
        }
    }

    @objc private func moveCaret() {
        if let webView {
            webView.evaluateJavaScript("el().focus();place(\(tapOffset))")
            return
        }
        guard let input = findInput() else {
            return
        }
        if !input.isFirstResponder {
            input.becomeFirstResponder()
        }
        if let position = input.position(from: input.beginningOfDocument, offset: tapOffset) {
            input.selectedTextRange = input.textRange(from: position, to: position)
        }
    }

    /// チャットのアプリの送信の真似: 欄を空にする (UIKit の欄だけ。キーボードは開いたまま)
    @objc private func sendAndClear() {
        if let textView {
            textView.text = ""
        } else if hosting != nil {
            // SwiftUI のアプリの送信は、欄でなく、つないだ変数を空にする
            swiftUIModel.text = ""
        } else if let input = findInput() as? UITextField {
            input.text = ""
        }
    }

    /// 欄を空にし、同じ手の中で、直前まで出ていた下線の字をもう 1 度下線の字として置く (UITextView の欄だけ)
    @objc private func sendThenLateMarkedText() {
        guard let textView, let range = textView.markedTextRange, let marked = textView.text(in: range) else {
            sendAndClear()
            return
        }
        textView.text = ""
        textView.setMarkedText(marked, selectedRange: NSRange(location: (marked as NSString).length, length: 0))
    }

    @objc private func resign() {
        if let webView {
            webView.evaluateJavaScript("el().blur()")
        }
        findInput()?.resignFirstResponder()
    }

    /// 欄の中の UIKit の入力 (SwiftUI の欄は中の UITextView / UITextField を探す)
    private func findInput() -> (UIView & UITextInput)? {
        if let textView {
            return textView
        }
        if let webView {
            // WKWebView の中の入力 (UITextInput を持つ中の view)
            var stack: [UIView] = [webView]
            while let view = stack.popLast() {
                if let input = view as? (UIView & UITextInput), view !== webView {
                    return input
                }
                stack.append(contentsOf: view.subviews)
            }
            return nil
        }
        guard let root = hosting?.view else {
            return nil
        }
        var stack: [UIView] = [root]
        while let view = stack.popLast() {
            if let input = view as? UITextView {
                return input
            }
            if let input = view as? UITextField {
                return input
            }
            stack.append(contentsOf: view.subviews)
        }
        return nil
    }

    @objc private func keyboardFrameWillChange(_ notification: Notification) {
        if let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect {
            keyboardFrame = frame
        }
    }

    @objc private func tick() {
        refresh()
    }

    private static func html(text: String, textarea: Bool) -> String {
        func escape(_ text: String) -> String {
            text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        }
        let body = textarea
            ? "<textarea id=e autocorrect=off style='width:95%;height:150px;font-size:24px'>\(escape(text))</textarea>"
            : "<div id=e contenteditable autocorrect=off style='min-height:150px;outline:none'>\(escape(text).replacingOccurrences(of: "\n", with: "<br>"))</div>"
        return """
        <!doctype html><meta name=viewport content="width=device-width,initial-scale=1"><style>body{margin:8px;font-size:24px;font-family:-apple-system}</style><body>\(body)
        <script>
        var log=[];var comp=null;
        function el(){return document.getElementById('e');}
        function off(){var e=el();if(e.tagName==='TEXTAREA'){return [e.selectionStart,e.selectionEnd];}var s=getSelection();if(!s.rangeCount){return [-1,-1];}var r=s.getRangeAt(0);var pre=document.createRange();pre.selectNodeContents(e);pre.setEnd(r.startContainer,r.startOffset);var a=pre.toString().length;return [a,a+r.toString().length];}
        function txt(){var e=el();return e.tagName==='TEXTAREA'?e.value:e.innerText;}
        document.addEventListener('compositionstart',function(ev){comp={start:off()[0],data:''};log.push('cs@'+comp.start);});
        document.addEventListener('compositionupdate',function(ev){if(comp){comp.data=ev.data;}log.push('cu:'+ev.data);});
        document.addEventListener('compositionend',function(ev){log.push('ce:'+ev.data);comp=null;});
        document.addEventListener('input',function(ev){log.push('in:'+ev.inputType+':'+(ev.data||''));});
        function caret(n){var e=el();if(e.tagName==='TEXTAREA'){var r=e.getBoundingClientRect();return [r.left+12*n,r.top+20];}var t=e.firstChild;var r=document.createRange();r.setStart(t,Math.min(n,t.length));r.collapse(true);var b=r.getBoundingClientRect();return [b.left,b.top+b.height/2];}
        function place(n){var e=el();if(e.tagName==='TEXTAREA'){e.setSelectionRange(n,n);return;}var t=e.firstChild;var r=document.createRange();r.setStart(t,Math.min(n,t.length));r.collapse(true);var s=getSelection();s.removeAllRanges();s.addRange(r);}
        function probeState(n){return JSON.stringify({text:txt(),sel:off(),comp:comp,caret:caret(n),log:log.slice(-40)});}
        </script>
        """
    }

    private func refresh() {
        if let webView {
            webView.evaluateJavaScript("probeState(\(tapOffset))") { [weak self] result, _ in
                guard let self, let json = result as? String, let data = json.data(using: .utf8),
                      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    return
                }
                self.webState = object
            }
        }
        guard let input = findInput() else {
            stateLabel.text = "no-input"
            return
        }
        let begin = input.beginningOfDocument
        let uiWhole = input.textRange(from: begin, to: input.endOfDocument).flatMap { input.text(in: $0) } ?? ""
        func describe(_ range: UITextRange?) -> String {
            guard let range else {
                return "none"
            }
            return "\(input.offset(from: begin, to: range.start))+\(input.offset(from: range.start, to: range.end))"
        }
        let uiMarkedText = input.markedTextRange.flatMap { input.text(in: $0) } ?? ""
        let kb = keyboardFrame.integral
        var tap = "none"
        if let position = input.position(from: begin, offset: tapOffset) {
            let caret = input.convert(input.caretRect(for: position), to: nil)
            if caret.height > 0 {
                tap = "\(Int(caret.midX)),\(Int(caret.midY))"
            }
        }
        // 下線の字の見た目の幅 (入力欄が描く範囲。後ろの字にかかると広くなる)
        let markedWidth = input.markedTextRange.map { range in
            input.selectionRects(for: range).reduce(CGFloat(0)) { $0 + $1.rect.width }
        }.map { "\(Int($0))" } ?? "none"
        var markedDescription = describe(input.markedTextRange)
        var selectedDescription = describe(input.selectedTextRange)
        var whole = uiWhole
        var markedText = uiMarkedText
        if webView != nil {
            // Web の欄: 文書・選択・合成の字は JavaScript から (UITextInput の位置は WebKit の中の数)
            let uiMarked = markedDescription
            whole = webState["text"] as? String ?? ""
            let sel = webState["sel"] as? [Int] ?? [-1, -1]
            selectedDescription = "\(sel.first ?? -1)+\((sel.last ?? -1) - (sel.first ?? -1))"
            if let comp = webState["comp"] as? [String: Any], let start = comp["start"] as? Int {
                markedText = comp["data"] as? String ?? ""
                markedDescription = "\(start)+\(markedText.utf16.count)"
            } else {
                markedText = ""
                markedDescription = "none"
            }
            if let caret = webState["caret"] as? [Double], caret.count == 2 {
                let point = webView!.convert(CGPoint(x: caret[0], y: caret[1]), to: nil)
                tap = "\(Int(point.x)),\(Int(point.y))"
            }
            markedDescription += " uimarked=\(uiMarked) jslog=\((webState["log"] as? [String] ?? []).suffix(6).joined(separator: ",").replacingOccurrences(of: " ", with: "_"))"
        }
        let state = "marked=\(markedDescription) sel=\(selectedDescription) mw=\(markedWidth) kb=\(Int(kb.minX)),\(Int(kb.minY)),\(Int(kb.width)),\(Int(kb.height)) tap=\(tap) first=\(input.isFirstResponder ? 1 : 0) mtext=\(markedText.replacingOccurrences(of: "\n", with: "⏎")) text=\(whole.replacingOccurrences(of: "\n", with: "⏎"))"
        if stateLabel.text != state {
            stateLabel.text = state
            let entry = "marked=\(markedDescription) sel=\(selectedDescription) mw=\(markedWidth) mtext=\(markedText) text=\(whole)".replacingOccurrences(of: "\n", with: "⏎")
            if history.last != entry {
                history.append(entry)
                historyLabel.text = history.suffix(80).joined(separator: "\n")
            }
        }
    }
}
#endif
