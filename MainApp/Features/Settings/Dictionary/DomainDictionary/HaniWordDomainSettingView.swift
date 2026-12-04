//
//  HaniWordDomainSettingView.swift
//  MainApp
//
//  HaniWord: 分野辞書 (専門語の辞書) を分野ごとにオン・オフし、方言・ネットスラングの辞書を選ぶ画面
//

import AzooKeyUtils
import SwiftUI

struct HaniWordDomainSettingView: View {
    @State private var setting: SettingUpdater<HaniWordDomainsOffSetting>
    @State private var dialects: SettingUpdater<HaniWordDialectsSetting>

    @MainActor init() {
        self._setting = .init(initialValue: .init())
        self._dialects = .init(initialValue: .init())
    }

    /// 選んだ方言 (使わないときは空)。設定は一覧で持つ (Windows 版の input.dialects と同じ。画面に無い名前は残す)
    private var dialect: Binding<String> {
        Binding(
            get: {
                HaniWordDialectsSetting.dialects.first(where: { dialects.value.contains($0.name) })?.name ?? ""
            },
            set: { name in
                var chosen = dialects.value.filter { value in
                    !HaniWordDialectsSetting.dialects.contains(where: { $0.name == value })
                }
                if !name.isEmpty {
                    chosen.append(name)
                }
                dialects.value = chosen
            }
        )
    }

    private func isOn(_ name: String) -> Binding<Bool> {
        Binding(
            get: { !setting.value.contains(name) },
            set: { on in
                var off = setting.value.filter { $0 != name }
                if !on {
                    off.append(name)
                }
                setting.value = off
            }
        )
    }

    var body: some View {
        Form {
            Section {
                ForEach(HaniWordDomainsOffSetting.domains) { item in
                    Toggle(item.label, isOn: self.isOn(item.name))
                        .toggleStyle(.switch)
                }
            } header: {
                Text("分野ごとの専門用語")
            } footer: {
                Text("オンの分野の専門用語を変換の候補に足します。はじめは全部オンです。キーボードで次に変換するときから効きます。")
            }
            Section {
                Button("すべてオンにする") {
                    setting.value = []
                }
                Button("すべてオフにする") {
                    setting.value = HaniWordDomainsOffSetting.domains.map(\.name)
                }
            }
            Section {
                Picker(HaniWordDialectsSetting.title, selection: self.dialect) {
                    Text("使わない").tag("")
                    ForEach(HaniWordDialectsSetting.dialects) { item in
                        Text(item.label).tag(item.name)
                    }
                }
                BoolSettingView(.haniwordInternetSlang)
            } header: {
                Text("方言・くだけた言葉")
            } footer: {
                Text("方言の語尾は、選んだ方言の文の終わりや助動詞を足します。ネットスラングは、ネットで使われる言葉を足します。どちらもはじめは使いません。活用形・成句・名前などの追加の辞書は、いつも使います。")
            }
        }
        .navigationTitle("分野辞書")
        .onAppear {
            setting.reload()
            dialects.reload()
        }
    }
}
