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
