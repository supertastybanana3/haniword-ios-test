//
//  HaniWordDomainSettingView.swift
//  MainApp
//
//  HaniWord: 分野辞書 (専門語の辞書) を分野ごとにオン・オフする画面
//

import AzooKeyUtils
import SwiftUI

struct HaniWordDomainSettingView: View {
    @State private var setting: SettingUpdater<HaniWordDomainsOffSetting>

    @MainActor init() {
        self._setting = .init(initialValue: .init())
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
        }
        .navigationTitle("分野辞書")
        .onAppear {
            setting.reload()
        }
    }
}
