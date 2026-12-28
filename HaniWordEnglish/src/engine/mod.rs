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

/// Windows 版の embedded・korean_lane (日本語の中の中国語・韓国語) の差し替え。iPad 版には無いので、英字の打ち分けが問い合わせる所だけを「無い」と答える
pub mod embedded {
    /// かなの並びの値段の表 (kana_ngrams.bin) が無いときと同じ答え
    #[cfg(not(test))]
    pub fn japanese_cost(_typed: &str) -> Option<f64> {
        None
    }

    // Windows 版の試験 (auto_english.rs) が使う物。どのかなも同じ値段 (Windows 版の試験用の表と同じ 1 かな 3) の表があることにする
    #[cfg(test)]
    thread_local! {
        static FLAT: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
    }
    #[cfg(test)]
    pub(crate) fn set_flat_kana_for_tests(on: bool) {
        FLAT.set(on);
    }
    #[cfg(test)]
    pub fn japanese_cost(typed: &str) -> Option<f64> {
        FLAT.get().then(|| super::romaji_style::simulate(typed).iter().map(|unit| unit.kana.chars().count() as f64 * 3.0).sum())
    }
}
/// Windows 版の試験が、見分けのあいだ学習の控えを 1 度だけ読むことを数えるのに呼ぶ
#[cfg(test)]
pub mod embedded_shown {
    pub fn find(_typed: &str, _times: &[u32], _lanes: &[u8], _finishing: bool) {
        let _learning = super::auto_english::SegmentLearning::new();
    }
}
pub mod korean_lane {
    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum Lane {
        Korean,
        Chinese,
    }
    pub fn chinese_first() -> bool {
        false
    }
}

/// 作者の設定によらない決まった設定で試すか (Windows 版の試験のための物。iPad 版の設定は shim の決まった値なので、いつも違う)
pub(crate) const fn fixed_test_setting(_group: &str) -> bool {
    false
}
