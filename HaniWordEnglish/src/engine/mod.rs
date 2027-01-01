#![allow(dead_code, unused_imports, unreachable_patterns)]

//! Windows 版の crates/client/src/engine と同じ並び。打ち分けが使うものだけを、写したソース (upstream/engine) から読む。

#[path = "../../upstream/engine/auto_english.rs"]
pub mod auto_english;
#[path = "../../upstream/engine/diacritics.rs"]
pub mod diacritics;
#[path = "../../upstream/engine/diacritics_freq.rs"]
pub mod diacritics_freq;
#[path = "../../upstream/engine/full_width.rs"]
pub mod full_width;
#[path = "../../upstream/engine/next_word.rs"]
pub mod next_word;
#[path = "../../upstream/engine/romaji_style.rs"]
pub mod romaji_style;
#[path = "../../upstream/engine/romaji_table.rs"]
pub mod romaji_table;
#[path = "../../upstream/engine/scripts.rs"]
pub mod scripts;

/// Windows 版の direct_field (覚えない欄の見分け) の差し替え
pub mod direct_field;

/// 日本語の中の中国語・韓国語を見分ける部品と、打っている間に見せる範囲
#[path = "../../upstream/engine/embedded.rs"]
pub mod embedded;
#[path = "../../upstream/engine/embedded_shown.rs"]
pub mod embedded_shown;
#[path = "../../upstream/engine/hangul.rs"]
pub mod hangul;
#[path = "../../upstream/engine/kanji_initials.rs"]
pub mod kanji_initials;
#[path = "../../upstream/engine/lane_offer.rs"]
pub mod lane_offer;
#[path = "../../upstream/engine/pinyin.rs"]
pub mod pinyin;
#[path = "../../upstream/engine/zh_pairs.rs"]
pub mod zh_pairs;

/// Windows 版の korean_lane (中国語・韓国語を使うか) の差し替え
pub mod korean_lane;

/// Windows 版の alt_input の差し替え。iPad 版ではこの道を通らない
pub mod alt_input {
    pub fn set_aside_text() -> Option<String> {
        None
    }
}

/// 作者の設定によらない決まった設定で試すか (Windows 版の試験のための物。iPad 版の設定は shim の決まった値なので、いつも違う)
pub(crate) const fn fixed_test_setting(_group: &str) -> bool {
    false
}
