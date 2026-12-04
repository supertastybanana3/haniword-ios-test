//! HaniWord の Windows 版の `shared` クレートの差し替え (iPad 版)。
//!
//! 英字の打ち分けの Rust (upstream/engine) が使う所だけを持つ。
//! - 設定 (`AppConfig::read_or_default`) は、iPad 版の試しの決まった値を返す (iPad 版にはまだ設定の画面が無い)。
//!   Windows 版の初期値と違うのは fullwidth_symbols (! ? ~ だけ全角) だけ。英字の打ち分けのオン・オフは、キーボードの側から `set_auto_english` で変えられる。
//! - 利用者のデータの置き場 (`app_data_dir`) は、キーボードの拡張が `set_app_data_dir` で渡したフォルダ。渡さなければ None (学習を書かない)。

use std::path::PathBuf;
use std::sync::{Mutex, OnceLock};

/// 利用者ごとのデータのフォルダ名 (Windows 版の %APPDATA%\HaniWord と同じ名前)
pub const APP_DIR: &str = "HaniWord";

/// 設定で全角・半角を選べる記号 (Windows 版の shared と同じ。日本語入力のときに打てる半角の記号のうち、ローマ字表で 、。・「」ー にならないもの)
pub const CONFIGURABLE_SYMBOLS: &str = "!\"#$%&'()*+:;<=>?@\\^_`{|}~";

include!("next_word_language_files.rs");

static APP_DATA_DIR: Mutex<Option<PathBuf>> = Mutex::new(None);

/// キーボードの拡張が、書いてよいフォルダを渡す (None で書かない)
pub fn set_app_data_dir(dir: Option<PathBuf>) {
    *APP_DATA_DIR.lock().unwrap_or_else(|e| e.into_inner()) = dir;
}

/// 利用者のデータの置き場。試験のビルドでは、Windows 版と同じくプロセスごとの一時フォルダ
pub fn app_data_dir() -> Option<PathBuf> {
    if let Some(dir) = APP_DATA_DIR.lock().unwrap_or_else(|e| e.into_inner()).clone() {
        return Some(dir);
    }
    #[cfg(feature = "test-data-root")]
    {
        return Some(std::env::temp_dir().join(format!("haniword_test_appdata_{}", std::process::id())).join(APP_DIR));
    }
    #[allow(unreachable_code)]
    None
}

pub mod winsec {
    /// Windows 版では、権限の低いプロセス (AppContainer など) で利用者のデータを読み書きしないための確かめ。
    /// iPad のキーボードの拡張は、自分の置き場にだけ書けるので、いつも true
    pub fn private_data_allowed() -> bool {
        true
    }
}

static AUTO_ENGLISH: OnceLock<bool> = OnceLock::new();

/// 英字の打ち分けのオン・オフ (最初の判定の前に 1 回だけ。Windows 版も設定は IME を読み込んだときに 1 回読む)
pub fn set_auto_english(on: bool) {
    let _ = AUTO_ENGLISH.set(on);
}

/// 入力の設定 (Windows 版の InputConfig のうち、打ち分けの Rust が読む項目だけ。値の意味と初期値は Windows 版と同じ)
#[derive(Debug, Clone)]
pub struct InputConfig {
    pub auto_english: bool,
    pub romaji_style: String,
    pub english_case_fix: bool,
    pub learn_in_flutter: bool,
    pub shift_ascii_mode: bool,
    pub caret_scripts: bool,
    pub latin_languages: Vec<String>,
    pub accents_in_kana: bool,
    pub number_punctuation: bool,
    pub english_predictions: bool,
    pub domains_focus: Vec<String>,
    pub punctuation_convert: bool,
    pub typo_repair: bool,
    pub english_phrase_spaces: bool,
    pub slash_key: String,
    pub period_key: String,
    pub initial_letter_words: bool,
    pub math_expressions: Option<bool>,
    pub fullwidth_digits: String,
    /// 全角にする記号 (CONFIGURABLE_SYMBOLS のうち。ほかは半角)
    pub fullwidth_symbols: String,
    /// ¥ キーで ¥ を入れる ("yen") か \ か ("backslash")
    pub yen_key: String,
    pub smart_punctuation: bool,
    pub space_after_latin: bool,
    pub greek_letters: bool,
}

impl Default for InputConfig {
    fn default() -> Self {
        InputConfig {
            auto_english: true,
            romaji_style: "auto".to_string(),
            english_case_fix: true,
            learn_in_flutter: false,
            shift_ascii_mode: false,
            caret_scripts: true,
            latin_languages: vec![],
            accents_in_kana: true,
            number_punctuation: true,
            english_predictions: false,
            domains_focus: vec![],
            punctuation_convert: false,
            typo_repair: false,
            english_phrase_spaces: true,
            slash_key: "auto".to_string(),
            period_key: "auto".to_string(),
            initial_letter_words: true,
            math_expressions: None,
            fullwidth_digits: "off".to_string(),
            // Windows 版の初期値は CONFIGURABLE_SYMBOLS の全部 (全部全角)。iPad 版の試しは ! ? ~ だけ全角
            fullwidth_symbols: "!?~".to_string(),
            yen_key: "yen".to_string(),
            smart_punctuation: false,
            space_after_latin: false,
            greek_letters: true,
        }
    }
}

impl InputConfig {
    /// 数学の式を英字のまま入れるか (Windows 版と同じ: 書いてあればその値、無ければ数学か物理をよく打つ分野に選んでいるか)
    pub fn math_expressions_on(&self) -> bool {
        self.math_expressions.unwrap_or_else(|| self.domains_focus.iter().any(|d| d == "math" || d == "physics"))
    }
}

#[derive(Debug, Clone, Default)]
pub struct AppConfig {
    pub input: InputConfig,
}

impl AppConfig {
    pub fn read_or_default() -> Self {
        let mut config = AppConfig::default();
        if let Some(on) = AUTO_ENGLISH.get() {
            config.input.auto_english = *on;
        }
        config
    }
}

/// path が読めない (UTF-8 でない・readable が false) なら <名前>.broken-<日時> へ移し、移した先のファイル名を返す。
/// 無ければ・読めれば Ok(None)。開けない (I/O の失敗) ときは Err。Windows 版の shared::keep_unreadable と同じ (日時は UTC の秒)
pub fn keep_unreadable(path: &std::path::Path, readable: impl Fn(&str) -> bool) -> std::io::Result<Option<String>> {
    let bytes = match std::fs::read(path) {
        Ok(bytes) => bytes,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(None),
        Err(error) => return Err(error),
    };
    if std::str::from_utf8(&bytes).is_ok_and(|text| readable(text)) {
        return Ok(None);
    }
    let stamp = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map_or(0, |d| d.as_secs());
    let name = path.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
    let mut target = path.with_file_name(format!("{name}.broken-{stamp}"));
    let mut suffix = 2;
    while target.exists() {
        target = path.with_file_name(format!("{name}.broken-{stamp}_{suffix}"));
        suffix += 1;
    }
    std::fs::rename(path, &target)?;
    Ok(Some(target.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default()))
}
