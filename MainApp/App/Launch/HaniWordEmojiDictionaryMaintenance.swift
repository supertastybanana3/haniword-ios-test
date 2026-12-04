import AzooKeyUtils
import Foundation

/// HaniWord: 変換の候補に絵文字を出すための、絵文字の辞書 (キーボードと共有する user の辞書) の書き出し。
/// 本体アプリを開いたときに、絵文字がオンで、今の OS の絵文字の表でまだ書き出していなければ書き出す。
enum HaniWordEmojiDictionaryMaintenance {
    /// 書き出した絵文字の表の名前 (オフのときは "off")
    private static let builtKey = "haniword_emoji_dictionary_built"
    /// 前の形の設定から移すときに絵文字をオフにしていた件を、1 回だけ直したか
    private static let defaultFixedKey = "haniword_emoji_dictionary_default_fixed_v1"

    /// 今の OS で使う絵文字の辞書の名前 (UserDictionaryUpdater と同じ選び方)
    static var currentEmojiDictionaryName: String {
        if #available(iOS 26.4, *) {
            return "emoji_dict_E17.0.txt"
        } else if #available(iOS 18.4, *) {
            return "emoji_dict_E16.0.txt"
        } else {
            return "emoji_dict_E15.1.txt"
        }
    }

    @MainActor static func runIfNeeded() {
        let defaults = UserDefaults.standard
        if !defaults.bool(forKey: defaultFixedKey) {
            // 前の版は、新しく入れたときに前の形の空の設定から移して、絵文字をオフにした設定を書いていた。1 回だけオンに戻す (除く絵文字の設定は残す)
            if AdditionalSystemDictionarySettingKey.available {
                var setting = AdditionalSystemDictionarySettingKey.value
                let denylist = setting.systemDictionarySettings[.emoji]?.denylist ?? []
                setting.systemDictionarySettings[.emoji] = .init(enabled: true, denylist: denylist)
                AdditionalSystemDictionarySettingKey.value = setting
            }
            defaults.set(true, forKey: defaultFixedKey)
        }
        let enabled = AdditionalSystemDictionarySettingKey.available
            ? AdditionalSystemDictionarySettingKey.value.systemDictionarySettings[.emoji]?.enabled ?? false
            : true
        let expected = enabled ? currentEmojiDictionaryName : "off"
        guard defaults.string(forKey: builtKey) != expected else {
            return
        }
        AdditionalDictManager().userDictUpdate()
        defaults.set(expected, forKey: builtKey)
    }
}
