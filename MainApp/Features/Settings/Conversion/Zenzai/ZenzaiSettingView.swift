import AzooKeyUtils
import KanaKanjiConverterModule
import SwiftUI

struct ZenzaiSettingView: View {
    @State private var effort = SettingUpdater<ZenzaiEffortSettingKey>()
    @State private var zenzaiEnabled = SettingUpdater<EnableZenzai>()

    var body: some View {
        Form {
            BoolSettingView(.zenzaiEnable)
            Picker("エフォート", selection: $effort.value) {
                Text("低").tag(ZenzaiEffortSettingKey.Value.low)
                Text("中").tag(ZenzaiEffortSettingKey.Value.medium)
                Text("高").tag(ZenzaiEffortSettingKey.Value.high)
            }
            .disabled(!zenzaiEnabled.value)
            Section(header: Text("Zenzaiについて")) {
                Text("「Zenzai」はazooKeyの新しいかな漢字変換システムです。")
                Text("ニューラル言語モデルを用いることで、高精度な変換と文脈の理解を実現しました。")
            }

            Section(header: Text("Zenzaiの安全性について")) {
                Text("Zenzaiはインターネット接続を一切要さず、デバイスの中だけで使用できます。")
                Text("このため、フルアクセスは不要で、プライバシーは完全に守られます。")
            }

            Section(header: Text("「エフォート」について")) {
                Text("一部の端末では動作が重い場合があります。")
                Text("iPhone 15 Proより上位の端末では「中」「高」程度のエフォートでも快適に利用できます。")
                Text("それ以前の端末では、「低」などの設定を推奨します。")
            }

            Section(header: Text("Zenzaiの機能的制約について")) {
                Text("ユーザ辞書や学習については十分に動作しない場合があります。")
                Text("入力誤り訂正についても現在サポートしていません。")
            }

            // HaniWord: 試しの切り替え
            Section(header: Text("試し")) {
                BoolSettingView(.haniwordZenzInfer)
                HaniWordZenzBenchView()
                BoolSettingView(.haniwordModeKContext)
                BoolSettingView(.haniwordModeKWideSearch)
                BoolSettingView(.haniwordModeKEnglish)
            }
        }
        .onAppear {
            effort.reload()
            zenzaiEnabled.reload()
        }
    }
}

/// HaniWord: 今までの計算と新しい計算の速さを、この端末で比べる (作り置きの短い文だけを使う)
private struct HaniWordZenzBenchView: View {
    @State private var running = false
    @State private var lines: [String] = []

    var body: some View {
        Button(self.running ? "比べています…" : "速さを比べる") {
            self.running = true
            self.lines = []
            Task.detached(priority: .userInitiated) {
                let result = Self.measure()
                await MainActor.run {
                    self.lines = result
                    self.running = false
                }
            }
        }
        .disabled(self.running)
        ForEach(self.lines, id: \.self) { line in
            Text(verbatim: line).font(.callout.monospacedDigit())
        }
    }

    nonisolated private static func measure() -> [String] {
        guard HaniWordZenzInferSwitch.isAvailable else {
            return ["この端末では新しい計算を使えません"]
        }
        // 重みはキーボードの部品の中にある
        guard let weight = Bundle.main.builtInPlugInsURL?.appendingPathComponent("Keyboard.appex/zenz-v3.2-small-gguf/ggml-model-Q5_K_M.gguf", isDirectory: false),
              let result = HaniWordZenzBench.run(modelURL: weight) else {
            return ["新しい計算を始められませんでした（今までの計算で動いています）"]
        }
        func row(_ name: String, _ time: (llama: Double, zenzInfer: Double)) -> String {
            String(format: "%@: 今まで %.1f ミリ秒 → 新しい %.1f ミリ秒（%.2f 倍の速さ）", name, time.llama, time.zenzInfer, time.llama / max(time.zenzInfer, 0.001))
        }
        return [
            row("変換 1 回の確かめ", result.evaluation),
            row("候補の比べ直し", result.scoring),
            "同じ答え: 字 \(result.positions.same)/\(result.positions.total)、候補の 1 番 \(result.rankings.same)/\(result.rankings.total)",
        ]
    }
}
