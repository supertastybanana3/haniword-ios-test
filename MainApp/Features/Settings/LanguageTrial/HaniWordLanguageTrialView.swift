//
//  HaniWordLanguageTrialView.swift
//  HaniWord: 中国語・韓国語の入力を試すメモ帳。この画面が出ている間だけ、HaniWord のキーボードが中国語・韓国語を見分ける
//

import AzooKeyUtils
import SwiftUI

struct HaniWordLanguageTrialView: View {
    private struct Example: Identifiable {
        let keys: String
        let result: String
        var id: String { self.keys }
    }

    private static let chinese: [Example] = [
        Example(keys: "women mingtian qu beijing", result: "我们明天去北京"),
        Example(keys: "wo zai xuexi zhongwen", result: "我在学习中文"),
        Example(keys: "senshuu beijing ni itta", result: "先週北京に行った"),
        Example(keys: "wo'men kan shu", result: "我们看书"),
    ]
    private static let korean: [Example] = [
        Example(keys: "dkssudgktpdy", result: "안녕하세요"),
        Example(keys: "rkatkgkqslek", result: "감사합니다"),
        Example(keys: "tomodachi ni dkssud to itta", result: "友達に안녕と言った"),
    ]

    @Environment(\.scenePhase) private var scenePhase
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        Form {
            Section {
                TextEditor(text: $text)
                    .frame(minHeight: 220)
                    .focused($focused)
                    .accessibilityIdentifier("haniword-language-trial")
                Button("すべて消す", role: .destructive) {
                    self.text = ""
                }
                .disabled(self.text.isEmpty)
            } footer: {
                Text("キーボードを HaniWord の日本語ローマ字入力にして打ってください。この画面を閉じると、中国語・韓国語は見分けなくなります。書いた字は保存せず、変換の学習もしません。")
            }
            self.section("中国語 (ピンイン。声調は打ちません)", Self.chinese, note: "日本語のローマ字としても読める綴りは、かなになります。中国語にするには、最初の音節のあとに記号の ' を打ってください。")
            self.section("韓国語 (2ボル式の配列。濃音はシフトキー)", Self.korean)
        }
        .navigationTitle("中韓メモ帳")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: self.scenePhase) {
            // 画面が前に出ている間だけ印を延ばし続ける
            guard self.scenePhase == .active else {
                HaniWordLanesTrial.end(in: SharedStore.userDefaults)
                return
            }
            while !Task.isCancelled {
                HaniWordLanesTrial.extend(in: SharedStore.userDefaults)
                try? await Task.sleep(nanoseconds: HaniWordLanesTrial.refreshSeconds * 1_000_000_000)
            }
        }
        .onDisappear {
            HaniWordLanesTrial.end(in: SharedStore.userDefaults)
        }
    }

    private func section(_ title: LocalizedStringKey, _ examples: [Example], note: LocalizedStringKey? = nil) -> some View {
        Section {
            ForEach(examples) { example in
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: example.result)
                    // 見やすいように語の間を空けて書く。打つときは空けない
                    Text(verbatim: example.keys)
                        .font(.footnote.monospaced())
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text(title)
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("例の空白は見やすくするための物です。続けて打ってください。")
                if let note {
                    Text(note)
                }
            }
        }
    }
}
