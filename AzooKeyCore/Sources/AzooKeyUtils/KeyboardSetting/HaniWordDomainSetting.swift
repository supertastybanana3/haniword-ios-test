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
        .init(name: "kokugo", label: "国語"),
        .init(name: "seikei", label: "政治・経済"),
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

/// HaniWord: 方言の言い方の辞書のうち、選んだ方言の名前の一覧 (Windows 版の設定 input.dialects と同じ形)。
/// 初期値は空で、使わない (Windows 版と同じ。標準語で打つ人の変換に方言の語尾を混ぜない)
public struct HaniWordDialectsSetting: KeyboardSettingKey, StoredInUserDefault {
    public typealias Value = [String]
    public static let title: LocalizedStringKey = "方言の語尾"
    public static let explanation: LocalizedStringKey = "選んだ方言の文の終わりや助動詞を、かなのまま出しやすくします。ふだん方言で打つ人向けです。"
    public static let defaultValue: [String] = []
    public static let key: String = "haniword_dialects"

    /// 設定の画面に出す方言。名前は方言の辞書 (AzooKeyCore/Sources/HaniWordDomains/Dictionaries/dialects.txt) と同じ。表示名は Windows 版の設定の画面と同じ
    public static let dialects: [HaniWordDomainItem] = [
        .init(name: "kansai", label: "関西"),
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

public extension KeyboardSettingKey where Self == HaniWordDialectsSetting {
    static var haniwordDialects: Self { .init() }
}

/// HaniWord: ネットスラングの辞書を使うか (Windows 版の設定 input.internet_slang と同じ)。初期値はオフ (Windows 版と同じ)
public struct HaniWordInternetSlangSetting: BoolKeyboardSettingKey {
    public static let title: LocalizedStringKey = "ネットスラング"
    public static let explanation: LocalizedStringKey = "ネットで使われる言葉を変換の候補に足します。ふだんの文章の変換に混ぜたくないときはオフのままにしてください。"
    public static let defaultValue = false
    public static let key: String = "haniword_internet_slang"
}

public extension KeyboardSettingKey where Self == HaniWordInternetSlangSetting {
    static var haniwordInternetSlang: Self { .init() }
}
