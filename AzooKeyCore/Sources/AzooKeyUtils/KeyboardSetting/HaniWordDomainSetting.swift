//
//  HaniWordDomainSetting.swift
//  AzooKeyUtils
//
//  HaniWord: 分野辞書 (専門語の辞書) のオン・オフ
//

import Foundation
import SwiftUI

/// HaniWord: 分野辞書の 1 分野 (名前は分野辞書の domains.txt と同じ)
public struct HaniWordDomainItem: Sendable, Identifiable, Equatable {
    public var id: String { name }
    public let name: String
    public let label: String
}

/// HaniWord: 分野辞書のうち、オフにした分野の名前の一覧 (Windows 版の設定 input.domains_off と同じ形)。
/// 初期値は空で、入っている分野は全部オン (Windows 版と同じ)。キーボードは変換のたびに読み、替わっていれば変換器に渡し直す
public struct HaniWordDomainsOffSetting: KeyboardSettingKey, StoredInUserDefault {
    public typealias Value = [String]
    public static let title: LocalizedStringKey = "分野辞書"
    public static let explanation: LocalizedStringKey = "分野ごとの専門用語を変換の候補に足します。オフにした分野の用語は足しません。"
    public static let defaultValue: [String] = []
    public static let key: String = "haniword_domains_off"

    /// 設定の画面に出す分野。並びと表示名は Windows 版の設定の画面 (専門用語の辞書) と同じ。
    /// 名前は分野辞書 (AzooKeyCore/Sources/HaniWordDomains/Dictionaries/domains.txt) と同じで、組み立てのときに突き合わせる
    public static let domains: [HaniWordDomainItem] = [
        .init(name: "law", label: "法律"),
        .init(name: "medicine", label: "医学"),
        .init(name: "biology", label: "生物"),
        .init(name: "chemistry", label: "化学"),
        .init(name: "it", label: "情報"),
        .init(name: "geography", label: "地理"),
        .init(name: "history", label: "歴史"),
        .init(name: "earth", label: "地学"),
        .init(name: "architecture", label: "建築"),
        .init(name: "religion", label: "仏教・神道"),
        .init(name: "math", label: "数学"),
    ]

    @MainActor public static var value: [String] {
        get {
            SharedStore.userDefaults.stringArray(forKey: key) ?? defaultValue
        }
        set {
            SharedStore.userDefaults.set(newValue, forKey: key)
        }
    }
}

public extension KeyboardSettingKey where Self == HaniWordDomainsOffSetting {
    static var haniwordDomainsOff: Self { .init() }
}
