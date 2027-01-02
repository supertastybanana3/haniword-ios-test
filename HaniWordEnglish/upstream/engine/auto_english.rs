// 英語と日本語の自動打ち分け。
//
// 打ったローマ字の列を、ローマ字の音節と英単語に区切り直す。英単語として扱うのは
// 「ローマ字として読めない綴り (google の gl, test の st, hello の l など) が英単語リストの語になっている」
// ときだけ。home・game・sushi のようにローマ字として読める英単語は日本語のまま (迷ったら日本語)。
//
// コスト: ローマ字の音節 0、英単語 1、読めない文字 3。いちばん安い区切り方を選ぶ。

use std::collections::{HashMap, HashSet};
use std::sync::OnceLock;

// path は、この木の外 (iPad 版・試しの組み立て) で auto_english.rs を別の場所から読むときも同じファイルを見るため
#[path = "pause_split.rs"]
mod pause_split;
pub use pause_split::{segment_finishing_paused, segment_shown_paused, segment_shown_with_products_paused};

#[derive(Debug, Clone, PartialEq)]
pub enum TokenKind {
    /// ローマ字 (かなになる)。読めない文字もここに入れ、そのままローマ字変換に回す
    Romaji,
    /// 英単語 (英字のまま入れる)
    English,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Token {
    pub raw: String,
    pub kind: TokenKind,
}

/// 英単語リスト (小文字)。インストール先の english_words_scowl.txt と english_terms*.txt を読む
struct Words {
    set: HashSet<String>,
    sorted: Vec<String>,
    /// ローマ字として読めても英語を優先する語 (english_terms.txt の 4 文字以上: youtube = ようつべ, ipad = いぱd。3 文字は ram = らむ のように日本語に紛れるので入れない)
    priority: HashSet<String>,
    /// 3 文字の技術用語 (api・gui・ram)。語の切れ目に収まっているときだけ英語を優先する (segment_run の確かめ)
    short_priority: HashSet<String>,
    /// 2026-10-21: ローマ字として読めるが、かなが変換の辞書で日本語の語にならない英単語 (english_boundary_words.txt: issue = いっすえ・see = せえ)。
    /// short_priority と同じく、語の切れ目に収まっているときだけ英語にする
    boundary: HashSet<String>,
    /// 2026-12-28: boundary の語のうち、数字の直後では助数詞として読める語 (dome = 度目)。表の 2 つ目の欄に印がある
    counters: HashSet<String>,
    /// 2026-10-13: english_terms.txt で頭に ^ を付けた名前 (yahoo = やほお)。並びの頭か、後ろが助詞・並びの終わりのときだけ英語を優先する
    /// (tsubura + yahoo + rudingu = 円谷ホールディングス の途中では優先しない)
    edge_priority: HashSet<String>,
    /// 利用者専用の英単語 (english_terms_personal.txt)。訓令式の規則の例外にしない (anki = Anki のまま)
    personal: HashSet<String>,
    /// ん を nn と打つ人の「n で終わる英単語 + n + 母音」(mainni = main + に) を英語と読む母音 (english_n_split.txt)。
    /// まいんい のように日本語の語にならないものだけ (tanni = たんい = 単位 は入っていない)
    n_split: HashMap<String, String>,
    latin: HashSet<String>,
    context: HashSet<String>,
    context_sorted: Vec<String>,
    /// 2026-10-25: 社名・製品名の表 (english_brands.txt) にしか無い語。打ち終えた語がそのまま当たったときだけ英字にし、
    /// 語の頭 (sorted・is_word_prefix) や語の途中の語 (segment_run_raw の inside_word・known_tail) には使わない。
    /// 1 万語の短い名前 (ORWO・LEDE・RSov) や名前の頭 (GStreamer の gst) が、ほかの語の途中にたまたま当たるため
    brands: HashSet<String>,
    /// 2026-11-06 (英単語＋する): サ変の形 (する・した・して …) のすぐ前なら英字にまとめる語 (english_suru_words.txt。release = れぇあせ・commit + する = こっみつる
    /// のように、ローマ字として読んだかなが変換の辞書で日本語の語にならない英単語。promote_before_suru)
    suru: HashSet<String>,
    /// 2026-12-05: 英単語の表 (english_words_scowl.txt) に無く、ほかの表 (用語・表記直し・社名・製品名・利用者の語) にだけある語。
    /// set はこれらの表の語を全部含むので、ふつうの英単語か (ordinary_english_word) は set からこれを除いて見る
    table_only: HashSet<String>,
}

static WORDS: OnceLock<Words> = OnceLock::new();

/// 語の表のあるフォルダ (DLL の隣。試験は AZK_WORDS_DIR)
pub(crate) fn words_dir() -> Option<std::path::PathBuf> {
    test_env("AZK_WORDS_DIR").map(std::path::PathBuf::from).or_else(dll_dir)
}

/// この DLL (azookey.dll) が置かれているフォルダ。DllModule のロックを使わず、DLL 自身のアドレスから求める
/// (Windows でないとき (iPad 版) は、表を置いたフォルダ。呼び出し側が crate::platform に渡す)
#[cfg(not(windows))]
pub(crate) fn dll_dir() -> Option<std::path::PathBuf> {
    crate::platform::resource_dir()
}

#[cfg(windows)]
pub(crate) fn dll_dir() -> Option<std::path::PathBuf> {
    use windows::{
        core::PCWSTR,
        Win32::{
            Foundation::HMODULE,
            System::LibraryLoader::{
                GetModuleFileNameW, GetModuleHandleExW, GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS,
                GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
            },
        },
    };
    unsafe {
        let mut module = HMODULE::default();
        let address = dll_dir as *const () as *const u16;
        GetModuleHandleExW(
            GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
            PCWSTR(address),
            &mut module,
        )
        .ok()?;
        let mut buffer = [0u16; 1024];
        let length = GetModuleFileNameW(module, &mut buffer) as usize;
        if length == 0 {
            return None;
        }
        let path = std::path::PathBuf::from(String::from_utf16_lossy(&buffer[..length]));
        path.parent().map(|p| p.to_path_buf())
    }
}

/// 書き込むファイル (覚えた語・予測の記録) と利用者専用の語の置き場 (%APPDATA%\HaniWord)。
/// IME 本体 (この DLL) は管理者のアプリにも読み込まれるので、配布版ではユーザーが書き換えられない Program Files に置く。
/// その隣には書けないので、書くものはここに分ける
/// 2026-10-14 (脆弱性の再調査 #5): 試験用の環境変数は試験のビルドでだけ読む。本番では、利用者の環境変数で
/// 管理者権限のアプリの中の表の置き場所を差し替えられないように
fn test_env(name: &str) -> Option<String> {
    if cfg!(test) { std::env::var(name).ok() } else { None }
}

pub(crate) fn data_dir() -> Option<std::path::PathBuf> {
    if !shared::winsec::private_data_allowed() { return None; }
    if let Some(dir) = test_env("AZK_WORDS_DIR") {
        return Some(std::path::PathBuf::from(dir));
    }
    // 2026-11-10: 試験のビルドでは一時フォルダ (shared::app_data_dir。予測の履歴・直さない綴りを、この PC の本物の置き場に書かない)
    shared::app_data_dir()
}

/// 2026-11-08: 設定の画面で学習をまっさらにした印 (%APPDATA%\HaniWord\learning_reset.txt。変換サーバーが書く) の更新時刻。無ければ None。
/// 学習をメモリに持つ所 (予測の候補・直さない英語の綴り) は、読んだときの値と違えば読み直す (まっさらにする前の学習を書き戻さないように)
pub(crate) fn learning_reset_mark() -> Option<std::time::SystemTime> {
    let path = data_dir()?.join("learning_reset.txt");
    std::fs::metadata(path).ok()?.modified().ok()
}

fn load_words() -> Option<Words> {
    let mut set = HashSet::new();
    let mut priority = HashSet::new();
    let mut short_priority = HashSet::new();
    let mut edge_priority = HashSet::new();
    let mut personal = HashSet::new();
    let mut brands = HashSet::new();
    let mut table_only = HashSet::new();
    let dir = test_env("AZK_WORDS_DIR").map(std::path::PathBuf::from).or_else(dll_dir)?;
    let n_split: HashMap<String, String> = std::fs::read_to_string(dir.join("english_n_split.txt"))
        .unwrap_or_default()
        .lines()
        .filter(|l| !l.starts_with('#'))
        .filter_map(|l| l.split_once('\t').map(|(w, v)| (w.trim().to_ascii_lowercase(), v.trim().to_string())))
        .collect();
    let data = data_dir();
    // 2026-10-24: english_brands.txt は社名・製品名 (Wikidata から作った表。ローマ字として読めない語だけ)。判定の語に入れるだけで、優先 (priority) にはしない。語の頭・語の途中の語を探すときには使わない (Words の brands)
    // 2026-11-11: 製品名の表 (english_products.txt) の 1 語の表記 (iTunes) と、空白入りの表記をつないだ綴り (davinciresolve) も、社名・製品名の表と同じ扱い
    for name in ["english_words_scowl.txt", "english_terms.txt", "english_terms_personal.txt", "english_romaji_priority.txt", "english_case.txt", "english_brands.txt", "english_products.txt"] {
        if name == "english_terms_personal.txt" && data.is_none() { continue; }
        // 利用者専用の語は、利用者が書き足すので書き込める場所から読む
        let path = match (name, &data) {
            ("english_terms_personal.txt", Some(data)) => data.join(name),
            _ => dir.join(name),
        };
        if let Ok(text) = std::fs::read_to_string(path) {
            let joined: Vec<String> = if name == "english_products.txt" {
                text.lines().map(|l| l.trim().replace(' ', "")).filter(|l| !l.starts_with('#')).collect()
            } else { vec![] };
            let lines: Vec<&str> = if name == "english_products.txt" { joined.iter().map(String::as_str).collect() } else { text.lines().collect() };
            for line in lines {
                let mut w = line.trim();
                if name == "english_terms.txt" && w.starts_with('^') {
                    w = &w[1..];
                    if !w.is_empty() && w.chars().all(|c| c.is_ascii_alphabetic()) {
                        edge_priority.insert(w.to_ascii_lowercase());
                        if !set.contains(&w.to_ascii_lowercase()) { table_only.insert(w.to_ascii_lowercase()); }
                        set.insert(w.to_ascii_lowercase());
                    }
                    continue;
                }
                if w.is_empty() || w.starts_with('#') || !w.chars().all(|c| c.is_ascii_alphabetic()) {
                    continue;
                }
                // ローマ字として読めても英語を優先する語: english_terms.txt の 4 文字以上と、かなにすると日本語にならない語 (feature = ふぇあつれ)
                if (name == "english_terms.txt" && w.len() >= 4) || name == "english_romaji_priority.txt"
                    || (name == "english_case.txt" && case_entry_priority(w)) {
                    priority.insert(w.to_ascii_lowercase());
                } else if name == "english_terms.txt" && w.len() == 3 {
                    short_priority.insert(w.to_ascii_lowercase());
                }
                if name == "english_terms_personal.txt" {
                    personal.insert(w.to_ascii_lowercase());
                }
                // 社名・製品名の表は最後に読むので、ほかの表に無い語だけが残る
                if (name == "english_brands.txt" || name == "english_products.txt") && !set.contains(&w.to_ascii_lowercase()) {
                    brands.insert(w.to_ascii_lowercase());
                }
                // 英単語の表は最初に読むので、ここまでで set に無い語はほかの表にだけある語
                if name != "english_words_scowl.txt" && !set.contains(&w.to_ascii_lowercase()) {
                    table_only.insert(w.to_ascii_lowercase());
                }
                set.insert(w.to_ascii_lowercase());
            }
        }
    }
    let (boundary, counters) = parse_boundary_words(&std::fs::read_to_string(dir.join("english_boundary_words.txt")).unwrap_or_default());
    for w in &boundary { set.insert(w.clone()); brands.remove(w); table_only.remove(w); }
    let suru: HashSet<String> = std::fs::read_to_string(dir.join("english_suru_words.txt")).unwrap_or_default().lines()
        .map(str::trim).filter(|w| w.len() >= 4 && !w.starts_with('#') && w.chars().all(|c| c.is_ascii_lowercase()))
        .map(str::to_string).collect();
    let mut latin = HashSet::new();
    add_latin_words(&mut latin, &dir, &selected_latin_languages());
    let mut context = parse_context_words(&std::fs::read_to_string(dir.join("english_words_context.txt")).unwrap_or_default());
    // 2026-11-01: よく打つ分野の略語 (mRNA・NSAIDs・DBMS) は、文脈用の表の語と同じく、語の切れ目 (前は並びの頭か助詞、後ろは並びの終わりか
    // 助詞) に収まるときだけ英字の語にする。判定の語の表に入れると、3 字・4 字の略語が語の途中や打ち間違いの並びを取った
    // (na + dna の nad・escaping の esca・atrasii の atra・kdasai の kda に近い tno・nak・mta。例文の打鍵 11,964 件で 68〜99 件変わった)
    let domain_only: HashMap<String, String> = domain_abbreviations().iter()
        .filter(|(lower, _)| !set.contains(lower) && !context.contains(lower)).cloned().collect();
    context.extend(domain_only.keys().cloned());
    let _ = DOMAIN_ONLY.set(domain_only);
    let mut context_sorted: Vec<_> = context.iter().cloned().collect();
    context_sorted.sort();
    crate::debug_log::write(&format!(
        "auto_english: {} words from {dir:?} (google={}, windows={})",
        set.len(),
        set.contains("google"),
        set.contains("windows")
    ));
    if set.is_empty() {
        return None;
    }
    // 表が読めたときだけ足す (読めないときは足さずに None を返し、次の打鍵でもう一度読む)
    add_unit_words(&mut set);
    let mut sorted: Vec<String> = set.iter().filter(|w| !brands.contains(*w)).cloned().collect();
    sorted.sort();
    Some(Words { set, sorted, priority, short_priority, boundary, counters, edge_priority, personal, n_split, latin, context, context_sorted, brands, suru, table_only })
}

fn selected_latin_languages() -> Vec<String> {
    #[cfg(test)]
    { std::env::var("AZK_TEST_LATIN_LANGUAGES").unwrap_or_default().split(',').filter(|s| !s.is_empty()).map(str::to_string).collect() }
    #[cfg(not(test))]
    { super::diacritics::languages().to_vec() }
}

fn add_latin_words(set: &mut HashSet<String>, dir: &std::path::Path, languages: &[String]) {
    // Only configured languages, and never use configuration strings as paths.
    for code in ["fr", "de", "es", "it", "pt", "nordic", "pl", "cs", "tr"] {
        if !languages.iter().any(|language| language == code) { continue; }
        let Ok(text) = std::fs::read_to_string(dir.join("latin_words").join(format!("{code}.txt"))) else { continue; };
        for word in text.lines().map(str::trim) {
            if !word.is_empty() && word.chars().count() <= 30 && word.chars().all(|c| c.is_ascii_alphabetic() || is_accented_latin(c)) {
                set.insert(word.to_lowercase());
            }
        }
    }
}

// Multi-part names such as SuperMario and PowerShell are explicit English terms.
// Title case alone must not force Japanese-compatible words such as Anki.
fn case_entry_priority(word: &str) -> bool {
    word.len() >= 6 && word.chars().skip(1).any(|c| c.is_ascii_uppercase())
}

fn words() -> &'static Words {
    static EMPTY: OnceLock<Words> = OnceLock::new();
    if let Some(words) = WORDS.get() {
        return words;
    }
    // 読めなかったときは覚えずに、次の打鍵でもう一度読む
    match load_words() {
        Some(words) => WORDS.get_or_init(|| words),
        None => EMPTY.get_or_init(|| Words { set: HashSet::new(), sorted: vec![], priority: HashSet::new(), short_priority: HashSet::new(), boundary: HashSet::new(), counters: HashSet::new(), edge_priority: HashSet::new(), personal: HashSet::new(), n_split: HashMap::new(), latin: HashSet::new(), context: HashSet::new(), context_sorted: vec![], brands: HashSet::new(), suru: HashSet::new(), table_only: HashSet::new() }),
    }
}

/// 2026-12-06: 英字の表の語か (母音の無い並びを中国語にするかの見分けで、英字の略語を守るため。小文字にして見る)
pub(crate) fn english_table_word(w: &str) -> bool {
    let lower = w.to_ascii_lowercase();
    is_word(&lower) || words().context.contains(&lower)
}

/// 2026-12-24: 英単語とみる語か・文脈用の表の語か (小文字の語。かなの中の中国語・韓国語の見分けで使う)
pub(crate) fn english_word(w: &str) -> bool {
    is_word(w)
}

pub(crate) fn context_word(w: &str) -> bool {
    #[cfg(test)]
    if CONTEXT_FOR_TESTS.with_borrow(|words| words.contains(&w)) {
        return true;
    }
    words().context.contains(w)
}

/// 2026-12-24 (作者の決め): どの英字の表にも無いが、よく使う英字の並び (nhk・sns)。中国語・韓国語の見分けで英字を先にするかだけに使い、
/// 英単語の判定・区切り・予測には使わない。打った列の全体で引く。設定が中国語を優先なら見ない。表 (english_before_zh_ko.txt) が無ければ、どの列も当たらない
pub(crate) fn latin_before_lanes(typed: &str) -> bool {
    static TABLE: OnceLock<HashSet<&'static str>> = OnceLock::new();
    if super::korean_lane::chinese_first() {
        return false;
    }
    let typed = typed.to_ascii_lowercase();
    #[cfg(test)]
    if BEFORE_LANES_FOR_TESTS.with_borrow(|words| words.contains(&typed.as_str())) {
        return true;
    }
    TABLE.get_or_init(|| {
        words_dir().and_then(|dir| super::next_word::map_file(&dir.join("english_before_zh_ko.txt"))).and_then(|bytes| std::str::from_utf8(bytes).ok())
            .map(|text| text.lines().map(str::trim_end).filter(|line| !line.is_empty() && !line.starts_with('#')).collect()).unwrap_or_default()
    }).contains(typed.as_str())
}

#[cfg(test)]
thread_local! {
    static BEFORE_LANES_FOR_TESTS: std::cell::RefCell<&'static [&'static str]> = const { std::cell::RefCell::new(&[]) };
}

#[cfg(test)]
pub(crate) fn set_latin_before_lanes_for_tests(words: &'static [&'static str]) {
    BEFORE_LANES_FOR_TESTS.set(words);
}

/// 2026-12-24: 変換キーで、母音の無い列を英字とみるか。文脈用の表 (2 字の並びを広く持つ: rm・th) にだけある物は数えない
/// (押したこと自体が、英字のままにしない印なので、Space の見分け (english_table_word) より狭い)
pub(crate) fn known_latin(w: &str) -> bool {
    is_word(w)
}

/// 2026-12-23 (作者の決め): 全拼で中国語の語になる列 (beijing・timing) を、中国語より先に英字とみるか。英単語の表 (SCOWL) の語・カタカナ語の
/// 元の英単語 (english_words.tsv)・選んだ言語の語・自分の語と、英字を選んで覚えた語だけを英字とみる。ほかの表 (文脈用・社名と製品名・人と地名・用語・表記) に
/// だけある語は中国語が先 (beijing は 北京)。英語の文の続きなら、どの表の語も英字
pub(crate) fn english_over_pinyin(w: &str) -> bool {
    if in_english_sentence() {
        return english_table_word(w) || english_name_case(w).is_some();
    }
    let ws = words();
    let ordinary = (ws.set.contains(w) && !ws.table_only.contains(w)) || ws.personal.contains(w) || ws.latin.contains(w) || loanword_source(w);
    (ordinary || learned_english(w) || session_english(w)) && !learned_kana(w)
}

/// 2026-12-23 (作者の決め): 中国語のレーン (中) の打ちかけが英単語なら、候補に並べる形 (決まった表記があればその表記。大文字を打っていれば打ったまま) と、
/// よく使う語か (文脈用の表にだけある語は偽)。1 字の列と、拼音の区切りの ' を打った列 (xi'an) は数えない
pub(crate) fn english_in_chinese(keys: &str) -> Option<(String, bool)> {
    let lower = keys.to_ascii_lowercase();
    let rare = words().context.contains(&lower);
    let common = is_word(&lower) || loanword_source(&lower) || (lower != keys && (rare || english_name_case(&lower).is_some()));
    (keys.len() > 1 && !keys.contains('\'') && (common || rare))
        .then(|| (if lower == keys { english_form(keys) } else { keys.to_string() }, common))
}

/// カタカナ語の元の英単語か (かなで打つ語と覚えた語は除く)
pub(crate) fn loanword_source(w: &str) -> bool {
    #[cfg(test)]
    if LOANWORDS_FOR_TESTS.with_borrow(|words| words.contains(&w)) {
        return !learned_kana(w);
    }
    loanword_sources().contains(w) && !learned_kana(w)
}

#[cfg(test)]
thread_local! {
    static LOANWORDS_FOR_TESTS: std::cell::RefCell<&'static [&'static str]> = const { std::cell::RefCell::new(&[]) };
    static CONTEXT_FOR_TESTS: std::cell::RefCell<&'static [&'static str]> = const { std::cell::RefCell::new(&[]) };
}

#[cfg(test)]
pub(crate) fn set_context_words_for_tests(words: &'static [&'static str]) {
    CONTEXT_FOR_TESTS.set(words);
}

#[cfg(test)]
pub(crate) fn set_loanwords_for_tests(words: &'static [&'static str]) {
    LOANWORDS_FOR_TESTS.set(words);
}

/// カタカナ語の元の英単語 (english_words.tsv の 2 列目。小文字)。中国語・韓国語の語や、つなげて打った英語の句と見比べる、日本語としての値段に使う (embedded.rs)
pub(crate) fn loanword_sources() -> &'static HashSet<String> {
    static SOURCES: OnceLock<HashSet<String>> = OnceLock::new();
    SOURCES.get_or_init(|| {
        let dir = test_env("AZK_WORDS_DIR").map(std::path::PathBuf::from).or_else(dll_dir);
        let text = dir.and_then(|dir| std::fs::read_to_string(dir.join("english_words.tsv")).ok()).unwrap_or_default();
        text.lines().filter(|line| !line.starts_with('#')).filter_map(|line| line.split('\t').nth(1))
            .filter(|word| !word.is_empty() && word.bytes().all(|b| b.is_ascii_alphabetic())).map(str::to_ascii_lowercase).collect()
    })
}

/// 2026-12-23: 自動で中国語にした列 (全拼) の候補で、英字の方を選んだ: 英字を選んだ回数に数える (ほかの英字の確定と同じく、3 回で次から英字が先)
pub(crate) fn note_english_over_pinyin(w: &str) {
    if english_learning_eligible(w) && !learned_english(w) {
        append_learned(&[format!("?{w}")]);
    }
}

/// 2026-12-23: 自動で中国語にした列の候補に並べる、英字の形 (決まった表記があればその表記。beijing → Beijing)
pub(crate) fn english_form(w: &str) -> String {
    canonical_case(w).map(str::to_string).or_else(|| english_name_case(w)).unwrap_or_else(|| w.to_string())
}

fn is_word(w: &str) -> bool {
    (words().set.contains(w) || words().latin.contains(w) || learned_english(w) || session_english(w)) && !learned_kana(w)
}

/// 打ち分けで英字になったまとまりを、直しの候補でも英単語として許すか。
pub(super) fn known_typo_word(word: &str) -> bool {
    known_repair_word(&word.to_ascii_lowercase())
}

fn known_repair_word(w: &str) -> bool {
    is_word(w) || words().context.contains(w) || canonical_case(w).is_some() || japanese_context_case(w).is_some_and(|form| !case_only_abbreviation(w, form))
}

/// 2026-12-29: 和文につながるときの表記の表で、書き方の回数から足した略語 (NHK・ATM。tools/english_lists/make_case_caps.py) か。大文字にするのに使うだけで、
/// 打ち間違いの直しでは英単語に数えない (母音が抜けて残った読めない 3 字が略語と同じ綴りになることがあり、数えるとそこが直らない)。
/// 短い略語 (SHORT_ABBREVIATIONS) と、選んだ分野の略語は、今までどおり英単語に数える
fn case_only_abbreviation(w: &str, form: &str) -> bool {
    form.bytes().all(|c| c.is_ascii_uppercase()) && !SHORT_ABBREVIATIONS.contains(&w) && !domain_abbreviations().iter().any(|(lower, _)| lower == w)
}

/// 2026-12-29: 打ち間違いの直しで、AI の採点に渡す読み。回数から足した略語は、大文字にする前の小文字で渡す (大文字にすると点が変わり、
/// 正しく打った略語が、母音を足した別の英単語に直されることがあった)。打った列 (typed) にそのまま大文字である語は替えない
pub(super) fn reading_for_scoring(reading: &str, typed: &str) -> String {
    reading_for_scoring_with(reading, typed, |w| japanese_context_case(w)
        .filter(|form| case_only_abbreviation(w, form) && canonical_case(w).is_none() && english_name_case(w).is_none()))
}

fn reading_for_scoring_with<'a>(reading: &str, typed: &str, form_of: impl Fn(&str) -> Option<&'a str>) -> String {
    let mut out = String::with_capacity(reading.len());
    let mut rest = reading;
    while let Some(c) = rest.chars().next() {
        let end = rest.find(|c: char| !c.is_ascii_alphabetic()).unwrap_or(rest.len());
        if end == 0 {
            out.push(c);
            rest = &rest[c.len_utf8()..];
            continue;
        }
        let word = &rest[..end];
        let lower = word.to_ascii_lowercase();
        out.push_str(if form_of(&lower) == Some(word) && !typed.contains(word) { &lower } else { word });
        rest = &rest[end..];
    }
    out
}

/// 2026-10-25: 文脈用の表 (english_words_context.txt。SCOWL の size 60) にしか無い 3 字以上の語で、ローマ字として読めないもの (bot・app・spam)。
/// 読める語 (emoji・meme・repo) は今までどおり日本語。打っている途中の末尾 (bot の t) は打ちかけとして読む
fn context_only_word(w: &str, at_end: bool) -> bool {
    w.len() >= 3 && !is_word(w) && words().context.contains(w) && !learned_kana(w) && !native_romaji_readable(w, at_end && !FINISHING.get())
}

/// 2026-10-25: 社名・製品名の表にしか無い語を除いた is_word (語の途中にたまたま当たる語を探すとき)
/// 2026-12-05 (a/anchor): 英字の並び s (小文字) が、表の英単語 (3 字以上) と短い英単語 (to・in・a …) だけに区切れるか (英語の句の続き)
fn english_words_to_end(s: &str) -> bool {
    const SHORT: &[&str] = &["a", "i", "to", "in", "on", "at", "of", "is", "it", "an", "as", "by", "if", "or", "up", "us", "we", "he", "me", "my", "no", "so", "do", "go", "be", "am"];
    let n = s.len();
    if n == 0 || n > 40 || !s.bytes().all(|b| b.is_ascii_lowercase()) { return false; }
    let mut ok = vec![false; n + 1];
    ok[0] = true;
    for i in 0..n {
        if !ok[i] { continue; }
        for j in (i + 1)..=n.min(i + 30) {
            let w = &s[i..j];
            if !ok[j] && (if w.len() <= 2 { SHORT.contains(&w) } else { is_lexicon_word(w) }) { ok[j] = true; }
        }
    }
    ok[n]
}

fn is_lexicon_word(w: &str) -> bool {
    is_word(w) && !words().brands.contains(w)
}

fn is_detection_word(w: &str, at_end: bool) -> bool {
    // Short native-language words wait for a word boundary or explicit English context.
    if !is_word(w) { return false; }
    if words().set.contains(w) || learned_english(w) || session_english(w) { return true; }
    (w.len() >= 4 || (FINISHING.get() && at_end)) && !native_romaji_readable(w, at_end && !FINISHING.get())
}

fn native_romaji_readable(word: &str, pending: bool) -> bool {
    if !word.is_ascii() { return false; }
    let bytes = word.as_bytes();
    let mut readable = vec![false; bytes.len() + 1];
    readable[0] = true;
    for i in 0..bytes.len() {
        if !readable[i] { continue; }
        let rest = &word[i..];
        // Foreign-language dictionaries must not turn legitimate ヴ kana into English.
        for syl in SYLLABLES.iter().chain(["va", "vi", "vu", "ve", "vo"].iter()) {
            if rest.starts_with(syl) { readable[i + syl.len()] = true; }
        }
        if bytes[i] == b'n' && (i + 1 == bytes.len() || (!is_vowel(bytes[i + 1]) && bytes[i + 1] != b'y')) {
            readable[i + 1] = true;
        }
        if i + 1 < bytes.len() && ((bytes[i] == bytes[i + 1] && !is_vowel(bytes[i]) && bytes[i] != b'n')
            || (bytes[i] == b't' && bytes[i + 1] == b'c')) {
            readable[i + 1] = true;
        }
        if pending && is_syllable_prefix(rest) { readable[bytes.len()] = true; }
    }
    readable[bytes.len()]
}

// One reverse pass also supplies the suffix evidence used at English/Japanese boundaries.
/// 2026-12-04 (a/anchor、案 C。probe/publish/english_root_1204.md): 区切りの決まりに共通の 2 つの制約の段。
/// 0 = 前のまま、1 = 表に無い語の決まり・英文の途中・点つきの語の点の前・略語の錨だけ (初期値)、2 = さらに DP の中の「並びの終わりまで読み切れるか」を全部
/// 「次の決め所まで読み切れるか」に替える。試験のビルドでは AZK_ANCHOR=0・1・2 で替えられる (ベンチで段ごとに比べるため)。
/// 2026-12-06: 初期値は 1 (誤判定のベンチの日本語の文の誤検出は段 0・1・2 で同じ、英単語 2 つ + 助詞 + かな の 505 行で 段 0 406・段 1 411・段 2 401。
/// 自作の組では段 1 と段 2 が同じ)
/// 3 は試しの段で、2 に加えて、1 字伸ばすと別の表の英単語になる所を、伸ばさない形と日本語の文の中の回数で比べる (extension_penalty)。
/// 4 は段 3b で、3 に加えて、すぐ後ろが子音でも、伸ばした字と後ろの字で 2 字の音節 (s + hi = shi) になる所も比べる
fn anchor_level() -> u8 {
    static LEVEL: OnceLock<u8> = OnceLock::new();
    *LEVEL.get_or_init(|| test_env("AZK_ANCHOR").and_then(|v| v.trim().parse().ok()).unwrap_or(1))
}

/// 2026-12-04 (a/anchor、案 C の 1): 位置ごとに、そこから「次の決め所」までを、ふつうの音節 (native_romaji_suffixes と同じ読み方) で読み切れるか。
/// 決め所は、並びの終わり・表の英単語 (3 字以上) の頭・読めない字 (どの音節も始まらない所)。
/// 前の native_romaji_suffixes は並びの終わりまでの読み切りで、並びの後ろのどこかに読めない字 (打ちかけの子音・点の前の x・後ろの英単語) が
/// 1 つあるだけで全部の位置が偽になり、ずっと前の助詞の切れ目まで消していた (oldwotestsurutokibox で x を打つと、old から box までが 1 語の英字)。
/// pending なら並びの終わりの打ちかけ (音節の頭) も読めるうちに数える。
/// 2026-12-05: 読めない字を決め所にするのは、そこまでに母音のある音節 (ん・っ は数えない) を 2 つ以上読んだときだけ (遠くの読めない字)。
/// 1 音節で読めない字に当たる所 (py + to + rch の to・zqxb + ra + n + d の ra) は表に無い語の途中のことが多いので、読めるうちに数えない
/// (前は to を助詞の切れ目にして表に無い語を py + to + rch と割り、zqxbrand を zqxb + rand と割って英字の学習の判定まで替えていた)
fn local_romaji_suffixes(word: &str, pending: bool) -> Vec<bool> {
    let b = word.as_bytes();
    let n = b.len();
    let syllable_steps: Vec<Vec<usize>> = (0..n).map(|i| {
        let rest = &word[i..];
        SYLLABLES.iter().chain(["va", "vi", "vu", "ve", "vo"].iter())
            .filter(|syl| rest.starts_with(**syl)).map(|syl| i + syl.len()).collect()
    }).collect();
    // ん と っ (重ねた子音・tc) の 1 字
    let mark_steps: Vec<Vec<usize>> = (0..n).map(|i| {
        let mut next = vec![];
        if b[i] == b'n' && (i + 1 == n || (!is_vowel(b[i + 1]) && b[i + 1] != b'y')) { next.push(i + 1); }
        if i + 1 < n && ((b[i] == b[i + 1] && !is_vowel(b[i]) && b[i] != b'n') || (b[i] == b't' && b[i + 1] == b'c')) { next.push(i + 1); }
        next
    }).collect();
    let pending_tail = |i: usize| pending && i < n && is_syllable_prefix(&word[i..]);
    let lexicon_start: Vec<bool> = (0..n).map(|p| ((p + 3)..=n.min(p + 30)).any(|q| word.is_char_boundary(q) && is_lexicon_word(&word[p..q]))).collect();
    let unreadable: Vec<bool> = (0..n).map(|p| syllable_steps[p].is_empty() && mark_steps[p].is_empty() && !pending_tail(p)).collect();
    let mut out = vec![false; n + 1];
    out[n] = true;
    for k in 0..n {
        // reach[p] のビット c: k から p まで、母音のある音節を c 個 (2 で止める) 読んで来られる
        let mut reach = vec![0u8; n + 1];
        reach[k] = 1;
        for p in k..=n {
            if reach[p] == 0 { continue; }
            let far = reach[p] & 0b100 != 0;
            if p == n || pending_tail(p) || (p > k && (lexicon_start[p] || (unreadable[p] && far))) { out[k] = true; break; }
            for c in 0..3 {
                if reach[p] & (1 << c) == 0 { continue; }
                for &q in &syllable_steps[p] { reach[q] |= 1 << (c + 1).min(2); }
                for &q in &mark_steps[p] { reach[q] |= 1 << c; }
            }
        }
    }
    out
}

/// DP の中で使う「そこから日本語として読み切れるか」(大文字は読めない字)。案 C の 2 段目からは次の決め所まで
/// 2026-12-04 (a/anchor、ベンチの比べだけ): 案 C で要らなくなるかもしれない、前の形ごとの狭めた直し 3 つ (略語の表の語を先に英字にする 7787696、
/// かな + 1 字の英字 + 助詞 の前の音節を巻き込まない f76b4cd・17571dd、英文の途中の末尾の打ちかけの子音 6e24793) を外す。試験のビルドで AZK_ANCHOR_DROP=1 のときだけ
fn anchor_drop_old() -> bool {
    static DROP: OnceLock<bool> = OnceLock::new();
    *DROP.get_or_init(|| test_env("AZK_ANCHOR_DROP").as_deref() == Some("1"))
}

fn japanese_suffixes_for(run: &str) -> Vec<bool> {
    if anchor_level() >= 2 && !english_run(&run.to_ascii_lowercase()) { local_romaji_suffixes(run, false) } else { native_romaji_suffixes(run, false) }
}

/// 2026-12-05 (a/anchor): 並び全体が英単語だけに分けられる (空白なしで打った英語の句 downtothis・thebestwayto) なら、案 C の「次の決め所まで」を使わず前の決まりのまま
/// (英語の句の決まりが、並び全体を 1 語の英字にした区切りを語ごとに分けている。助詞に見える音 (to・in) で止めると、to が と になり句にならなかった)
fn english_run(lower: &str) -> bool {
    english_words_to_end(lower)
}

/// 2026-12-04 (a/anchor、案 C の 2 の (ii)): 英字の語のすぐ後ろに来る 2 音の回数 (after_latin.txt) がこの数以上なら、略語の後ろの錨にする
/// (交換の こう 59324・画像の がぞ 1293・なぼ 8)。試験のビルドでは AZK_ANCHOR_AFTER_LATIN で替えられる
fn abbreviation_anchor_floor() -> u32 {
    static FLOOR: OnceLock<u32> = OnceLock::new();
    *FLOOR.get_or_init(|| test_env("AZK_ANCHOR_AFTER_LATIN").and_then(|v| v.trim().parse().ok()).unwrap_or(1000))
}

/// 2026-12-04 (a/anchor、案 C の 2 の (ii)): 語の頭 i から始まる略語の形 (母音も y も無い 2〜4 字) のすぐ後ろが、英字の語の後ろによく来る かな
/// (交換・画像) で次の決め所まで読み切れるなら、その かな の頭の位置 (錨)。表に無い語の決まりは、この位置を越えて英字の語を伸ばさない
/// (前は dlkoukan のように略語と後ろの読める語を丸ごと 1 語の英字にしていた。略語の表の語だけ先に英字にする直し 7787696 は表の外に効かない)
fn abbreviation_anchor_at(lower: &str, i: usize, readable: &[bool]) -> Option<usize> {
    let b = lower.as_bytes();
    if i > 0 && !(is_vowel(b[i - 1]) || b[i - 1] == b'n') { return None; }
    let run_end = i + b[i..].iter().take_while(|&&c| c.is_ascii_lowercase() && !is_vowel(c) && c != b'y').count();
    // 子音の続きの最後の字は、後ろの音節の頭のことが多い (dlk + oukan でなく dl + koukan)
    let p = if run_end > i && run_end < b.len() && SYLLABLES.iter().any(|syl| syl.len() >= 2 && lower[run_end - 1..].starts_with(syl)) { run_end - 1 } else { run_end };
    if !(2..=4).contains(&(p - i)) || p >= b.len() || !readable[p] { return None; }
    let morae = kana_morae(lower, p, 2);
    (morae.len() == 2 && sorted_table_count(AFTER_LATIN, &morae.concat()) >= abbreviation_anchor_floor()).then_some(p)
}

/// 2026-12-04 (a/anchor、案 C の 2 の (i)): 英字の並び lower (小文字) に、日本語の錨があるか。錨は、助詞 (は・が・を・の・に・で・と・も・へ) で、
/// 左が並びの頭からの表の英単語 (3 字以上) で閉じ、右が次の決め所まで 2 音以上の読める かな の所 (shop + を + さがす)。
/// 英文の途中の決まり (sentence_word) は、錨のある並びを英字の語にしない (前は語の終わりまでの読み切りで決め、打ち終えの末尾の子音
/// (…さがしt) や英文の強さ 4 では、を・動詞まで英字にしていた)
fn japanese_anchor_in(lower: &str, pending: bool) -> bool {
    let n = lower.len();
    if n < 6 { return false; }
    let readable = local_romaji_suffixes(lower, pending);
    (3..n).any(|k| {
        let Some(particle) = STRONG_BOUNDARY.iter().find(|p| lower[k..].starts_with(**p)) else { return false };
        let after = k + particle.len();
        after < n && is_lexicon_word(&lower[..k]) && readable[after] && kana_morae(lower, after, 2).len() >= 2
    })
}

/// 2026-12-05 (a/anchor、案 C の錨の続き): i から始まる 2〜3 字の略語 (小文字で打った short_abbreviation の語) のすぐ後ろが、助詞 + 次の決め所まで
/// 2 音以上の読める かな (google + os + は + 速い) か。略語の区切りの錨と同じ形。local は local_romaji_suffixes(lower, false)
fn short_abbreviation_particle_anchor(run: &str, lower: &str, i: usize, local: &[bool]) -> bool {
    let n = lower.len();
    (2..=SHORT_ABBREVIATION_MAX).any(|len| {
        let j = i + len;
        if j >= n || !run.as_bytes()[i..j].iter().all(|b| b.is_ascii_lowercase()) { return false; }
        let w = &lower[i..j];
        let b = lower.as_bytes();
        !TWO_LETTER_DP.contains(&w) && short_abbreviation(w) && !native_romaji_readable(w, false) && !learned_kana(w) && !(b[i] == b'c' && is_vowel(b[i + 1]))
            && STRONG_BOUNDARY.iter().any(|p| lower[j..].starts_with(p) && {
                let after = j + p.len();
                after < n && local[after] && kana_morae(lower, after, 2).len() >= 2
            })
    })
}

/// 2026-12-13 (a/endanchor): 入力の終わりの助詞でも、略語の錨にするか (AZK_END_ANCHOR=0 で前の形。試験の組み立てでだけ読む)
fn end_anchor_on() -> bool {
    static ON: OnceLock<bool> = OnceLock::new();
    *ON.get_or_init(|| test_env("AZK_END_ANCHOR").as_deref() != Some("0"))
}

/// 2026-12-13 (a/endanchor): i から始まる 2〜3 字の略語 (short_abbreviation_particle_anchor と同じ見分け) のすぐ後ろが助詞で、
/// その助詞で並びが終わるか (かなの語 + 略語 + を で手が止まった・Space を押した所)。助詞のあとに読めるかなが 2 音以上続く錨と同じ扱いにする
fn short_abbreviation_particle_at_end(run: &str, lower: &str, i: usize) -> bool {
    let n = lower.len();
    (2..=SHORT_ABBREVIATION_MAX).any(|len| {
        let j = i + len;
        if j >= n || !run.as_bytes()[i..j].iter().all(|b| b.is_ascii_lowercase()) { return false; }
        let w = &lower[i..j];
        let b = lower.as_bytes();
        !TWO_LETTER_DP.contains(&w) && short_abbreviation(w) && !native_romaji_readable(w, false) && !learned_kana(w) && !(b[i] == b'c' && is_vowel(b[i + 1]))
            && STRONG_BOUNDARY.iter().any(|p| &lower[j..] == *p)
    })
}

/// 2026-12-13 (a/endanchor): かなを飲み込む語の罰 (KANA_SWALLOW_PENALTY・2 字の英単語の +1) を付けるときの錨。助詞 + 読めるかな 2 音以上の錨か、
/// 助詞で並びが終わる形 (前は錨にならず、かなの語 + 略語 + を で手が止まると、かなの音を巻き込んだ表の英単語 + 残りのかな (な + gp… を nag + ぷ) に割っていた)
fn swallow_anchor(run: &str, lower: &str, i: usize, local: &[bool]) -> bool {
    short_abbreviation_particle_anchor(run, lower, i, local) || (end_anchor_on() && short_abbreviation_particle_at_end(run, lower, i))
}

fn native_romaji_suffixes(word: &str, pending: bool) -> Vec<bool> {
    let bytes = word.as_bytes();
    let mut readable = vec![false; bytes.len() + 1];
    readable[bytes.len()] = true;
    for i in (0..bytes.len()).rev() {
        let rest = &word[i..];
        // Foreign-language dictionaries must not turn legitimate ヴ kana into English.
        for syl in SYLLABLES.iter().chain(["va", "vi", "vu", "ve", "vo"].iter()) {
            if rest.starts_with(syl) && readable[i + syl.len()] { readable[i] = true; break; }
        }
        if bytes[i] == b'n' && (i + 1 == bytes.len() || (!is_vowel(bytes[i + 1]) && bytes[i + 1] != b'y')) {
            readable[i] |= readable[i + 1];
        }
        if i + 1 < bytes.len() && ((bytes[i] == bytes[i + 1] && !is_vowel(bytes[i]) && bytes[i] != b'n')
            || (bytes[i] == b't' && bytes[i + 1] == b'c')) {
            readable[i] |= readable[i + 1];
        }
        if pending && is_syllable_prefix(rest) { readable[i] = true; }
    }
    readable
}

/// ^ を付けた名前 (yahoo) が lower[i..j] にあり、並びの頭か、後ろが並びの終わり・助詞 (yahoo + de・no・ni …) なら真
fn edge_priority_here(lower: &str, i: usize, j: usize) -> bool {
    let w = &lower[i..j];
    if !words().edge_priority.contains(w) || learned_kana(w) { return false; }
    let rest = &lower[j..];
    i == 0 || rest.is_empty() || !rest.as_bytes()[0].is_ascii_alphabetic()
        || STRONG_BOUNDARY.iter().chain(["ka", "ya", "wa", "kara", "made", "yori", "tte", "toka", "dake", "demo", "nado"].iter()).any(|p| rest.starts_with(p))
}

fn is_priority(w: &str) -> bool {
    (words().priority.contains(w) || learned_english(w) || session_english(w)) && !learned_kana(w)
}

/// 区切ったあとで、ローマ字の音節の並びがちょうど 3 文字の技術用語 (api = あ・ぴ) になっていて、前後が語の切れ目なら英語にまとめる。
/// 区切りの計算の中で優先すると、日本語の語の途中 (へあぴん・しかしながらむ) まで英語にしてしまうので、あとからまとめるだけにする
/// 2026-10-21: かなが日本語の語にならない英単語 (english_boundary_words.txt: no + issue + wo・文の頭の see) も同じ。
/// 入力の終わりに来たときは、打ち終えた (Space・Enter) ときか記号の前だけ (打っている途中は日本語の語の頭かもしれない: soda → そだつ)
fn promote_short_terms(tokens: Vec<Token>) -> Vec<Token> {
    if words().short_priority.is_empty() && words().boundary.is_empty() {
        return tokens;
    }
    let mut out: Vec<Token> = vec![];
    let mut i = 0;
    while i < tokens.len() {
        let mut merged = false;
        for len in 1..=8 {
            if i + len > tokens.len() || tokens[i..i + len].iter().any(|t| t.kind != TokenKind::Romaji) {
                continue;
            }
            let raw: String = tokens[i..i + len].iter().map(|t| t.raw.as_str()).collect();
            let w = raw.to_ascii_lowercase();
            let short = w.len() == 3 && words().short_priority.contains(&w);
            // 前が助詞の音節というだけでは語の切れ目と決められない (その + gore + の・に + dome + の: その・二度目 の中の の・に)。
            // 前は 並びの頭・英単語・英単語のすぐ後ろの助詞 (github + no + issue) のときだけ
            let left_hard = match out.len() {
                0 => true,
                k => out[k - 1].kind == TokenKind::English
                    || (k >= 2 && out[k - 2].kind == TokenKind::English && SHORT_TERM_BOUNDARY.contains(&out[k - 1].raw.to_ascii_lowercase().as_str())),
            };
            let boundary = words().boundary.contains(&w) && raw.bytes().all(|b| b.is_ascii_lowercase()) && left_hard
                && !(out.is_empty() && counter_after_number(&w))
                && (i + len < tokens.len() || FINISHING.get() || !RUN_AT_END.get());
            if (short || boundary) && !learned_kana(&w) {
                // ssh can still be an unfinished っし/っしゃ inside Japanese.
                if i + len == tokens.len() && !FINISHING.get()
                    && w.as_bytes()[0] == w.as_bytes()[1] && is_syllable_prefix(&w[1..]) {
                    continue;
                }
                let mut candidate = out.clone();
                candidate.push(Token { raw: raw.clone(), kind: TokenKind::English });
                let at = candidate.len() - 1;
                candidate.extend(tokens[i + len..].iter().cloned());
                // 2026-10-21: かなが日本語の語にならない英単語は、後ろの助詞を打ち終えてから (ga + house + n の n は 方線 の途中かもしれない)
                if short_term_fits_with(&candidate, at, short) {
                    out.push(Token { raw, kind: TokenKind::English });
                    i += len;
                    merged = true;
                    break;
                }
            }
        }
        if !merged {
            out.push(tokens[i].clone());
            i += 1;
        }
    }
    out
}

/// 2026-12-28: 境目の語の表 (english_boundary_words.txt)。1 行に 1 語で、2 つ目の欄に印のある語は助数詞として読める語
/// (印は主辞書の品詞から付ける。tools/english_lists/mark_counter_words.py)。返すのは (全部の語, 助数詞として読める語)
fn parse_boundary_words(text: &str) -> (HashSet<String>, HashSet<String>) {
    let (mut all, mut counters) = (HashSet::new(), HashSet::new());
    for line in text.lines() {
        let (w, mark) = line.trim().split_once('\t').unwrap_or((line.trim(), ""));
        if w.is_empty() || !w.bytes().all(|b| b.is_ascii_lowercase()) { continue; }
        if !mark.is_empty() { counters.insert(w.to_string()); }
        all.insert(w.to_string());
    }
    (all, counters)
}

/// 2026-12-28: 数字の直後から始まる並びの頭の語 w が、助数詞として読める語か (dome = 度目)。そのときは英字にしない
/// (助数詞に当たらない境目の語 (piece・office) は、数字の後ろでも英字のまま)
fn counter_after_number(w: &str) -> bool {
    AFTER_NUMBER.get() && words().counters.contains(w)
}

thread_local! {
    /// 2026-12-28: 数字の直後から始まる並びを区切っているところか (segment_quantity_run)
    static AFTER_NUMBER: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
}

/// 数字の直後から始まる並びとして f を呼ぶ (f が途中で落ちても元に戻す)
fn after_number_run<T>(f: impl FnOnce() -> T) -> T {
    struct Restore(bool);
    impl Drop for Restore {
        fn drop(&mut self) { AFTER_NUMBER.set(self.0); }
    }
    let _restore = Restore(AFTER_NUMBER.replace(true));
    f()
}

/// 3 文字の技術用語が語の切れ目に収まっているか: 前は 打ち始め・英単語・助詞、後ろは 打ち終わり・英単語・助詞
fn short_term_fits(tokens: &[Token], index: usize) -> bool {
    short_term_fits_with(tokens, index, true)
}

/// 語の切れ目とみなす助詞 (short_term_fits)
const SHORT_TERM_BOUNDARY: &[&str] = &["ha", "ga", "wo", "no", "ni", "de", "to", "mo", "he", "ya"];

/// pending_next: 後ろが打ちかけ (apiw の w) でも収まっているとみなす
fn short_term_fits_with(tokens: &[Token], index: usize, pending_next: bool) -> bool {
    const BOUNDARY: &[&str] = SHORT_TERM_BOUNDARY;
    let fits = |t: Option<&Token>| match t {
        None => true,
        Some(t) => t.kind == TokenKind::English || BOUNDARY.contains(&t.raw.to_ascii_lowercase().as_str()),
    };
    let next = tokens.get(index + 1);
    // 後ろが打ちかけ (apiw → を の途中) なら、まだ決めない (英語のまま)
    let next_pending = pending_next && next.is_some_and(|t| index + 2 == tokens.len() && is_syllable_prefix(&t.raw.to_ascii_lowercase()));
    fits(index.checked_sub(1).and_then(|i| tokens.get(i))) && (fits(next) || next_pending)
}

/// 2026-11-06 (英単語＋する): 語＋サ変の形がふつうの音節だけで読める語の左の切れ目 (助詞と、て形の て)
const SURU_LEFT_BOUNDARY: &[&str] = &["ha", "ga", "wo", "no", "ni", "de", "to", "mo", "he", "ya", "te"];

/// 2026-11-06 (英単語＋する): サ変の形の頭 (する・すれ・した・して・します・しない・される・させる・しよう)
const SURU_FORMS: &[&str] = &["suru", "sure", "sita", "shita", "site", "shite", "sima", "shima", "sina", "shina", "sare", "sase", "siyo", "shiyo"];

/// 2026-11-06 (英単語＋する、利用者の報告 releasesuru): サ変の形のすぐ前で終わる英単語を英字にまとめる。語は english_suru_words.txt にあるもの
/// (ローマ字として読んだかなが変換の辞書で日本語の語にならない英単語。tools/english_lists/make_suru_words.py) だけ。直す崩れ方は 2 つ:
/// - 語全体がローマ字として読める (re|le|a|se + suru = れぇあせする・de|le|te・sa|ve)
/// - t で終わる語の t が、サ変の形の頭と合わさって 1 つの音になる (co|m|mi|tsu|ru = こっみつる・e|di|tsu|ru)。その音は t と残り (su) に分ける
/// ためした (tame)・までした (made) のように、かなが日本語の語になる語は表に入らないので替えない。
/// 語＋サ変の形の全体がローマ字として読めない (re|star|tsu|ru = restart + する) なら日本語ではありえないので、表に無くても英単語の表の語なら英字に
/// (matsuru = まつる の mat は全体が読めるので、表で確かめる)。
/// 語は小文字で打った 4 字以上で、頭は区切りの境目 (音節の途中から始めない)。その語がすでに 1 つの英字の区切りなら何もしない。
/// 語＋サ変の形の全体がふつうの音節だけで読める語 (rake = らけ・kinda = きんだ・commit + suru = こっみつる) は、左が切れ目 (並びの頭・英単語・
/// 助詞・て) のときだけ (和文の語の途中から切り出さない: から + 消して が か + rake + して、平均 + 出して が へい + kinda + して になっていた)。
/// サ変の形のすぐ前がもう 1 つの英字の区切りなら、その前の字を巻き込まない (HaniWord + で + test + した を detest + した にしない)
fn promote_before_suru(run: &str, tokens: Vec<Token>) -> Vec<Token> {
    if words().suru.is_empty() { return tokens; }
    let lower = run.to_ascii_lowercase();
    let n = lower.len();
    let mut starts = Vec::with_capacity(tokens.len() + 1);
    let mut at = 0;
    for t in &tokens {
        starts.push(at);
        at += t.raw.len();
    }
    if at != n { return tokens; }
    starts.push(n);
    let suru_at = |e: usize| SURU_FORMS.iter().find(|f| lower[e..].starts_with(*f)).map(|f| e + f.len());
    for k in 1..tokens.len() {
        if tokens[k].kind != TokenKind::Romaji { continue; }
        let raw = tokens[k].raw.to_ascii_lowercase();
        // サ変の形が始まる所: 区切りの頭 (release + suru) か、t で始まる音の 2 字目 (commi + tsu + ru の s・edi + tsi + ta の s)
        let split_t = raw.len() >= 2 && raw.starts_with('t') && suru_at(starts[k] + 1).is_some();
        let e = if split_t { starts[k] + 1 } else { starts[k] };
        let Some(form_end) = suru_at(e) else { continue };
        let Some(j) = (0..k).find(|&j| {
            let w = &lower[starts[j]..e];
            if e - starts[j] < 4 || !run.as_bytes()[starts[j]..e].iter().all(|b| b.is_ascii_lowercase()) || learned_kana(w) { return false; }
            let readable = native_romaji_readable(&lower[starts[j]..form_end], false);
            let left_fits = j == 0 || tokens[j - 1].kind == TokenKind::English
                || SURU_LEFT_BOUNDARY.contains(&tokens[j - 1].raw.to_ascii_lowercase().as_str());
            let keeps_english = !split_t && tokens[k - 1].kind == TokenKind::English && starts[k - 1] > starts[j];
            (words().suru.contains(w) || (is_lexicon_word(w) && !readable)) && (!readable || left_fits) && !keeps_english
                && !(j == 0 && counter_after_number(w))
        }) else { continue };
        if !split_t && k == j + 1 && tokens[j].kind == TokenKind::English { continue; }
        let mut out: Vec<Token> = tokens[..j].to_vec();
        out.push(Token { raw: run[starts[j]..e].to_string(), kind: TokenKind::English });
        if split_t {
            out.push(Token { raw: run[e..starts[k + 1]].to_string(), kind: TokenKind::Romaji });
            out.extend_from_slice(&tokens[k + 1..]);
        } else {
            out.extend_from_slice(&tokens[k..]);
        }
        // まとめた語のあとにも、もう一度 (release して commit する)。まとめた所は 1 つの英字の区切りになったので、同じ所では止まる
        return promote_before_suru(run, out);
    }
    tokens
}

/// 2026-12-28: かなとして最後まで読める英単語のうち、そのかなが本体の辞書の語にも日本の名前にもならないもの (readable_english.txt。
/// 語<TAB>日本語の文の中に英字のまま出る値。tools/english_lists/make_readable_words.py)。語の順に並べてあり、組み込んだ文字のまま引く
const READABLE_ENGLISH: &str = include_str!("readable_english.txt");

/// 読みの値の表 (READING_VALUES) に載せていない、値の低い読み (宝石) と 5・6 音の読み。形は同じ。かなの並びを英単語に読み替える前の、
/// 日本語としての読み方の値 (KanaLattice) にだけ使う (tools/japanese_readings/make_reading_values.py)
const RARE_READING_VALUES: &str = include_str!("japanese_rare_readings.txt");
/// っ を含む読みのうち、上の 2 つの表に無い物 (同じ形)。重なった子音を っ と読むか、英単語の終わりと次の語の頭に分けるかを決めるのに使う
const SMALL_TSU_READINGS: &str = include_str!("japanese_tsu_readings.txt");
/// てぃ・でぃ・てゅ・でゅ を含む読みのうち、上の 3 つの表に無い物 (同じ形)。th・dh で打つ音を、英単語の途中で切らずに読むかを決めるのに使う
const TH_DH_READINGS: &str = include_str!("japanese_th_dh_readings.txt");
/// 2026-12-30: 「英字 1 字＋語」(Bボタン) のうち、英字と語の打ち始めの子音が同じ物の読みと書き方。英字も小文字のまま続けて打つ (bbotann) と
/// っぼたん になり、書き方は一覧に無かった。日本語の文によく書かれる物だけで、その場で英字と語をつなぐことはしない (tools/initials/make_letter_words.py)
pub(super) const LETTER_WORDS: &str = include_str!("letter_words.txt");
/// 日本語の文に「英字 1 字＋語」が出る回数から出した、その英字 1 字の値。英単語の値 (word_price) と同じ式・同じ分母で、
/// 語の表 (LETTER_WORDS) の元と同じ数えを、英字ごとに全部の語で足した物 (tools/initials/make_letter_words.py が書き出す)
const LETTER_PRICES: [(u8, i64); 18] = [(b'b', 481), (b'c', 565), (b'd', 600), (b'f', 657), (b'g', 577), (b'h', 657), (b'j', 522), (b'k', 651), (b'm', 600),
    (b'p', 705), (b'q', 721), (b'r', 682), (b's', 568), (b't', 590), (b'v', 574), (b'w', 615), (b'y', 729), (b'z', 689)];

/// 語の順に並んだ「語<TAB>値」の表 (頭の # の行は飛ばす) の、key 以上の最初の行から後ろ
fn table_from(mut table: &'static str, key: &str) -> &'static str {
    while table.starts_with('#') { table = table.split_once('\n').map_or("", |(_, rest)| rest); }
    let b = table.as_bytes();
    let (mut lo, mut hi) = (0usize, b.len());
    while lo < hi {
        let start = b[..(lo + hi) / 2].iter().rposition(|&c| c == b'\n').map_or(0, |p| p + 1).max(lo);
        let end = b[start..].iter().position(|&c| c == b'\n').map_or(b.len(), |p| start + p);
        if table[start..end].split('\t').next().unwrap_or("") < key { lo = (end + 1).min(b.len()) } else { hi = start }
    }
    &table[lo..]
}

/// 表の語のうち、text の頭から始まるもの (語の長さ, 値)。語はどれも 4 字以上
fn readable_english_heads(text: &str) -> Vec<(usize, i64)> {
    let Some(key) = text.get(..4) else { return vec![] };
    table_from(READABLE_ENGLISH, key).lines().take_while(|line| line.starts_with(key)).filter_map(|line| {
        let (w, value) = line.split_once('\t')?;
        if text.starts_with(w) { Some((w.len(), value.trim().parse().ok()?)) } else { None }
    }).collect()
}

/// 音の区切りだけで最後まで読めるか (小さいかな le・終わりの n 1 つも)
fn reads_as_morae(word: &str) -> bool {
    let end = kana_morae_ends(word, 0, usize::MAX - 1).last().map_or(0, |(_, e)| *e);
    end == word.len() || (end + 1 == word.len() && word.ends_with('n'))
}

/// 2026-12-28: かなの並びを英単語 + 日本語 に読み替えるのに要る、値の差 (1/100 単位)。日本語だけの 22,060 行で英字が新しく出る行は、
/// 200 で 2 行、250 で 0 行。英単語が英字になる行は 200 と 250 でほとんど同じ
const READABLE_WORD_LINE: i64 = 250;

/// 2026-12-28: かなで読んだ並びの中の、かなが日本語の語にならない英単語 (READABLE_ENGLISH) を英字の 1 語にする。助詞を省いて日本語が続く形
/// (image 変える) は、助詞の前だけを見る promote_short_terms では かな のままだった。全部そろうときだけ:
/// - 語の両端が音の区切りで、小文字で打ってあり、もっと長い英単語の一部でない
/// - 語の前が、並びの頭・英字の語のすぐ後ろ・日本語の語 (2 字以上か助詞) の終わり
/// - 語の後ろが、並びの終わり・英字の語の前・日本語の語 (2 字以上か助詞) の頭。打っている途中は、終わりの 1 音も
/// - 全部を日本語の語に分けて読んだ値 (KanaLattice) が、英単語の値と前後の日本語の値の和より READABLE_WORD_LINE を超えて高い
fn promote_readable_words(run: &str, tokens: Vec<Token>) -> Vec<Token> {
    // 英語の句になるかを見直す前の区切りで見る間 (finishing_phrases) は、先頭の境目の見直しと同じに、これも休む
    if !LEADING_REPAIR.get() { return tokens; }
    let count = tokens.len();
    let out = promote_readable_words_with(run, tokens, |w| words().set.contains(w), READABLE_WORD_LINE);
    if out.len() < count { LEADING_REPAIRED.set(true); }
    out
}

/// promote_readable_words の中身。known は「表の英単語か」
fn promote_readable_words_with(run: &str, tokens: Vec<Token>, known: impl Fn(&str) -> bool + Copy, line: i64) -> Vec<Token> {
    let lower = run.to_ascii_lowercase();
    let mut starts = Vec::with_capacity(tokens.len() + 1);
    let mut at = 0;
    for t in &tokens {
        starts.push(at);
        at += t.raw.len();
    }
    if at != lower.len() { return tokens; }
    starts.push(at);
    let typing = RUN_AT_END.get() && !FINISHING.get();
    let mut first = 0;
    while first < tokens.len() {
        if tokens[first].kind != TokenKind::Romaji { first += 1; continue; }
        let last = (first..tokens.len()).find(|&k| tokens[k].kind != TokenKind::Romaji).unwrap_or(tokens.len());
        let (begin, end) = (starts[first], starts[last]);
        // (値の差, 語の長さ, 頭の区切り, 終わりの区切り)
        let mut best: Option<(i64, usize, usize, usize)> = None;
        let mut lattice: Option<Option<KanaLattice>> = None;
        for k in first..last {
            let i = starts[k];
            for (len, value) in readable_english_heads(&lower[i..end]) {
                let j = i + len;
                let Some(m) = (k + 1..=last).find(|&m| starts[m] >= j).filter(|&m| starts[m] == j) else { continue };
                let w = &lower[i..j];
                // 1 字長い語と、後ろの英字の語の残りも、どちらも表の語なら、つなぎ方はあとの段に任せる
                if m == last && starts.get(m + 1).is_some_and(|&e| known(&lower[i..j + 1]) && known(&lower[j + 1..e])) { continue; }
                if !run.as_bytes()[i..j].iter().all(u8::is_ascii_lowercase) || learned_kana(w) || (i == 0 && counter_after_number(w))
                    || (i.saturating_sub(10).max(begin)..=i).any(|a| (j..=end.min(j + 10)).any(|b| (a, b) != (i, j)
                        && known(&lower[a..b]) && reads_as_morae(&lower[a..b]))) { continue; }
                let open = typing && last == tokens.len();
                let Some(kana) = lattice.get_or_insert_with(|| KanaLattice::new(&lower, begin, end, open)) else { break };
                let Some(rest) = kana.around(i, j, open) else { continue };
                let gain = kana.whole() - rest - value;
                if gain > line && best.is_none_or(|(g, l, ..)| (gain, len) > (g, l)) { best = Some((gain, len, k, m)); }
            }
        }
        if let Some((_, _, k, m)) = best {
            let mut out: Vec<Token> = tokens[..k].to_vec();
            out.push(Token { raw: run[starts[k]..starts[m]].to_string(), kind: TokenKind::English });
            out.extend_from_slice(&tokens[m..]);
            // 残りの かな の中にも、もう一度
            return promote_readable_words_with(run, out, known, line);
        }
        first = last;
    }
    tokens
}

/// kana_morae_ends に、っち を tch と打つ形を足した読み
fn lattice_morae(text: &str, begin: usize) -> Vec<(String, usize)> {
    let mut out = kana_morae_ends(text, begin, usize::MAX - 1);
    loop {
        let at = out.last().map_or(begin, |(_, e)| *e);
        if !text[at..].starts_with("tch") { return out; }
        let rest = kana_morae_ends(text, at + 1, usize::MAX - 1);
        if rest.is_empty() { return out; }
        out.push(("っ".into(), at + 1));
        out.extend(rest);
    }
}

/// lower[begin..end] の音の区切り。打ちかけでない (open でない) なら、終わりの n 1 つも ん と読む
fn closed_morae(lower: &str, begin: usize, end: usize, open: bool) -> Vec<(String, usize)> {
    let text = &lower[..end];
    let mut morae = lattice_morae(text, begin);
    if !open && morae.last().map_or(begin, |m| m.1) + 1 == end && text.ends_with('n') { morae.push(("ん".into(), end)); }
    morae
}

/// text の at から、1 音でも読めるか (lattice_morae が空でないか)
fn reads_a_mora(text: &str, at: usize) -> bool {
    let one = |at: usize| !kana_morae_ends(text, at, 1).is_empty();
    one(at) || text[at..].starts_with("tch") && one(at + 1)
}

/// morae (begin からの音の区切り) のうち、打った字の位置 e で終わる っ (重なった子音の 1 つ目) を前後の字ごとまたぐ読みで、s かその前 (begin から) で始まる物が、読みの表にあるか。
/// open なら、終わりまでが読みの頭になっている物も。long なら、終わりのすぐ後ろに長音が続く
fn spanned_by_reading(morae: &[(String, usize)], begin: usize, s: usize, e: usize, open: bool, long: bool) -> bool {
    const LONGEST: usize = 20;
    let Some(tsu) = morae.iter().position(|(k, q)| *q == e && k == "っ") else { return false };
    ((tsu + 2).saturating_sub(LONGEST)..=tsu).filter(|&i| (if i == 0 { begin } else { morae[i - 1].1 }) <= s).any(|i| {
        let mut word: String = morae[i..=tsu].iter().map(|(k, _)| k.as_str()).collect();
        let head: Vec<char> = word.chars().take(6).collect();
        if readings_from(&head).1 < head.len() { return false; }
        for (k, _) in &morae[tsu + 1..] {
            word.push_str(k);
            if word.chars().count() > LONGEST || !begins_reading(&word) { return false; }
            if reading_value(&word) > 0 || sorted_table_count(SMALL_TSU_READINGS, &word) > 0 { return true; }
        }
        // ここまで来たら、終わりまでが読みの頭
        tsu + 1 < morae.len() && (open || long && begins_reading(&format!("{word}ー")))
    })
}

/// かなで読んだ並びの値。読めない字 (打ち間違いで残った子音) は 1 字ずつ UNREADABLE とし、その前と後ろは語の値で足す
fn kana_region_price(run: &str, begin: usize, end: usize, open: bool) -> i64 {
    const UNREADABLE: i64 = 1400;
    let (mut p, mut sum) = (begin, 0);
    while p < end {
        if let Some(l) = KanaLattice::new(run, p, end, open) { return sum + l.whole(); }
        let q = lattice_morae(&run[..end], p).last().map_or(p, |x| x.1);
        if q > p { sum += KanaLattice::new(run, p, q, false).map_or(0, |l| l.whole()); }
        sum += UNREADABLE;
        p = q + 1;
    }
    sum
}

/// 表の英単語・名前 + 英語の語尾 (mossipese) か。表に無い綴りでも、表の語と同じに数える
fn has_english_suffix(w: &str) -> bool {
    w.len() >= 6 && ENGLISH_SUFFIXES.contains(&&w[w.len() - 3..]) && suffix_stem(&w[..w.len() - 3], suffix_head).is_some()
}

/// 英単語の表 (english_words_*.txt) にある語か
fn in_english_tables(w: &str) -> bool { words().set.contains(w) || words().context.contains(w) }

/// 英単語の表か JA_LATIN_WORDS にある語で、かな と覚えさせていない物
fn known_in_tables(w: &str) -> bool { (in_english_tables(w) || sorted_table_count(JA_LATIN_WORDS, w) > 0) && !learned_kana(w) }

/// 上の表に無くても英字の語と決まっている物 (略語・社名・英単語 + 語尾)
fn other_latin(w: &str) -> bool { SHORT_ABBREVIATIONS.contains(&w) || has_english_suffix(w) || is_word(w) || canonical_case(w).is_some() }

/// 日本語の文の中に、英字のまま出た回数
fn latin_count(w: &str) -> u32 { sorted_table_count(LATIN_JA, w).max(sorted_table_count(JA_LATIN_WORDS, w)) }

/// 英字の語の値 (1/100 単位)。英字の語なら日本語の文の中に出る割合から、どの表にも無い綴りなら字数から
fn latin_price(w: &str, latin: bool, count: u32) -> i64 {
    if latin { (-100.0 * ((f64::from(count) + 0.5) / 7_498_502.0).ln()).round() as i64 } else { 1700 + 300 * w.len() as i64 }
}

/// th・dh + i・u で打つ音 (てぃ・でぃ・てゅ・でゅ) の途中で切れて、英単語 + 日本語 になっていた所 (supagethi を supa + get + ひ) を、かな に戻す。
/// この音の打ち方は珍しい音として高い値が付いているので、手前までが英単語の綴りだと英単語の側が勝っていた。音の値を下げると、
/// 今度は t・d で終わる英単語 + ひ〜 の日本語が崩れるので、前後の かな ごと、全部を日本語として読んだ値と、今の区切りの値を比べて決める
fn restore_th_dh(run: &str, tokens: Vec<Token>) -> Vec<Token> {
    if !["thi", "thu", "dhi", "dhu"].iter().any(|sound| run.contains(sound)) { return tokens; }
    let before = tokens.clone();
    let out = restore_th_dh_with(run, tokens, |w| latin_price(w, known_in_tables(w) || other_latin(w), latin_count(w)), |w| learned_english(w) || session_english(w));
    if out != before { LEADING_REPAIRED.set(true); }
    out
}

/// kept は、使っている人が覚えさせた語 (英字のまま替えない)
fn restore_th_dh_with(run: &str, mut tokens: Vec<Token>, price: impl Fn(&str) -> i64, kept: impl Fn(&str) -> bool) -> Vec<Token> {
    // 全部を日本語として読んだ方がこれだけ良ければ替える (1/100 単位。settle_vowel_boundary の線と同じ)
    const LINE: i64 = 250;
    let b = run.as_bytes();
    let sounds: Vec<usize> = (2..b.len()).filter(|&i| matches!(b[i], b'i' | b'u') && b[i - 1] == b'h' && matches!(b[i - 2], b't' | b'd')).collect();
    if sounds.is_empty() || !b.iter().all(u8::is_ascii_lowercase) { return tokens; }
    let typing = RUN_AT_END.get() && !FINISHING.get();
    let places = |tokens: &[Token]| std::iter::once(0).chain(tokens.iter().scan(0, |at, t| { *at += t.raw.len(); Some(*at) })).collect::<Vec<usize>>();
    let (mut k, mut starts) = (0, places(&tokens));
    while k < tokens.len() {
        let last = (k..tokens.len()).find(|&m| tokens[m].kind == TokenKind::Romaji).unwrap_or(tokens.len());
        // 英単語が 2 つ以上続く所は英語の句なので見ない。境目がどれもこの音の中にある所 (aidenthithi の dent + hit + ひ) だけは、まとめて比べる
        let inside = |m: usize| sounds.iter().any(|&i| (i - 1..=i).contains(&starts[m]));
        if last == k || !(k + 1..last).all(inside) || tokens[k..last].iter().any(|t| kept(&t.raw)) { k = last.max(k + 1); continue; }
        let (s, e) = (starts[k], starts[last]);
        let head = (0..k).rev().take_while(|&m| tokens[m].kind == TokenKind::Romaji).last().unwrap_or(k);
        let stop = (last..tokens.len()).find(|&m| tokens[m].kind == TokenKind::English).unwrap_or(tokens.len());
        let (x, y, ends) = (starts[head], starts[stop], stop == tokens.len());
        let whole = if sounds.iter().any(|&i| i - 2 < e && i + 1 > s) { KanaLattice::new(run, x, y, typing && ends) } else { None };
        // 英単語が列の終わりまで続いていて、かな では終わりの子音が読めない間 (this) は比べない
        let Some(whole) = whole.filter(|l| e < y || l.ends.last().is_some_and(|m| m.0 == y)) else { k = last; continue };
        let kana = |from: usize, to: usize| if from < to { kana_region_price(run, from, to, typing && ends && to == y) } else { 0 };
        if kana(x, s) + tokens[k..last].iter().map(|t| price(&t.raw)).sum::<i64>() + kana(e, y) - whole.with_th_dh(typing && ends, ends && RUN_BEFORE_HYPHEN.get()) <= LINE { k = last; continue; }
        let (mut p, mut new) = (x, vec![]);
        for q in whole.ends.iter().map(|m| m.0).chain([y]) {
            if q > p { new.push(Token { raw: run[p..q].to_string(), kind: TokenKind::Romaji }); p = q; }
        }
        k = head + new.len();
        tokens.splice(head..stop, new);
        starts = places(&tokens);
    }
    tokens
}

/// 2026-12-29: 英単語のすぐ後ろに、母音か y で始まる日本語が続く所の切れ目を決め直す (nugget + いれた・tripod + おくった)。
/// 語の終わりの子音が後ろの母音に取られて、1 字短い英単語 + かな・全部 かな・表に無い長い英字 のどれかになっていた。
/// 2026-12-30: 終わりが s の英単語と、助詞の は (canvas + は) も。s と ha で しゃ と読まれ、1 字短い語 + しゃ (realm + しゃ) や全部 かな に崩れていた。
/// 今の区切りの値と、表の英単語 (4 字以上) + 日本語 に分けた値 (英単語は日本語の文の中に英字のまま出る割合、日本語は KanaLattice) を比べ、
/// 分けた方が線を超えて良いときだけ替える。
/// 2027-01-01: 終わりの子音と次の語の頭の子音が同じ字の所 (tripod + で・petit + とり) も。重なった子音は っ と読まれ、英単語が消えていた。
/// ふつうの日本語の っ を壊さないように、っ と後ろの字の並びの珍しさ (small_tsu_cost) を足して比べ、かな の並びから取り出すのは、
/// っ をまたぐ読みが読みの表に無いときだけ。3 字の英単語から見て、表が無ければ何もしない。
/// latin は、known に無くても英字の語と決まっている物 (略語・社名・英単語 + 語尾)、
/// kept は、使っている人が覚えさせた語 (区切りを替えない)、listed は、known のうち JA_LATIN_WORDS にだけある語、
/// types_c は、その音 (ce など) を c の綴りでも打つ人か。count の 2 つ目は、s + は の切れ目の比べか (その比べだけで使う回数がある)
fn settle_vowel_boundary(run: &str, style: Style, tokens: Vec<Token>) -> Vec<Token> {
    const MOST_PLACES: usize = 16;
    let before = tokens.clone();
    let listed = |w: &str| sorted_table_count(JA_LATIN_WORDS, w) > 0 && !in_english_tables(w);
    let settling = Settling::default();
    let settle = |tokens: Vec<Token>| settle_vowel_boundary_with(run, tokens, &settling, known_in_tables, listed,
        |w| is_word_prefix(w) || context_word_prefix(w), |w, s_ha| {
            let n = latin_count(w);
            if n == 0 && s_ha && w.ends_with('s') { sorted_table_count(LATIN_JA, &format!("{w}+")) } else { n }
        }, other_latin,
        |w| learned_english(w) || session_english(w), |syl| style.adaptive.is_some() && types_c_spelling(&super::romaji_style::load(), syl),
        super::embedded::small_tsu_cost);
    // 1 回に替えるのは、いちばん良くなる 1 か所。確定せずに長く打った列には同じ形が 2 つ以上あるので、替える所が無くなるまでくり返す
    let mut out = tokens;
    for _ in 0..MOST_PLACES {
        let next = settle(out.clone());
        if next == out { break; }
        out = next;
    }
    if out != before { LEADING_REPAIRED.set(true); }
    out
}

/// settle_vowel_boundary が同じ列をくり返し見る間、持ち回る物。どれも打った字だけで決まり、区切りが替わっても同じ
#[derive(Default)]
struct Settling {
    /// 打った字の位置から始まる英単語の、終わりの位置
    words: std::cell::RefCell<HashMap<usize, std::rc::Rc<Vec<usize>>>>,
    /// 範囲 (始まり, 終わり, 打ちかけか) の、読みの表と音の区切り
    lattices: std::cell::RefCell<HashMap<(usize, usize, bool), Option<std::rc::Rc<KanaLattice>>>>,
    morae: std::cell::RefCell<HashMap<(usize, usize, bool), std::rc::Rc<Vec<(String, usize)>>>>,
}

/// kept に key の物があればそれを、無ければ作って足して返す
fn kept_or_made<K: std::hash::Hash + Eq, V: Clone>(kept: &std::cell::RefCell<HashMap<K, V>>, key: K, make: impl FnOnce() -> V) -> V {
    if let Some(v) = kept.borrow().get(&key) { return v.clone(); }
    let v = make();
    kept.borrow_mut().insert(key, v.clone());
    v
}

fn settle_vowel_boundary_with(run: &str, tokens: Vec<Token>, settling: &Settling, known: impl Fn(&str) -> bool + Copy, listed: impl Fn(&str) -> bool, prefix: impl Fn(&str) -> bool + Copy,
    count: impl Fn(&str, bool) -> u32 + Copy, latin: impl Fn(&str) -> bool, kept: impl Fn(&str) -> bool, types_c: impl Fn(&str) -> bool,
    small_tsu_cost: impl Fn(&[char], usize) -> Option<i64>) -> Vec<Token> {
    // 分けた方がこれだけ良ければ替える (1/100 単位)。NEW_WORD・SHORT_WORD は、かな の並びから 5 字以上・4 字の英単語を作るとき、
    // LISTED_WORD は、それが listed の 4 字の語のとき、WEAK は、回数がどちらも無い語を 1 字だけ伸ばすとき、LONGER_BY_ONE は 1 字短い語の方が出やすいとき
    const LINE: i64 = 250;
    const WEAK: i64 = 700;
    const NEW_WORD: i64 = 1050;
    const SHORT_WORD: i64 = 1800;
    const LISTED_WORD: i64 = 1200;
    const LONGER_BY_ONE: i64 = 1000;
    // s + は の切れ目では、今の英字と比べる線は 0 (しゃ の読みの値が かな の側に入っている)、かな の並びから作る線は 5 字以上・4 字でこれだけ。
    // C_SPELLING は、せ・し などを c で打つ人が少ない分 (types_c_spelling の線の 5%) で、c の綴りを かな と読む側に足す。
    // せ を ce と打つ人はもっと少なく、足りないと 拙者 の読みが勝つ (cess + は) ので、ce だけ CE_SPELLING で決める
    const S_HA_WORD: i64 = 250;
    const S_HA_SHORT: i64 = 600;
    const C_SPELLING: i64 = 300;
    const CE_SPELLING: i64 = 1000;
    // 重なった子音の所。線は 4 字以上・3 字の英単語 (今が英字なら 0)。SMALL_TSU_USUAL は、ふつうの日本語の っ が 1 つ入る分の値 (これより珍しい分だけを足す)。
    // UNREADABLE_DOUBLE は、列がかなで読み切れず、珍しさを見られないときに足す値
    const DOUBLED_WORD: i64 = 400;
    const DOUBLED_SHORT: i64 = 600;
    const SMALL_TSU_USUAL: i64 = 400;
    const UNREADABLE_DOUBLE: i64 = 1000;
    // 英単語の字数の上限 (表の語は 36 字まで、覚えた語は 30 字まで)
    const LONGEST: usize = 40;
    let n = run.len();
    if anchor_level() < 1 || n < 5 || !run.bytes().all(|b| b.is_ascii_lowercase()) || known(run) || learned_kana(run) { return tokens; }
    // 続いた英字が、つなげると表の 1 語 (tick + eta) なら、1 語として比べる。替える所が無ければ元の区切りを返す
    let original = tokens;
    let mut tokens: Vec<Token> = Vec::with_capacity(original.len());
    let mut m = 0;
    while m < original.len() {
        let stop = (m..original.len()).find(|&x| original[x].kind == TokenKind::Romaji).unwrap_or(original.len());
        let joined: String = original[m..stop].iter().map(|t| t.raw.as_str()).collect();
        if stop > m + 1 && known(&joined) { tokens.push(Token { raw: joined, kind: TokenKind::English }); m = stop; }
        else { tokens.push(original[m].clone()); m += 1; }
    }
    let b = run.as_bytes();
    let mut starts = Vec::with_capacity(tokens.len() + 1);
    let mut at = 0;
    for t in &tokens { starts.push(at); at += t.raw.len(); }
    if at != n { return original; }
    starts.push(n);
    let typing = RUN_AT_END.get() && !FINISHING.get();
    let price = |w: &str, s_ha: bool| latin_price(w, known(w) || latin(w), count(w, s_ha));
    // 同じ範囲の表は 1 回だけ作る (重なった子音の多い長い列で、所ごとに全体を読み直さない)
    let lattice = |x: usize, y: usize, open: bool| kept_or_made(&settling.lattices, (x, y, open), || KanaLattice::new(run, x, y, open).map(std::rc::Rc::new));
    let kana = |x: usize, y: usize| lattice(x, y, typing && y == n);
    // 区切りの列 [x..y] の今の値
    let current = |x: usize, y: usize, s_ha: bool| {
        let (mut k, mut sum) = (x, 0);
        while k < y {
            if tokens[k].kind == TokenKind::English { sum += price(&tokens[k].raw, s_ha); k += 1; continue; }
            let m = (k..y).find(|&m| tokens[m].kind == TokenKind::English).unwrap_or(y);
            sum += kana(starts[k], starts[m]).map_or_else(|| kana_region_price(run, starts[k], starts[m], typing && starts[m] == n), |l| l.whole());
            k = m;
        }
        sum
    };
    let same = |e: usize| b[e] == b[e - 1] && !is_vowel(b[e]) && b[e] != b'y' && b[e] != b'n';
    // s から始まる英単語で、すぐ後ろが母音・y・同じ子音・は (s の後ろ) の物の終わり。重なった子音の前だけは、3 字の英単語と、今が英字の所の 2 字の語 (nq + quiz) も見る
    let words_from = |s: usize| kept_or_made(&settling.words, s, || std::rc::Rc::new((s + 2..n.min(s + LONGEST + 1)).filter(|&e| {
        let doubled = same(e);
        (e >= s + 4 || doubled) && (is_vowel(b[e]) || b[e] == b'y' || b[e - 1] == b's' && run[e..].starts_with("ha") || doubled) && (known(&run[s..e]) || doubled && latin(&run[s..e]))
    }).collect()));
    // (良くなる値, 頭の区切り, 英単語の終わり, 終わりの区切り)
    let mut best: Option<(i64, usize, usize, usize)> = None;
    // 重なった子音の所の切り方は、ほかに替える所が無いときだけ使う (足す値が違い、大きさを比べられない)
    let mut best_doubled: Option<(i64, usize, usize, usize)> = None;
    for k in 0..tokens.len() {
        let s = starts[k];
        if k > 0 && tokens[k - 1].kind == TokenKind::English { continue; }
        // 続きの並びの頭 (かな の並びの頭か、この区切り)
        let head = (0..k).rev().take_while(|&m| tokens[m].kind == TokenKind::Romaji).last().unwrap_or(k);
        // 今の長い英字が、表の英単語 2 つ (4 字以上どうし) に割り切れるなら、日本語は混ざっていない (tripod + image)
        let end = starts[k + 1];
        if tokens[k].kind == TokenKind::English && !known(&tokens[k].raw) && (s + 4..(end + 1).saturating_sub(4)).any(|x| known(&run[s..x]) && known(&run[x..end])) { continue; }
        let mut left: Option<Option<i64>> = None;
        // 続いた英字の語の並び (hand + some) の終わり
        let tail = (k..tokens.len()).find(|&m| tokens[m].kind == TokenKind::Romaji).unwrap_or(tokens.len());
        let end = starts[tail];
        // その英字のすぐ後ろが、列の終わりか助詞か。助詞かは、そこで切る読みが、いちばん安い読みから LINE 以内かで見る
        // (を + ひろげる は、助詞まで 1 続きの読みが値の表にあって少し安い。それより高くなる所は、助詞で切らない読みを取る)
        let mut closed: Option<bool> = None;
        let mut is_closed = || *closed.get_or_insert_with(|| end == n || {
            let stop = (tail..tokens.len()).find(|&m| tokens[m].kind == TokenKind::English).unwrap_or(tokens.len());
            let open = typing && stop == tokens.len();
            kana(end, starts[stop]).is_some_and(|l| VOWEL_HEAD_PARTICLES.iter().chain(&["da"])
                .any(|p| run[end..starts[stop]].starts_with(p) && l.around(end + p.len(), end + p.len(), open).is_some_and(|cut| cut <= l.whole() + LINE)))
        });
        for &e in words_from(s).iter() {
            let s_ha = b[e - 1] == b's' && run[e..].starts_with("ha");
            let doubled = same(e);
            if e < s + 3 && tokens[k].kind == TokenKind::Romaji { continue; }
            // 表の語 (glade + が、hand + some + が) は、語の途中で切って残りを かな (glad + えが、hands + おめが) にしない。表に無い長い英字 (tripodos + を) は、助詞の頭の字を取る読み (お + すぉ) にしない
            if e < end && tokens[k].kind == TokenKind::English && is_closed()
                && (tokens[k..tail].iter().all(|t| known(&t.raw) || latin(&t.raw)) || !lattice_morae(run, e).iter().any(|(_, q)| *q == end)) { continue; }
            // 重なった子音を中に持つ長い英字も、後ろが列の終わりか助詞なら 1 つの語
            if doubled && e < end && tokens[k].kind == TokenKind::English && (!lattice_morae(run, e).iter().any(|(_, q)| *q == end) || is_closed()) { continue; }
            // かな の並びから取り出すのは、日本語の文の中に英字で出たことのある語だけ (打ち間違いで残った子音の前後が、出番の無い語の綴りと重なる)
            if tokens[k].kind == TokenKind::Romaji && count(&run[s..e], s_ha) == 0 { continue; }
            // listed の語は、今の英字を伸ばす形には使わない (日本語の打ち間違いで英字と取り違えた所が、もっと長い英字になる)
            if listed(&run[s..e]) && (k..tokens.len()).any(|m| tokens[m].kind == TokenKind::English && starts[m + 1] < e) { continue; }
            // 打っている途中で、もっと長い表の英単語の頭なら待つ
            if typing && prefix(&run[s..]) { continue; }
            // 比べる範囲は、分けた後ろの かな が続く所まで (次の英字の語の前まで)
            let stop = (k..tokens.len()).find(|&m| tokens[m].kind == TokenKind::English && starts[m] > e && tokens[m - 1].kind == TokenKind::Romaji && starts[m - 1] >= e)
                .unwrap_or(tokens.len());
            if tokens[k..stop].iter().any(|t| t.kind == TokenKind::English && kept(&t.raw)) { continue; }
            if starts[k + 1] == e && tokens[k].kind == TokenKind::English && tokens[k + 1..stop].iter().all(|t| t.kind == TokenKind::Romaji) { continue; }
            // かな の並びから英単語を作る形 (日本語の打ち間違いとぶつかる) と、語の回数と後ろの かな の出やすさの比べ (extension_score) に反して
            // 今の英単語を 1 字だけ伸ばす形は、はっきり良いときだけ
            let need = if tokens[k].kind == TokenKind::Romaji {
                    if e > s + 4 { if s_ha { S_HA_WORD } else { NEW_WORD } } else if listed(&run[s..e]) { LISTED_WORD } else if s_ha { S_HA_SHORT } else { SHORT_WORD }
                } else if starts[k + 1] + 1 != e { if s_ha { 0 } else { LINE } }
                else if extension_score_with(run, s, e, known, true).is_some_and(|x| x > 0.0) { LONGER_BY_ONE }
                else if s_ha { 0 }
                else if count(&run[s..e], false) == 0 && count(&run[s..e - 1], false) == 0 { WEAK } else { LINE };
            let romaji = tokens[k].kind == TokenKind::Romaji;
            let last = stop == tokens.len();
            let long = last && RUN_BEFORE_HYPHEN.get();
            if doubled {
                // 後ろに 1 音も無い間は、切れ目か っ か決められない
                if !reads_a_mora(&run[..starts[stop]], e) { continue; }
                let (x, y, open) = (starts[head], starts[stop], typing && last);
                if romaji && spanned_by_reading(&kept_or_made(&settling.morae, (x, y, open), || std::rc::Rc::new(closed_morae(run, x, y, open))), x, s, e, open, long) { continue; }
            }
            // 重なった子音の所は、前と後ろの値を、並びの全部を読んだ表から取る (切れ目が合う所では、分けて読んだ値と同じ)
            let all = if doubled { kana(starts[head], starts[stop]) } else { None };
            let rest = match all.as_ref().and_then(|l| l.place(e)) { Some(q) => all.as_ref().and_then(|l| l.after(q, false)), None => kana(e, starts[stop]).and_then(|l| l.after(0, typing && !doubled && last)) };
            let Some(rest) = rest else { continue };
            // 前の かな は、並びの頭か、日本語の語 (2 字以上か助詞) の終わり
            let Some(left) = *left.get_or_insert_with(|| if head == k { Some(0) } else {
                // 重なった子音の 1 つ目で終わる かな は読めない (っ のあとに何も無い)
                if s > 0 && b[s] == b[s - 1] && !is_vowel(b[s]) && b[s] != b'n' { return None; }
                match all.as_ref().and_then(|l| l.place(s)) { Some(q) => all.as_ref().and_then(|l| l.before(q)), None => lattice(starts[head], s, false).and_then(|l| l.before(l.left.len() - 1)) }
            }) else { break };
            // 前の助詞と英字 1 字が、3 字の英単語に見える所 (numade + b + bubunn の deb)。「英字 1 字＋表の語」と読む方が良いなら、っ のまま残す (一覧に Bぶぶん が出る)
            if doubled && romaji && all.as_ref().and_then(|l| l.with_letter_word(e, b[e - 1], typing && last, long)).is_some_and(|letter| letter <= left + price(&run[s..e], s_ha) + rest) { continue; }
            let c_spelled: i64 = if !s_ha { 0 } else { (k..stop).filter(|&m| tokens[m].kind == TokenKind::Romaji && starts[m] < e).map(|m| match tokens[m].raw.as_str() {
                "ce" if !types_c("ce") => CE_SPELLING,
                "ca" | "ci" | "cu" | "co" if !types_c(&tokens[m].raw) => C_SPELLING,
                _ => 0,
            }).sum() };
            let gain = current(head, stop, s_ha) + c_spelled - left - price(&run[s..e], s_ha) - rest;
            let (gain, need) = if !doubled { (gain, need) } else {
                let (lower, strange) = match all.and_then(|l| { let (c, best) = l.with_small_tsu(e, (typing || long) && last)?; Some((l, c, best)) }) {
                    Some((l, c, best)) => {
                        let Some(cost) = small_tsu_cost(&l.kana, c) else { continue };
                        let crossed = best.is_some_and(|b| b <= l.whole());
                        // 今が英字でも、全体が っ をまたぐ日本語の語として読めるなら替えない
                        if !romaji && crossed { continue; }
                        let strange = cost - SMALL_TSU_USUAL;
                        (if crossed { l.whole() - best.unwrap_or(0) } else { 0 }, if crossed { strange.min(0) } else { strange })
                    }
                    None => (0, UNREADABLE_DOUBLE),
                };
                (if romaji { gain + strange - lower } else { gain }, if !romaji { 0 } else if e > s + 3 { DOUBLED_WORD } else { DOUBLED_SHORT })
            };
            let best = if doubled { &mut best_doubled } else { &mut best };
            if gain > need && best.is_none_or(|(g, ..)| gain > g) { *best = Some((gain, k, e, stop)); }
        }
    }
    let Some((_, k, e, stop)) = best.or(best_doubled) else { return original };
    let mut out: Vec<Token> = tokens[..k].to_vec();
    out.push(Token { raw: run[starts[k]..e].to_string(), kind: TokenKind::English });
    let mut p = e;
    for (_, q) in lattice_morae(&run[..starts[stop]], e) { out.push(Token { raw: run[p..q].to_string(), kind: TokenKind::Romaji }); p = q; }
    if p < starts[stop] { out.push(Token { raw: run[p..starts[stop]].to_string(), kind: TokenKind::Romaji }); }
    out.extend_from_slice(&tokens[stop..]);
    out
}

/// 2026-12-28: ローマ字の並びを日本語の語に分けて読む値の表 (値の付け方は kana_price と同じ)。頭からと終わりからの両方を持つ
struct KanaLattice {
    /// 音の境目: (打った字の位置, かな の字の位置)
    ends: Vec<(usize, usize)>,
    /// かな の字の位置ごとの、頭からその位置まで・その位置から終わりまでの値
    left: Vec<i64>,
    right: Vec<i64>,
    /// 語の値 (字の位置, 字の数 1〜6)。表に無ければ 0
    values: Vec<[u32; 6]>,
    kana: Vec<char>,
}

/// 読みの値 (READING_VALUES と、値の低い読みの表)。どちらにも無ければ 0
fn reading_value(kana: &str) -> u32 {
    match sorted_table_count(READING_VALUES, kana) { 0 => sorted_table_count(RARE_READING_VALUES, kana), value => value }
}

/// kana の頭から 1〜6 字の、それぞれの読みの値と、読みの表 (3 つのどれか) の語の頭になっている字数 (6 まで)。
/// 1 字打つごとに、ほとんど同じ並びを読み直すので、引いた値はスレッドごとに覚えておく (表の中身だけで決まる値。KNOWN 個を超えたら空にする)
fn readings_from(kana: &[char]) -> ([u32; 6], usize) {
    const KNOWN: usize = 2048;
    thread_local! { static SEEN: std::cell::RefCell<HashMap<[char; 6], ([u32; 6], usize)>> = Default::default(); }
    let key: [char; 6] = std::array::from_fn(|l| kana.get(l).copied().unwrap_or('\0'));
    SEEN.with_borrow_mut(|seen| {
        if let Some(found) = seen.get(&key) { return *found; }
        let (mut word, mut values, mut begun) = (String::new(), [0; 6], 0);
        for (l, c) in kana.iter().take(6).enumerate() {
            word.push(*c);
            if !begins_reading(&word) { break; }
            values[l] = reading_value(&word);
            begun = l + 1;
        }
        if seen.len() >= KNOWN { seen.clear(); }
        seen.insert(key, (values, begun));
        (values, begun)
    })
}

/// 読みの表 (3 つのどれか) に、head で始まる語があるか
fn begins_reading(head: &str) -> bool {
    [READING_VALUES, RARE_READING_VALUES, SMALL_TSU_READINGS].iter().any(|t| table_from(t, head).starts_with(head))
}

impl KanaLattice {
    const STEP: i64 = 200;
    const UNKNOWN: i64 = 1200;
    const FAR: i64 = i64::MAX / 4;

    /// lower[begin..end] を読む。終わりまで読めなければ None (open なら、終わりの打ちかけの子音は読まずに置く)
    fn new(lower: &str, begin: usize, end: usize, open: bool) -> Option<KanaLattice> {
        let text = &lower[..end];
        let morae = closed_morae(lower, begin, end, open);
        let stop = morae.last().map_or(begin, |(_, e)| *e);
        if stop < end && !(open && (is_syllable_prefix(&text[stop..]) || text[stop..].bytes().all(|c| c == text.as_bytes()[stop]))) { return None; }
        let mut ends = vec![(begin, 0)];
        let mut kana: Vec<char> = vec![];
        for (k, e) in &morae { kana.extend(k.chars()); ends.push((*e, kana.len())); }
        let n = kana.len();
        let values: Vec<[u32; 6]> = (0..n).map(|i| readings_from(&kana[i..]).0).collect();
        let mut lattice = KanaLattice { ends, left: vec![Self::FAR; n + 1], right: vec![Self::FAR; n + 1], values, kana };
        lattice.left[0] = 0;
        lattice.right[n] = 0;
        for i in 0..n { for l in 1..=6.min(n - i) { if let Some(v) = lattice.step(i, l) { lattice.left[i + l] = lattice.left[i + l].min(lattice.left[i] + v); } } }
        for i in (0..n).rev() { for l in 1..=6.min(n - i) { if let Some(v) = lattice.step(i, l) { lattice.right[i] = lattice.right[i].min(lattice.right[i + l] + v); } } }
        Some(lattice)
    }

    /// 字の位置 i から l 字の語の値 (表に無い 1 字は UNKNOWN、2 字以上は None)
    fn step(&self, i: usize, l: usize) -> Option<i64> {
        match self.values[i][l - 1] { 0 if l == 1 => Some(Self::UNKNOWN + Self::STEP), 0 => None, v => Some(i64::from(v) + Self::STEP) }
    }

    /// 日本語の語 (2 字以上か助詞) の値
    fn word(&self, i: usize, l: usize) -> Option<i64> {
        if self.values[i][l - 1] == 0 || (l == 1 && !"はがをのにでともへやかねよなわ".contains(self.kana[i])) { None } else { self.step(i, l) }
    }

    fn whole(&self) -> i64 { self.right[0] }

    /// 打った字の位置 e で終わる っ を含む読みのうち、いちばん安い読み方の値。どの表にも無ければ None。open なら、終わりまでが語の打ちかけの物も
    fn with_small_tsu(&self, e: usize, open: bool) -> Option<(usize, Option<i64>)> {
        let c = self.ends.iter().find(|x| x.0 == e).and_then(|x| x.1.checked_sub(1)).filter(|&c| self.kana[c] == 'っ')?;
        let n = self.kana.len();
        let mut best: Option<i64> = None;
        let mut take = |x: i64| if best.is_none_or(|b| x < b) { best = Some(x); };
        let text = |i: usize, j: usize| self.kana[i..j].iter().collect::<String>();
        let begun = |table: &'static str, head: &str| table_from(table, head).lines().take_while(|x| x.starts_with(head)).take(60)
            .filter_map(|x| x.split('\t').nth(1)?.parse::<i64>().ok()).min();
        for i in c.saturating_sub(10)..=c {
            // 2 つの表の語は、っ の前と後ろの字ごとまたぐ物だけ (きって・かった)
            if i < c && i + 4 >= c {
                for l in (c + 2 - i)..=6.min(n - i) { if self.values[i][l - 1] > 0 { if let Some(v) = self.step(i, l) { take(self.left[i] + v + self.right[i + l]); } } }
                if open && n - i <= 6 && c + 1 < n {
                    if let Some(v) = [READING_VALUES, RARE_READING_VALUES].iter().filter_map(|t| begun(t, &text(i, n))).min() { take(self.left[i] + v + Self::STEP); }
                }
            }
            if readings_from(&self.kana[i..]).1 < 6.min(c + 1 - i) { continue; }
            // その並びで始まる読みが無くなったら、この先は見なくてよい
            let mut begins = true;
            for l in (c + 1 - i)..=14.min(n - i) {
                let word = text(i, i + l);
                begins = table_from(SMALL_TSU_READINGS, &word).starts_with(&word);
                if !begins { break; }
                let v = sorted_table_count(SMALL_TSU_READINGS, &word);
                if v > 0 { take(self.left[i] + i64::from(v) + Self::STEP + self.right[i + l]); }
            }
            if open && begins { if let Some(v) = begun(SMALL_TSU_READINGS, &text(i, n)) { take(self.left[i] + v + Self::STEP); } }
        }
        Some((c, best))
    }

    /// 打った字の位置 e の っ から後ろを「英字 1 字 (letter)＋表の語」(b + bubunn) と読む時の、全部の値。表の語でなければ None。
    /// open なら終わりまでが語の打ちかけの物も、long なら すぐ後ろに長音が続く語の物も
    fn with_letter_word(&self, e: usize, letter: u8, open: bool, long: bool) -> Option<i64> {
        let c = self.ends.iter().find(|x| x.0 == e).and_then(|x| x.1.checked_sub(1)).filter(|&c| self.kana[c] == 'っ')?;
        let price = LETTER_PRICES.iter().find(|x| x.0 == letter)?.1;
        let rest: String = self.kana[c + 1..].iter().collect();
        LETTER_WORDS.lines().filter_map(|line| line.split_once('\t')).filter(|(_, form)| form.as_bytes()[0].eq_ignore_ascii_case(&letter))
            .any(|(word, _)| rest.starts_with(word) || word.strip_prefix(rest.as_str()).is_some_and(|more| open || (long && more.starts_with('ー'))))
            .then(|| self.left[c] + price + self.right[c + 1])
    }

    /// 全部の値 (whole) を、6 字より長い読みの語も使って出し直した物。見るのは てぃ・でぃ・てゅ・でゅ を含む語だけ。
    /// open なら終わりまでが語の打ちかけの物も、long なら すぐ後ろに長音が続く語の物も
    fn with_th_dh(&self, open: bool, long: bool) -> i64 {
        const LONGEST: usize = 16;
        let n = self.kana.len();
        let text = |i: usize, j: usize| self.kana[i..j].iter().collect::<String>();
        let begun = |table: &'static str, head: &str| table_from(table, head).lines().take_while(|x| x.starts_with(head)).take(60)
            .filter_map(|x| x.split('\t').nth(1)?.parse::<i64>().ok()).min();
        let mut best = self.whole();
        for c in (1..n).filter(|&c| matches!(self.kana[c], 'ぃ' | 'ゅ') && matches!(self.kana[c - 1], 'て' | 'で')) {
            for i in (c + 1).saturating_sub(LONGEST)..c {
                for table in [SMALL_TSU_READINGS, TH_DH_READINGS] {
                    for l in (c + 1 - i)..=LONGEST.min(n - i) {
                        let word = text(i, i + l);
                        // その並びで始まる読みが無くなったら、この先は見なくてよい
                        if !table_from(table, &word).starts_with(&word) { break; }
                        let v = sorted_table_count(table, &word);
                        if v > 0 { best = best.min(self.left[i] + i64::from(v) + Self::STEP + self.right[i + l]); }
                    }
                }
                if open || long {
                    let tail = text(i, n) + if long { "ー" } else { "" };
                    if let Some(v) = [READING_VALUES, RARE_READING_VALUES, SMALL_TSU_READINGS, TH_DH_READINGS].iter().filter_map(|t| begun(t, &tail)).min() { best = best.min(self.left[i] + v + Self::STEP); }
                }
            }
        }
        best
    }

    /// 打った字の位置 b の切れ目の、かな の字の位置。切れ目でなければ None
    fn place(&self, b: usize) -> Option<usize> { self.ends.iter().find(|e| e.0 == b).map(|e| e.1) }

    /// 打った字の i から j までを除いた、前と後ろの値の和。前か後ろが日本語の語で接していなければ None
    fn around(&self, i: usize, j: usize, open: bool) -> Option<i64> { Some(self.before(self.place(i)?)? + self.after(self.place(j)?, open)?) }

    /// かな の字の位置 p までの値。p が日本語の語の終わりでなければ None
    fn before(&self, p: usize) -> Option<i64> {
        if p == 0 { Some(0) } else { (1..=6.min(p)).filter_map(|l| Some(self.left[p - l] + self.word(p - l, l)?)).min() }
    }

    /// かな の字の位置 q から後ろの値。q が日本語の語の始まりでなければ None
    fn after(&self, q: usize, open: bool) -> Option<i64> {
        let n = self.left.len() - 1;
        // 打っている途中は、終わりの 1 音と、日本語の語の打ちかけ (みが = みがく の頭) も
        let started = || {
            let rest: String = self.kana[q..].iter().collect();
            self.ends[self.ends.len() - 2].1 == q || table_from(READING_VALUES, &rest).starts_with(&rest)
        };
        if q == n { return Some(0); }
        if open && started() { return Some(self.right[q]); }
        (1..=6.min(n - q)).filter_map(|l| Some(self.right[q + l] + self.word(q, l)?)).min()
    }
}

/// 英数モードで打った語のうち、かなで打つと崩れる語 (keltype → けltype)。
/// パスワードを打つこともあるのでファイルには書かず、このアプリを開いている間だけ覚える。
/// かな入力でこの語を打って英字のまま確定したら、learn_from_commit がファイルに書く
static SESSION_ENGLISH: std::sync::Mutex<Option<HashSet<String>>> = std::sync::Mutex::new(None);

fn session_english(w: &str) -> bool {
    SESSION_ENGLISH.lock().map_or(false, |s| s.as_ref().is_some_and(|set| set.contains(w)))
}

#[cfg(test)]
pub(crate) fn session_english_for_test(w: &str) -> bool {
    session_english(w)
}

/// ローマ字として最後まで読めるか (読めない文字も英単語も入らない)
pub fn reads_as_romaji(word: &str) -> bool {
    let _learning = SegmentLearning::new();
    let (tokens, flags) = segment_run_raw(word, style());
    tokens.iter().all(|t| t.kind == TokenKind::Romaji) && !flags.iter().any(|f| *f)
}

/// iPad 版: 英字の語が、英単語の表・社名と製品名の表・文脈の表・覚えた英字の語のどれかにあるか (打ち間違いの候補で、英字に決まった所に 1 字足すかを決める)
pub fn known_latin_word(word: &str) -> bool {
    let w = word.to_ascii_lowercase();
    is_word(&w) || words().brands.contains(&w) || words().context.contains(&w)
}

/// 英数モードで打ち終えた語を受け取り、覚える対象 (かなで打つと崩れる語) ならメモリに覚えて true
pub fn note_latin_word(word: &str) -> bool {
    if word.len() < 3 || word.len() > 30 || !word.chars().all(|c| c.is_ascii_alphabetic()) {
        return false;
    }
    let w = word.to_ascii_lowercase();
    if words().set.contains(&w) || learned_kana(&w) || learned_english(&w) || reads_as_romaji(&w) {
        return false;
    }
    if let Ok(mut guard) = SESSION_ENGLISH.lock() {
        let set = guard.get_or_insert_with(HashSet::new);
        if set.len() < 1000 {
            set.insert(w);
        }
    }
    true
}

/// 和文の中で英数モードにして打った語をファイルに書く (次からかな入力でも英字)
pub fn persist_english(word: &str) {
    if super::direct_field::private_field() {
        return;
    }
    let w = word.to_ascii_lowercase();
    if !english_learning_eligible(&w) || learned_english(&w) {
        return;
    }
    append_learned(&[format!("+{w}")]);
}

fn append_learned(lines: &[String]) {
    // 2026-10-20 (Codex の再調査 M1): 覚えてはいけない欄 (IS_PRIVATE) では、どの経路からも書かない
    if cfg!(test) || super::direct_field::private_field() { return; }
    let Some(path) = learned_path() else { return };
    crate::debug_log::write(&format!("auto_english: learned {lines:?}"));
    use std::io::Write;
    if let Ok(mut file) = std::fs::OpenOptions::new().create(true).append(true).open(path) {
        let _ = writeln!(file, "{}", lines.join("\n"));
    }
}

// Ordinary romaji must not become English merely because it was committed literally.
fn english_learning_eligible(word: &str) -> bool {
    (3..=30).contains(&word.len()) && word.bytes().all(|b| b.is_ascii_lowercase())
        && !native_romaji_readable(word, false)
}

/// 2026-12-24 (作者の決め): 変換キーの一覧で韓国語・中国語を選んで確定した列の、その言語 (最後に選んだ方)
pub(crate) fn learned_lane(typed: &str) -> Option<super::korean_lane::Lane> {
    #[cfg(test)]
    if let Some(lane) = LANES_FOR_TESTS.with_borrow(|lanes| lanes.get(typed).copied()) {
        return Some(lane);
    }
    with_learned(|l| l.lanes.get(typed).copied())
}

/// 列の言語を覚える (None は忘れる: 覚えた列で、打ったままの英字を選んだ・自動で韓国語にした確定を戻した)
pub(crate) fn note_lane(typed: &str, lane: Option<super::korean_lane::Lane>) {
    if !lane_learnable(typed) || learned_lane(typed) == lane {
        return;
    }
    #[cfg(test)]
    LANES_FOR_TESTS.with_borrow_mut(|lanes| match lane {
        Some(lane) => { lanes.insert(typed.to_string(), lane); }
        None => { lanes.remove(typed); }
    });
    append_learned(&[lane_line(typed, lane)]);
}

fn lane_learnable(typed: &str) -> bool {
    (1..=64).contains(&typed.len()) && typed.bytes().all(|b| b.is_ascii_alphabetic() || b == b'\'')
}

/// 覚えた列の行 (@ko・@zh・忘れたら @-)。前の版は @ の行を読み飛ばす
fn lane_line(typed: &str, lane: Option<super::korean_lane::Lane>) -> String {
    use super::korean_lane::Lane;
    let mark = match lane { Some(Lane::Korean) => "ko", Some(Lane::Chinese) => "zh", None => "-" };
    format!("@{mark} {typed}")
}

#[cfg(test)]
thread_local! {
    static LANES_FOR_TESTS: std::cell::RefCell<HashMap<String, super::korean_lane::Lane>> = std::cell::RefCell::default();
}

/// + は既存の英字学習、? は明示的な英字変換の確認、- はかなへの訂正、@ は韓国語・中国語を選んだ列。
#[derive(Default)]
struct Learned {
    lanes: HashMap<String, super::korean_lane::Lane>,
    english: HashSet<String>,
    kana: HashSet<String>,
    confirmations: HashMap<String, u8>,
    modified: Option<std::time::SystemTime>,
    path: Option<std::path::PathBuf>,
}

impl Learned {
    fn matches(&self, path: &Option<std::path::PathBuf>, modified: Option<std::time::SystemTime>) -> bool {
        self.path == *path && self.modified == modified
    }
}

static LEARNED: std::sync::Mutex<Option<std::sync::Arc<Learned>>> = std::sync::Mutex::new(None);

thread_local! {
    static SEGMENT_LEARNING: std::cell::RefCell<Option<std::sync::Arc<Learned>>> = const { std::cell::RefCell::new(None) };
}

#[cfg(test)]
thread_local! {
    static LEARNED_REFRESH_QUERIES: std::cell::Cell<usize> = const { std::cell::Cell::new(0) };
}

// Keep one authenticated learning snapshot throughout a classification pass.
pub(super) struct SegmentLearning(bool);

impl SegmentLearning {
    pub(super) fn new() -> Self {
        let owns_snapshot = SEGMENT_LEARNING.with_borrow(Option::is_none);
        if owns_snapshot {
            let learned = refresh_learned();
            SEGMENT_LEARNING.with_borrow_mut(|snapshot| *snapshot = Some(learned));
        }
        Self(owns_snapshot)
    }
}

impl Drop for SegmentLearning {
    fn drop(&mut self) {
        if self.0 {
            SEGMENT_LEARNING.with_borrow_mut(|snapshot| *snapshot = None);
        }
    }
}

fn learned_path() -> Option<std::path::PathBuf> {
    if !shared::winsec::private_data_allowed() { return None; }
    if cfg!(test) {
        return std::env::var_os("AZK_TEST_LEARNED").map(std::path::PathBuf::from)
            .filter(|path| !path.components().any(|part| {
                let name = part.as_os_str().to_string_lossy();
                name.eq_ignore_ascii_case("AppData") || name.eq_ignore_ascii_case("dist")
            }));
    }
    Some(data_dir()?.join("english_learned.txt"))
}

/// ほかのアプリで覚えた語も使えるように、判定ごとにファイルの更新を確認する
fn refresh_learned() -> std::sync::Arc<Learned> {
    #[cfg(test)]
    LEARNED_REFRESH_QUERIES.set(LEARNED_REFRESH_QUERIES.get() + 1);
    let path = learned_path();
    let modified = path.as_ref().and_then(|p| std::fs::metadata(p).ok()).and_then(|m| m.modified().ok());
    let mut guard = LEARNED.lock().unwrap_or_else(|e| e.into_inner());
    if guard.as_ref().map_or(true, |l| !l.matches(&path, modified)) {
        let text = path.as_ref().and_then(|p| std::fs::read_to_string(p).ok()).unwrap_or_default();
        let mut learned = parse_learned(&text);
        learned.modified = modified;
        learned.path = path;
        *guard = Some(std::sync::Arc::new(learned));
    }
    std::sync::Arc::clone(guard.as_ref().unwrap())
}

fn with_learned<T>(f: impl FnOnce(&Learned) -> T) -> T {
    let snapshot = SEGMENT_LEARNING.with_borrow(Clone::clone).unwrap_or_else(refresh_learned);
    f(&snapshot)
}

fn parse_learned(text: &str) -> Learned {
    let mut learned = Learned::default();
    // 後の行が勝つ (英字 → かな → 英字 と直したら英字)
    for line in text.lines() {
        let line = line.trim();
        if let Some(w) = line.strip_prefix('+') {
            if !english_learning_eligible(w) { continue; }
            learned.kana.remove(w);
            learned.english.insert(w.to_string());
            learned.confirmations.remove(w);
        } else if let Some(w) = line.strip_prefix('?') {
            if !english_learning_eligible(w) { continue; }
            let count = learned.confirmations.entry(w.to_string()).or_default();
            *count = count.saturating_add(1).min(3);
            if *count == 3 {
                learned.kana.remove(w);
                learned.english.insert(w.to_string());
            }
        } else if let Some(w) = line.strip_prefix('-') {
            learned.english.remove(w);
            learned.confirmations.remove(w);
            learned.kana.insert(w.to_string());
        } else if let Some((mark, typed)) = line.strip_prefix('@').and_then(|rest| rest.split_once(' ')).filter(|(_, typed)| lane_learnable(typed)) {
            match mark {
                "ko" => { learned.lanes.insert(typed.to_string(), super::korean_lane::Lane::Korean); }
                "zh" => { learned.lanes.insert(typed.to_string(), super::korean_lane::Lane::Chinese); }
                "-" => { learned.lanes.remove(typed); }
                _ => {}
            }
        }
    }
    learned
}

fn learned_english(w: &str) -> bool {
    with_learned(|l| l.english.contains(w))
}

fn learned_kana(w: &str) -> bool {
    with_learned(|l| l.kana.contains(w))
}

/// 確定した内容から、利用者が直した語を覚える。`typed` は打った文字の列、`committed` は確定した文字列
pub fn learn_from_commit(typed: &str, committed: &str, explicit_latin: bool) {
    let lines = learning_updates(typed, committed, explicit_latin);
    if !lines.is_empty() { append_learned(&lines); }
}

fn learning_updates(typed: &str, committed: &str, explicit_latin: bool) -> Vec<String> {
    let tokens = segment(typed);
    let lower_commit = committed.to_ascii_lowercase();
    let mut lines = vec![];
    // 英字のまま確定した語: 英単語と判定していなかったのに英字で確定した (F10・候補から英字を選んだ)
    // アクセント付きの文字も語の一部 (España から Espa を切り出さない)。アクセント付きの文字を含む語はもともと英語なので覚えない
    for word in committed.split(|c: char| !c.is_ascii_alphabetic() && !is_accented_latin(c)) {
        if word.chars().any(is_accented_latin) {
            continue;
        }
        let w = word.to_ascii_lowercase();
        if !explicit_latin || !english_learning_eligible(&w) || !typed.to_ascii_lowercase().contains(&w) {
            continue;
        }
        // ローマ字の打ちかけで終わっているだけの語 (syanp = しゃん + p) は覚えない (候補で英字を選んでしまっただけのことが多い)
        if !w.ends_with(|c: char| "aiueo".contains(c)) && reads_as_romaji(&w) {
            continue;
        }
        let detected = automatically_detected_english(&tokens, &w);
        // 英数モードで打った語を、かな入力でも英字のまま確定した → ファイルに書いて次からも英字
        if (!detected || session_english(&w)) && !learned_english(&w) {
            lines.push(format!("?{w}"));
        }
    }
    // 英単語と判定したのにかなで確定した語 (F6・F7・無変換で直した)
    for t in tokens.iter().filter(|t| t.kind == TokenKind::English) {
        let w = t.raw.to_ascii_lowercase();
        if t.raw.chars().any(|c| c.is_ascii_uppercase()) || w.len() < 3 {
            continue;
        }
        // その語だけを打ったときに限る (texi を て+ぃ に直したとき、tex をかなと覚えない)
        if !typed.split(|c: char| !c.is_ascii_alphabetic()).any(|run| run.eq_ignore_ascii_case(&t.raw)) {
            continue;
        }
        if !lower_commit.contains(&w) && !learned_kana(&w) {
            lines.push(format!("-{w}"));
        }
    }
    lines
}

fn automatically_detected_english(tokens: &[Token], word: &str) -> bool {
    let mut span = String::new();
    for token in tokens {
        if token.kind == TokenKind::English && token.raw.chars().all(|c| c.is_ascii_alphabetic()) {
            span += &token.raw.to_ascii_lowercase();
        } else {
            if span == word { return true; }
            span.clear();
        }
    }
    span == word
}

fn is_word_prefix(p: &str) -> bool {
    let sorted = &words().sorted;
    let i = sorted.partition_point(|w| w.as_str() < p);
    sorted.get(i).is_some_and(|w| w.starts_with(p))
}

fn parse_context_words(text: &str) -> HashSet<String> {
    text.lines().map(str::trim).filter(|w| !w.is_empty() && w.len() <= 32
        && w.chars().any(|c| c.is_ascii_alphabetic())
        && w.chars().all(|c| c.is_ascii_alphabetic() || "'-".contains(c)))
        .map(|w| w.to_ascii_lowercase()).collect()
}

/// 2026-10-13: 行頭の / のあと (prefix_direct) で使う。英単語・文脈用の単語表の語の頭か
pub fn english_word_prefix(prefix: &str) -> bool {
    is_word_prefix(prefix) || context_word_prefix(prefix)
}

/// 2026-10-13: ローマ字で日本語として読めるか (末尾の打ちかけは可)
pub fn romaji_readable_prefix(word: &str) -> bool {
    native_romaji_readable(word, true)
}

fn context_word_prefix(prefix: &str) -> bool {
    let sorted = &words().context_sorted;
    let index = sorted.partition_point(|w| w.as_str() < prefix);
    sorted.get(index).is_some_and(|w| w.starts_with(prefix))
}

// ローマ字の音節 (v 行を含む)。l・x で打つ小書き (la・ltu・xa など) はここに入れず、下の SMALL_KANA で扱う
const SYLLABLES: &[&str] = &[
    "a", "i", "u", "e", "o", "ka", "ki", "ku", "ke", "ko", "sa", "si", "su", "se", "so", "ta", "ti", "tu",
    "te", "to", "na", "ni", "nu", "ne", "no", "ha", "hi", "hu", "he", "ho", "ma", "mi", "mu", "me", "mo",
    "ya", "yu", "ye", "yo", "ra", "ri", "ru", "re", "ro", "wa", "wi", "we", "wo", "ga", "gi", "gu", "ge",
    "go", "za", "zi", "zu", "ze", "zo", "da", "di", "du", "de", "do", "ba", "bi", "bu", "be", "bo", "pa",
    "pi", "pu", "pe", "po", "shi", "chi", "tsu", "fu", "ji", "ja", "ju", "jo", "je", "sha", "shu", "sho",
    "she", "cha", "chu", "cho", "che", "kya", "kyu", "kyo", "sya", "syu", "syo", "tya", "tyu", "tyo",
    "cya", "cyu", "cyo", "nya", "nyu", "nyo", "hya", "hyu", "hyo", "mya", "myu", "myo", "rya", "ryu",
    "ryo", "gya", "gyu", "gyo", "zya", "zyu", "zyo", "jya", "jyu", "jyo", "dya", "dyu", "dyo", "bya",
    "byu", "byo", "pya", "pyu", "pyo", "fa", "fi", "fe", "fo", "va", "vi", "vu", "ve", "vo", "tsa", "tsi", "tse", "tso", "thi", "thu",
    "dhi", "dhu", "twu", "dwu", "wha", "whi", "whe", "who", "kwa", "gwa", "nn", "ca", "cu", "co", "ce", "ci", "qa", "qi",
    "qe", "qo", "tye", "zye", "jye", "jya", "jyu", "jyo", "sye", "kye", "gye", "nye", "hye", "bye", "pye", "mye", "rye", "tsa",
];

/// Explicit small-kana commands; ordinary English remains cheaper unless they join a valid kana unit.
const SMALL_KANA: &[&str] = &[
    "xa", "xi", "xu", "xe", "xo", "xya", "xyu", "xyo", "xtu", "xtsu", "xwa", "xka", "xke",
    "la", "li", "lu", "le", "lo", "lya", "lyu", "lyo", "ltu", "ltsu", "lwa", "lka", "lke",
];

/// めったに使わない綴り (てゅ・でぃ・くぁ …)。英単語の一部として読めるときは英語を優先する (github = gi・thu・b)
/// 2026-10-20: c 行 (ca cu co ce ci = か く こ せ し) はここから外し、音ごとの推定 (ADAPTIVE) に任せる。
/// 前は ca cu co が音節の表に無く ce ci もこのコスト 4 で、c を含む英単語 (can・con・cute・taco) が日本語の途中でも勝っていた (cansoku → can + そく)
const RARE: &[&str] = &[
    "thi", "thu", "dhi", "dhu", "twu", "dwu", "wha", "whi", "whe", "who", "kwa", "gwa", "qa", "qi",
    "qe", "qo", "tsa", "tsi", "tse", "tso",
];

// Supported by the converter, but weak Japanese evidence during language detection.
// This is a conservative prior, not a measured population typing frequency.
const UNCOMMON_SMALL_KANA: &[&str] = &[
    "swa", "swi", "swu", "swe", "swo",
    "tha", "the", "tho", "dha", "dhe", "dho",
    "twa", "twi", "twe", "two", "dwa", "dwi", "dwe", "dwo",
    "jyi", "tyi", "cyi", "dyi", "nyi", "hyi", "byi", "pyi", "myi", "ryi",
    "hwa", "hwi", "hwe", "hwo", "fwa", "fwi", "fwu", "fwe", "fwo",
];

/// ヘボン式だけの綴り。訓令式の人 (romaji_style = "kunrei_nn") には英語のしるしになる
const HEPBURN_ONLY: &[&str] = &[
    "shi", "chi", "tsu", "ji", "ja", "ju", "jo", "je", "sha", "shu", "sho", "she", "cha", "chu", "cho", "che",
];

/// 2026-10-20: c 行の綴り (か く こ せ し)。訓令式にもヘボン式にも無いので、訓令式の人には英語のしるし (前と同じ)。
/// ほかの人は音ごとの推定 (ADAPTIVE) で、ふだん c 行を使わない人にだけ英語のしるしになる
const C_ROW: &[&str] = &["ca", "cu", "co", "ce", "ci"];

/// 音ごとの推定 (romaji_style::penalty) で加点する綴り: (音節, 音, 綴り)。英語の判定で、その人がまず使わない綴りを英語のしるしにする
const ADAPTIVE: &[(&str, &str, &str)] = &[
    ("si", "si", "si"), ("shi", "si", "shi"), ("ci", "si", "ci"),
    ("ti", "ti", "ti"), ("chi", "ti", "chi"),
    ("tu", "tu", "tu"), ("tsu", "tu", "tsu"),
    ("zi", "zi", "zi"), ("ji", "zi", "ji"),
    ("hu", "hu", "hu"), ("fu", "hu", "fu"),
    ("sya", "sya", "sy"), ("syu", "sya", "sy"), ("syo", "sya", "sy"),
    ("sha", "sya", "sh"), ("shu", "sya", "sh"), ("sho", "sya", "sh"),
    ("sye", "sye", "sy"), ("she", "sye", "sh"),
    ("tya", "tya", "ty"), ("tyu", "tya", "ty"), ("tyo", "tya", "ty"),
    ("cha", "tya", "ch"), ("chu", "tya", "ch"), ("cho", "tya", "ch"),
    ("cya", "tya", "cy"), ("cyu", "tya", "cy"), ("cyo", "tya", "cy"),
    ("tye", "tye", "ty"), ("che", "tye", "ch"),
    ("zya", "zya", "zy"), ("zyu", "zya", "zy"), ("zyo", "zya", "zy"),
    ("ja", "zya", "j"), ("ju", "zya", "j"), ("jo", "zya", "j"),
    ("jya", "zya", "jy"), ("jyu", "zya", "jy"), ("jyo", "zya", "jy"),
    ("zye", "zye", "zy"), ("je", "zye", "j"), ("jye", "zye", "jy"),
    ("fa", "fa", "f"), ("fi", "fa", "f"), ("fe", "fa", "f"), ("fo", "fa", "f"),
    // 2026-10-20: c 行 (ca = か・cu = く・co = こ・ce = せ。ci は上の si の組)
    ("ca", "ka", "ca"), ("cu", "ku", "cu"), ("co", "ko", "co"), ("ce", "se", "ce"),
    // ん を n 1 つ (+子音) で打つこと
    ("n", "n", "n"),
];

#[derive(Clone, Copy)]
struct Style {
    kunrei_nn: bool,
    /// 音ごとの推定による加点 (ADAPTIVE と同じ並び。コストの 1/100 単位)。None なら加点しない
    adaptive: Option<[u8; ADAPTIVE.len()]>,
}

const STANDARD: Style = Style { kunrei_nn: false, adaptive: None };

impl Style {
    /// 音節 `syl` (n 1 つの ん は "n") をローマ字として読むときに足すコスト (1/100 単位)
    fn penalty(&self, syl: &str) -> i64 {
        match self.adaptive {
            Some(table) => ADAPTIVE.iter().position(|(s, _, _)| *s == syl).map_or(0, |k| table[k] as i64),
            None => 0,
        }
    }
}

/// 今までの回数から加点の表を作る (回数が変わったときだけ計算し直す)
fn adaptive_table(stats: &super::romaji_style::Stats) -> [u8; ADAPTIVE.len()] {
    static CACHE: std::sync::Mutex<Option<(super::romaji_style::Stats, [u8; ADAPTIVE.len()])>> = std::sync::Mutex::new(None);
    let mut guard = CACHE.lock().unwrap_or_else(|e| e.into_inner());
    if let Some((s, table)) = guard.as_ref() {
        if s == stats {
            return *table;
        }
    }
    let mut table = [0u8; ADAPTIVE.len()];
    for (k, (_, group, variant)) in ADAPTIVE.iter().enumerate() {
        table[k] = (super::romaji_style::penalty(stats, group, variant) * 100.0).round() as u8;
    }
    *guard = Some((stats.clone(), table));
    table
}

/// ローマ字の打ち方 (設定 input.romaji_style): "kunrei_nn" / "standard" / "auto" (打った綴りから音ごとに判断、romaji_style.rs) /
/// "auto_binary" (以前の auto。訓令式＋nn かどうかの 2 値)
fn style() -> Style {
    static SETTING: OnceLock<String> = OnceLock::new();
    let setting = SETTING.get_or_init(|| {
        let style = test_env("AZK_ROMAJI_STYLE").unwrap_or_else(|| shared::AppConfig::read_or_default().input.romaji_style);
        crate::debug_log::write(&format!("auto_english: romaji_style={style}"));
        style
    });
    match setting.as_str() {
        "kunrei_nn" => Style { kunrei_nn: true, adaptive: None },
        "auto_binary" => Style { kunrei_nn: super::romaji_style::load().is_kunrei_nn(), adaptive: None },
        "auto" => Style { kunrei_nn: false, adaptive: Some(adaptive_table(&super::romaji_style::load())) },
        _ => STANDARD,
    }
}

/// 読みをローマ字に戻す・ん の 1 回目の n を見せるときの綴り (英語の判定とは別)。auto は音ごとに回数から選ぶ
pub fn spelling() -> super::romaji_style::Spelling {
    let style = style();
    if style.adaptive.is_some() {
        super::romaji_style::spelling(&super::romaji_style::load())
    } else {
        super::romaji_style::Spelling::uniform(style.kunrei_nn)
    }
}

/// 英単語の表記直し (github → GitHub) をするか。設定 input.english_case_fix (初期値はオン)
pub fn case_fix_enabled() -> bool {
    static ENABLED: OnceLock<bool> = OnceLock::new();
    *ENABLED.get_or_init(|| shared::AppConfig::read_or_default().input.english_case_fix)
}

/// 2026-10-31: 決まった表記が全部大文字 (数字を含んでよい) の 2 字以上の略語か (dna = DNA・atp = ATP)。表記直しの表 (english_case.txt) の語だけで、
/// 社名・製品名の表にしか無い名前 (ZENT・TRES・ITER) は除く (zentai = 全体 を [zent] + あい にしていた)
fn caps_abbreviation(word: &str) -> bool {
    !words().brands.contains(word) && canonical_case(word).is_some_and(|form| form.len() >= 2 && form.bytes().any(|b| b.is_ascii_uppercase())
        && form.bytes().all(|b| b.is_ascii_uppercase() || b.is_ascii_digit()))
}

/// 小文字だけで打った英単語の決まった表記 (english_case.txt)。大文字を交ぜて打った語はそのまま
pub fn canonical_case(word: &str) -> Option<&'static str> {
    static TABLE: OnceLock<std::collections::HashMap<String, String>> = OnceLock::new();
    if !word.chars().all(|c| c.is_ascii_lowercase()) {
        return None;
    }
    let table = TABLE.get_or_init(|| {
        let dir = test_env("AZK_WORDS_DIR").map(std::path::PathBuf::from).or_else(dll_dir);
        let read = |name: &str| dir.as_ref().and_then(|d| std::fs::read_to_string(d.join(name)).ok()).unwrap_or_default();
        // 2026-10-24: 社名・製品名の表 (english_brands.txt) の大文字を含む表記 (AQUOS・GitHub) も使う。english_case.txt に同じ語があればそちらが勝つ
        // 2026-11-11: 製品名の表の 1 語の表記 (iTunes・SharePoint) も。社名の表・表記直しの表に同じ語があればそちらが勝つ
        let mut table: std::collections::HashMap<String, String> = parse_case_table(&read("english_products.txt")).into_iter()
            .filter(|(_, form)| form.chars().any(|c| c.is_ascii_uppercase())).collect();
        table.extend(parse_case_table(&read("english_brands.txt")).into_iter()
            .filter(|(_, form)| form.chars().any(|c| c.is_ascii_uppercase())));
        // 2026-11-01: よく打つ分野の略語の表記 (mrna = mRNA・nsaids = NSAIDs)。表記直しの表に同じ語があればそちらが勝つ
        // 2026-11-27: 3 字までの略語 (ES・ER・OS) は入れない。日本語にすき間なくつながるときだけ大文字にする (japanese_context_case)。
        // 前はスペイン語の文の es・打ったとおりの英字の候補まで ES になっていた
        table.extend(domain_abbreviations().iter().filter(|(lower, _)| lower.len() > SHORT_ABBREVIATION_MAX).cloned());
        table.extend(parse_case_table(&read("english_case.txt")));
        table
    });
    table.get(word).map(|s| s.as_str())
}

/// 2026-12-05 (#20): 小文字だけで打った英字の語 typed を shown の形で入れたとき、候補の一覧の 2〜3 番に出す大文字小文字のもう一方の形。
/// 表の表記に直した (shown が typed と違う) なら、英単語の表 (SCOWL) にあるふつうの英単語のときだけ打ったままの小文字の形
/// (社名や製品名だけの語は小文字の形を出さない)。直さなかったなら、和文につながるときだけ直す表の表記 (その表の語を単独で打ったとき)。
/// 大文字を交ぜて打った語・大文字小文字のほかも違う形は返さない
pub fn other_case_form(typed: &str, shown: &str) -> Option<String> {
    other_case_form_with(typed, shown, ordinary_english_word, |w| japanese_context_case(w).map(str::to_string))
}


fn other_case_form_with(typed: &str, shown: &str, ordinary: impl Fn(&str) -> bool, context_form: impl Fn(&str) -> Option<String>) -> Option<String> {
    // 数字のすぐ後ろの語 (5 + 語 が 1 つの英字の並びになった形) は、数字を除いた語の部分で決める
    let digits = typed.bytes().take_while(u8::is_ascii_digit).count();
    let (prefix, typed) = typed.split_at(digits);
    let shown = shown.strip_prefix(prefix)?;
    if typed.is_empty() || !typed.bytes().all(|b| b.is_ascii_lowercase()) || !shown.eq_ignore_ascii_case(typed) { return None; }
    let other = if shown != typed { ordinary(typed).then(|| typed.to_string()) } else { context_form(typed) }?;
    (other != shown && other.eq_ignore_ascii_case(shown)).then(|| format!("{prefix}{other}"))
}

/// 2026-10-20: 普通の英単語と同じ綴りの名前 (english_case.txt の ~ で始まる行: windows・zoom・amazon)。
/// 和文にすき間なくつながっているとき (windowsno・zoomde) だけこの表記にする。英文の中や単独で打ったときは小文字のまま
pub fn japanese_context_case(word: &str) -> Option<&'static str> {
    static TABLE: OnceLock<std::collections::HashMap<String, String>> = OnceLock::new();
    if !word.chars().all(|c| c.is_ascii_lowercase()) {
        return None;
    }
    let table = TABLE.get_or_init(|| {
        let dir = test_env("AZK_WORDS_DIR").map(std::path::PathBuf::from).or_else(dll_dir);
        let text = dir.and_then(|d| std::fs::read_to_string(d.join("english_case.txt")).ok()).unwrap_or_default();
        // 2026-11-27: 2〜3 字の略語 (コードの表と、よく打つ分野の略語の表の 3 字まで) も、日本語にすき間なくつながるときだけ大文字に (OSが・ER に)
        let mut table: std::collections::HashMap<String, String> = SHORT_ABBREVIATIONS.iter().map(|w| (w.to_string(), w.to_ascii_uppercase())).collect();
        table.extend(domain_abbreviations().iter().filter(|(lower, _)| lower.len() <= SHORT_ABBREVIATION_MAX).cloned());
        table.extend(parse_japanese_context_case(&text));
        table
    });
    table.get(word).map(|s| s.as_str())
}

pub(crate) fn parse_japanese_context_case(text: &str) -> std::collections::HashMap<String, String> {
    parse_case_table(&text.lines().filter_map(|l| l.trim().strip_prefix('~')).collect::<Vec<_>>().join("\n"))
}

/// 表の 1 行 = 1 表記。綴りが英字だけのものに限る (打った文字数と変わらないように)
fn parse_case_table(text: &str) -> std::collections::HashMap<String, String> {
    text.lines()
        .map(str::trim)
        .filter(|w| !w.is_empty() && !w.starts_with('#') && w.chars().all(|c| c.is_ascii_alphabetic()))
        .map(|w| (w.to_ascii_lowercase(), w.to_string()))
        .collect()
}

/// 2026-11-05 (仕事 22): / と . の打ち分け (数字・英字の語のすぐ後ろの / を半角のまま・数字のすぐ後ろの拡張子・拡張子の表を広げた分・
/// かなのすぐ後ろの . に続く小文字の拡張子) を使うか。試験のビルドでは AZK_SLASH_DOT=0 で前の形 (測りの比べ用)
pub fn slash_dot_enabled() -> bool {
    static ENABLED: OnceLock<bool> = OnceLock::new();
    *ENABLED.get_or_init(|| test_env("AZK_SLASH_DOT").as_deref() != Some("0"))
}

/// 2026-11-05 (仕事 28 の 1): / キー (input.slash_key) と . キー (input.period_key) の打ち分け。Auto = 22 の自動の打ち分け (初期値)、
/// Japanese = いつも ・ か 。 (22 の前の動き)、Latin = かなの入力中もいつも半角の / か .
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum KeyForm {
    Auto,
    Japanese,
    Latin,
}

thread_local! {
    /// 試験で使う (/ の形, . の形)。None なら設定
    pub(crate) static KEY_FORMS_FOR_TEST: std::cell::Cell<Option<(KeyForm, KeyForm)>> = const { std::cell::Cell::new(None) };
}

fn key_forms() -> (KeyForm, KeyForm) {
    if let Some(forms) = KEY_FORMS_FOR_TEST.get() { return forms; }
    if crate::engine::fixed_test_setting("english") { return (KeyForm::Auto, KeyForm::Auto); }
    static FORMS: OnceLock<(KeyForm, KeyForm)> = OnceLock::new();
    *FORMS.get_or_init(|| {
        let input = shared::AppConfig::read_or_default().input;
        let form = |value: &str, japanese: &str, latin: &str| if value == japanese { KeyForm::Japanese } else if value == latin { KeyForm::Latin } else { KeyForm::Auto };
        (form(&input.slash_key, "dot", "slash"), form(&input.period_key, "kuten", "period"))
    })
}

pub fn slash_key() -> KeyForm { key_forms().0 }
pub fn period_key() -> KeyForm { key_forms().1 }
/// かなの入力中も、いつも半角のまま入れる設定の / か . か
pub fn always_latin_mark(c: char) -> bool {
    (c == '/' && slash_key() == KeyForm::Latin) || (c == '.' && period_key() == KeyForm::Latin)
}
/// / の自動の打ち分け (数字・小文字の英字の語のあとは /) を使うか
pub fn slash_auto() -> bool { slash_dot_enabled() && slash_key() == KeyForm::Auto }
/// . の自動の打ち分け (数字のあとの拡張子・かなのあとの拡張子・拡張子の表を広げた分) を使うか
pub fn period_auto() -> bool { slash_dot_enabled() && period_key() == KeyForm::Auto }

/// 2026-11-05 (仕事 28 の 5): 小文字の英字 1 字＋語の直し (jri-gu → Jリーグ。input.initial_letter_words、初期値オン)
fn initial_letter_words_enabled() -> bool {
    static ENABLED: OnceLock<bool> = OnceLock::new();
    *ENABLED.get_or_init(|| crate::engine::fixed_test_setting("english") || shared::AppConfig::read_or_default().input.initial_letter_words)
}

/// 数字のあとの . , を小数点・桁区切りにするか (設定 input.number_punctuation、初期値はオン)
pub fn number_punctuation() -> bool {
    static ENABLED: OnceLock<bool> = OnceLock::new();
    *ENABLED.get_or_init(|| if crate::engine::fixed_test_setting("english") { true } else { shared::AppConfig::read_or_default().input.number_punctuation })
}

/// 2026-10-28 (試験中): 。、？！ を打ったら、そこまでを変換するか (設定 input.punctuation_convert、初期値オフ)
pub fn punctuation_convert() -> bool {
    static ENABLED: OnceLock<bool> = OnceLock::new();
    *ENABLED.get_or_init(|| !crate::engine::fixed_test_setting("english") && shared::AppConfig::read_or_default().input.punctuation_convert)
}

/// 英語の自動判別が有効か (設定で切れる)
pub fn enabled() -> bool {
    static ENABLED: OnceLock<bool> = OnceLock::new();
    *ENABLED.get_or_init(|| shared::AppConfig::read_or_default().input.auto_english)
}

fn is_vowel(c: u8) -> bool {
    matches!(c, b'a' | b'i' | b'u' | b'e' | b'o')
}

/// 音節の打ちかけ (末尾だけ許す): k, ky, sh, ts など
fn is_syllable_prefix(s: &str) -> bool {
    SYLLABLES.iter().any(|syl| syl.len() > s.len() && syl.starts_with(s))
}

/// 2026-10-23: 変換のローマ字表 (ROMAJI_TABLE) の英字だけの綴りと、その打ちかけ (綴りの頭)。
/// 表に無い語の読めない並びを、変換が実際に読める綴り (l・x の小書き、てゅ・すぁ なども) で確かめるため
fn table_romaji_keys() -> &'static (HashSet<&'static str>, HashSet<&'static str>) {
    static KEYS: OnceLock<(HashSet<&'static str>, HashSet<&'static str>)> = OnceLock::new();
    KEYS.get_or_init(|| {
        let keys: HashSet<&'static str> = super::romaji_table::ROMAJI_TABLE.iter().map(|(keys, _)| *keys)
            .filter(|keys| keys.bytes().all(|b| b.is_ascii_lowercase())).collect();
        let prefixes = keys.iter().flat_map(|keys| (1..keys.len()).map(move |l| &keys[..l])).collect();
        (keys, prefixes)
    })
}

/// 2026-10-24: 表に無い語の規則 (segment_run_raw) を使うか。ベンチで規則の前と比べるため、試験のビルドで AZK_NO_UNKNOWN_RULE を指定したときだけ外す
fn unknown_word_rule() -> bool {
    static OFF: OnceLock<bool> = OnceLock::new();
    !*OFF.get_or_init(|| test_env("AZK_NO_UNKNOWN_RULE").is_some())
}

/// word の p 番目で読み切れる次の位置 (表の綴り・n + 子音 の ん・同じ子音の重ね と tch の っ)
fn table_romaji_steps(word: &[u8], p: usize) -> impl Iterator<Item = usize> + '_ {
    let (keys, _) = table_romaji_keys();
    let n = word.len();
    let spelled = (1..=4).filter(move |&l| p + l <= n && std::str::from_utf8(&word[p..p + l]).is_ok_and(|s| keys.contains(s))).map(move |l| p + l);
    let c = word[p];
    let d = word.get(p + 1).copied();
    let moraic = (c == b'n' && d.map_or(true, |d| !is_vowel(d) && d != b'y'))
        || d.is_some_and(|d| (c == d && !is_vowel(c) && c != b'n') || (c == b't' && d == b'c'));
    spelled.chain(moraic.then_some(p + 1))
}

/// word の各位置から終わりまでを変換のローマ字表で読み切れるか (pending なら終わりの打ちかけも読めるうちに数える)。
/// ここで読み切れる位置は、頭の 7 字を table_romaji_head で読んでも必ず読み切れる (表の綴りの途中で切れても打ちかけとして読める)
fn table_romaji_suffixes(word: &str, pending: bool) -> Vec<bool> {
    let (_, prefixes) = table_romaji_keys();
    let b = word.as_bytes();
    let mut readable = vec![false; b.len() + 1];
    readable[b.len()] = true;
    for p in (0..b.len()).rev() {
        readable[p] = (pending && b.len() - p < 4 && std::str::from_utf8(&b[p..]).is_ok_and(|s| prefixes.contains(s)))
            || table_romaji_steps(b, p).any(|next| readable[next]);
    }
    readable
}

/// word の頭を変換のローマ字表で読んだときの (読めなくなる手前までの長さ, そこまでで読み切れたいちばん長い長さ)。
/// pending_at_end なら word の終わりの打ちかけ (dy) も読めるうちに数える。word 全体が読めれば 1 つ目は word の長さ
fn table_romaji_head(word: &str, pending_at_end: bool) -> (usize, usize) {
    let (_, prefixes) = table_romaji_keys();
    let b = word.as_bytes();
    let mut reach = vec![false; b.len() + 1];
    reach[0] = true;
    let (mut readable, mut complete) = (0, 0);
    for p in 0..=b.len() {
        if !reach[p] { continue; }
        complete = p;
        readable = readable.max(p);
        // 打ちかけ (綴りの頭) は、後ろに字が続くか、終わりの打ちかけを許すときだけ読めるうちに数える
        let mut q = p + 1;
        while q <= b.len() && std::str::from_utf8(&b[p..q]).is_ok_and(|s| prefixes.contains(s)) && (q < b.len() || pending_at_end) {
            readable = readable.max(q);
            q += 1;
        }
        if p < b.len() {
            for next in table_romaji_steps(b, p) { reach[next] = true; }
        }
    }
    (readable, complete)
}

/// 2026-10-25: 同じ子音の重ねで始まり、続きがローマ字として読める打ちかけ (tte = って・sso = っそ)。英字の連続の頭の重ねは促音にしない
/// (ffmpeg の ff) ので、読めない字が残る日本語の読みより英単語の頭 (社名・製品名の表の TTEdit) が勝っていた。会話の文は って・っす から
/// 始まることがあるので、打ちかけを英単語の頭とはみなさない (打ち終えた語 ttedit は英字のまま)
fn leading_sokuon_kana(w: &str) -> bool {
    let b = w.as_bytes();
    b.len() >= 3 && b[0] == b[1] && !is_vowel(b[0]) && b[0] != b'n' && native_romaji_readable(&w[1..], true)
}

/// 2026-10-15: 同じ母音を小さい文字で伸ばす形 (ma + la = まぁ・e + xe = えぇ・so + lo = そぉ)。打った人は小さい文字を明示しているので、
/// てぃ・ふぁ のようにくっつく形と同じく守る (exe・ele で えぇ と打つ人がいる。mala・sala・ele は英単語の表に無いのに英語にされていた)
fn prolongs_vowel(previous_keys: &str, small_keys: &str) -> bool {
    matches!(small_keys, "xa" | "xi" | "xu" | "xe" | "xo" | "la" | "li" | "lu" | "le" | "lo")
        && previous_keys.len() >= 1 && previous_keys.as_bytes()[previous_keys.len() - 1] == small_keys.as_bytes()[1]
}

fn small_kana_boundaries(run: &str) -> (Vec<bool>, Vec<bool>) {
    small_kana_boundaries_with(run, true)
}

/// combined = false のときは、同じ母音を伸ばす形 (まぁ) だけを見る
fn small_kana_boundaries_with(run: &str, combined: bool) -> (Vec<bool>, Vec<bool>) {
    let mut joined = vec![false; run.len() + 1];
    let mut protected = joined.clone();
    if !run.is_ascii() { return (joined, protected); }
    static KANA: OnceLock<HashSet<&'static str>> = OnceLock::new();
    let kana = KANA.get_or_init(|| super::romaji_table::ROMAJI_TABLE.iter().map(|(_, kana)| *kana).collect());
    // 2026-11-03: できる形がまれな組 (UNCOMMON_SMALL_KANA の かな。to + li = とぃ・do + le = どぇ・su + la = すぁ) は、l・x で明示した小書きでも
    // くっつく形 (joined。小書きの費用が 0) にしない (atolinede が a|to|li|ne|de = あとぃねで になり、守った位置から始まる英単語の line が費用で負けていた)。
    // 小書きをまたぐ語 (社名の表の Atol) を止める守り (protected) はそのまま。てぃ・でぃ・ふぁ のようによく使う形 (teli・delisupurei) と、
    // 同じ母音を伸ばす形 (tolo = とぉ) は今までどおり
    // かなを作る綴りが全部まれなものだけ (ふぁ・ふぃ は hwa・fwi のほかに fa・fi でも打つので、まれではない)
    static UNCOMMON: OnceLock<HashSet<&'static str>> = OnceLock::new();
    let uncommon = UNCOMMON.get_or_init(|| {
        let table = super::romaji_table::ROMAJI_TABLE;
        table.iter().filter(|(input, _)| UNCOMMON_SMALL_KANA.contains(input)).map(|(_, kana)| *kana)
            .filter(|kana| table.iter().all(|(input, other)| other != kana || UNCOMMON_SMALL_KANA.contains(input))).collect()
    });
    let mut previous = String::new();
    let mut previous_keys = String::new();
    let mut previous_lowercase = false;
    let mut offset = 0;
    for unit in super::romaji_style::simulate(run) {
        if !unit.pending && SMALL_KANA.contains(&unit.keys.as_str())
            && previous_lowercase && run[offset..offset + unit.keys.len()].bytes().all(|byte| byte.is_ascii_lowercase())
            && !previous.is_empty()
            && ((combined && kana.contains((previous.clone() + &unit.kana).as_str())) || prolongs_vowel(&previous_keys, &unit.keys)) {
            joined[offset] = !uncommon.contains((previous.clone() + &unit.kana).as_str()) || prolongs_vowel(&previous_keys, &unit.keys);
            // Keep the base kana attached too: node + xi must not steal no + de + xi.
            for boundary in offset..offset + unit.keys.len() { protected[boundary] = true; }
        }
        previous_lowercase = run[offset..offset + unit.keys.len()].bytes().all(|byte| byte.is_ascii_lowercase());
        offset += unit.keys.len();
        previous_keys = if unit.pending { String::new() } else { unit.keys.clone() };
        previous = if unit.pending { String::new() } else { unit.kana };
    }
    (joined, protected)
}

/// 2026-12-21: l・x で打った小さい字 (ゃゅょ・ぁぃぅぇぉ・ゎ・ヵヶ) のうち、すぐ前のかなとくっつく形にならないもの (te + xyo = てょ・de + lyo = でょ・
/// bo + xyo = ぼょ) の、l・x のすぐ後ろの位置。x・l で終わる英字の語のすぐ後ろに や行・母音で始まる読みを続けて打った並び (tex + yori・model + yori) は、
/// 語の終わりの x・l と続きの頭が小さい字の綴りに読めて、全体がかなになっていた (てょり・もでょり)。
/// 拗音や外来語の音としてくっつく形 (ki + xyo = きょ・te + xi = てぃ・fu + xa = ふぁ)、同じ母音を伸ばす形 (ma + xa = まぁ)、っ (xtu・ltu) は入れない
/// (小さい字を打つふつうの打ち方は今までどおり)。まれな綴りでしか作れない形 (てょ・でょ・すぁ …) はくっつく形に数えない
fn stray_small_kana_ends(run: &str) -> Vec<bool> {
    let mut ends = vec![false; run.len() + 1];
    if !run.is_ascii() { return ends; }
    static KANA: OnceLock<HashSet<&'static str>> = OnceLock::new();
    let kana = KANA.get_or_init(|| {
        let table = super::romaji_table::ROMAJI_TABLE;
        table.iter().map(|(_, kana)| *kana)
            .filter(|kana| table.iter().any(|(input, other)| other == kana && !UNCOMMON_SMALL_KANA.contains(input))).collect()
    });
    let mut previous = String::new();
    let mut previous_keys = String::new();
    let mut offset = 0;
    for unit in super::romaji_style::simulate(run) {
        let keys = unit.keys.as_str();
        if !unit.pending && SMALL_KANA.contains(&keys) && !keys.ends_with("tu") && !keys.ends_with("tsu")
            && run[offset..offset + keys.len()].bytes().all(|byte| byte.is_ascii_lowercase())
            && !kana.contains((previous.clone() + &unit.kana).as_str()) && !prolongs_vowel(&previous_keys, keys) {
            ends[offset + 1] = true;
        }
        offset += unit.keys.len();
        previous_keys = if unit.pending { String::new() } else { unit.keys.clone() };
        previous = if unit.pending { String::new() } else { unit.kana };
    }
    ends
}

/// 2026-11-03 (仕事 11): 英字の語のすぐ後ろ (空白なし) に来る読みの頭 (2 音・3 音) の、日本語の Wikipedia での回数 (after_latin.txt。tools/after_latin)。
/// 和文の中の英単語のすぐ後ろには、助詞 (で・の・を)・する (して・した)・接尾語 (版・系) の音が来る。来にくい並び (powers + たげ・powers + たちお) は、
/// 英単語 + 英単語 (power + stage) を英単語 1 つ + 読めるローマ字に割った形のことが多い (split_rare_after_english)
/// 4 回以上の並びだけを、かなの順に並べた表 (無い並びは 0 回)
const AFTER_LATIN: &str = include_str!("after_latin.txt");

/// 2026-12-12 (案 C の段 2: 錨の種類を広げる): 区切りの錨にする 2 音以上の助詞のローマ字 (particle_anchors.txt。主辞書の品詞が 格助詞・係助詞・
/// 副助詞・並立助詞の、表記が読みと同じひらがなの語から tools/anchors/make_particle_anchors.py で作る。ほど・くらい・ばかり・しか・こそ …)
const PARTICLE_ANCHORS: &str = include_str!("particle_anchors.txt");

fn particle_anchor_forms() -> &'static HashSet<&'static str> {
    static SET: OnceLock<HashSet<&'static str>> = OnceLock::new();
    SET.get_or_init(|| PARTICLE_ANCHORS.lines().map(str::trim).filter(|l| !l.is_empty() && !l.starts_with('#')).collect())
}

/// っ で始まる助詞の打ち方 (って = tte・っちゅう = cchuu)。前の音にくっつく形なので、表に無い語の切れ目には使わない
fn sokuon_particle(p: &str) -> bool {
    let b = p.as_bytes();
    b.len() >= 2 && b[0] == b[1] && !is_vowel(b[0]) && b[0] != b'n'
}

/// s の頭が錨の表の助詞 (2 音以上、っ で始まる物を除く) か。表に無い語の決まりの切れ目に使う
fn starts_with_particle_anchor(s: &str) -> bool {
    particle_anchor_forms().iter().any(|p| !sokuon_particle(p) && s.starts_with(p))
}

/// 2026-12-12: 試験のビルドで前の形と同じ exe で比べるための口 (0 で前の形)。
/// AZK_ANCHOR_PARTICLES: 表に無い語の決まりが錨の表の助詞を越えない (案 C の段 2)、AZK_PARTICLE_JOIN: 読める英単語 + 読めない英単語 を助詞のすぐ後ろでもつなぐ、
/// AZK_HEAD_WORD: 並びの頭の表の語 + 強い助詞 + 読めるかな を英字にする
fn anchor_particles_on() -> bool {
    static ON: OnceLock<bool> = OnceLock::new();
    *ON.get_or_init(|| test_env("AZK_ANCHOR_PARTICLES").as_deref() != Some("0"))
}

fn particle_join_on() -> bool {
    static ON: OnceLock<bool> = OnceLock::new();
    *ON.get_or_init(|| test_env("AZK_PARTICLE_JOIN").as_deref() != Some("0"))
}

fn head_word_on() -> bool {
    static ON: OnceLock<bool> = OnceLock::new();
    *ON.get_or_init(|| test_env("AZK_HEAD_WORD").as_deref() != Some("0"))
}

/// 2026-12-12 (u1212 の型 (1)): 並びの頭の表の語 lower[..j] (英単語・社名の表、3 字以上、小文字か表記直しの表どおりに打った) のすぐ後ろが強い助詞 +
/// 次の決め所まで 2 音以上の読めるかな (か、表の英単語) で、頭のローマ字の読みが日本語のよく使う語 (主辞書の値が COMMON_READING_LINE 以上) でないなら真。
/// 語の終わりの字と助詞で 1 音になる形 (s + ha = しゃ) では、ローマ字として全部読めるので、英単語の点が かな の点 0 に勝てなかった。
/// 見る読みは、助詞までの読み (しゃ を含む形)。読めない語の読める頭 (ios の いお) は見ない (語の途中で切った音で、語の読みではない)。
/// local は local_romaji_suffixes(lower, false)
fn head_word_before_particle(run: &str, lower: &str, j: usize, local: &[bool]) -> bool {
    head_word_before_particle_with(run, lower, j, local, |w| canonical_case(w).is_some() || words().brands.contains(w),
        |w| common_japanese_romaji(w, COMMON_READING_LINE))
}

/// head_word_before_particle の中身。is_named は大文字の形を持つ語 (表記直しの表・社名・製品名の表) か、common は読みが日本語のよく使う語か
fn head_word_before_particle_with(run: &str, lower: &str, j: usize, local: &[bool], is_named: impl Fn(&str) -> bool, common: impl Fn(&str) -> bool) -> bool {
    let n = lower.len();
    if !head_word_on() || j < 3 || j >= n || !lower.is_char_boundary(j) { return false; }
    let w = &lower[..j];
    let typed = &run[..j];
    if !(typed.bytes().all(|b| b.is_ascii_lowercase()) || canonical_case(w) == Some(typed)) { return false; }
    // 2026-12-12: 大文字の形を持つ語で、語だけではローマ字として読めず、語の終わりの字と助詞で 1 音になる (s + ha = しゃ) 形だけ。
    // ローマ字で読める英単語 (game・time) は前のまま (英字にしたい人は頭を大文字で打つ)。表の英単語を広く当てると、日本語の文 131 行・英語の句 150 行を悪くした
    if !is_word(w) || learned_kana(w) || !is_named(w) || native_romaji_readable(w, false) { return false; }
    let Some(p) = STRONG_BOUNDARY.iter().find(|p| lower[j..].starts_with(**p)) else { return false };
    let after = j + p.len();
    if !native_romaji_readable(&lower[..after], false) { return false; }
    // 助詞のあとは、次の決め所まで 2 音以上の読めるかな か、表の英単語 (3 字以上。英単語 + 助詞 + 英単語 の文)
    let next_word = || ((after + 3)..=n.min(after + 30)).any(|q| lower.is_char_boundary(q) && is_word(&lower[after..q]));
    if !(after < n && ((local[after] && kana_morae(lower, after, 2).len() >= 2) || next_word())) { return false; }
    // 1 音になった所から始まる日本語のよく使う語 (2 音以上: しゃしん) があるなら当てない (その + しゃしん を 社名の表の sonos + は に割っていた)。
    // 語の終わりの字から始まる (s + ha の しゃ) か、っ のあとの助詞から始まる (t + to の っ + と) かの両方を見る
    if [j - 1, j].iter().any(|&b0| ((b0 + 2)..=n.min(b0 + 12)).any(|e| lower.is_char_boundary(e) && native_romaji_readable(&lower[b0..e], false)
        && kana_morae(&lower[b0..e], 0, 5).len() >= 2 && common(&lower[b0..e]))) { return false; }
    !common(&lower[..after])
}

/// かなの順に並べた「かな<TAB>回数」の行 (頭の # の行は飛ばす) から、key の回数を引く。表を読み込んで持たず、組み込んだ文字のまま二分探索する
/// (IME 本体はどのアプリにも読み込まれるので、表 (約 1MB) をアプリごとのメモリに広げない。引くときに触る数ページだけが読み込まれ、アプリどうしで共有される)
pub(crate) fn sorted_table_count(table: &'static str, key: &str) -> u32 {
    let mut start_of_body = 0;
    while table[start_of_body..].starts_with('#') {
        match table[start_of_body..].find('\n') { Some(p) => start_of_body += p + 1, None => return 0 }
    }
    let body = &table[start_of_body..];
    let b = body.as_bytes();
    let (mut lo, mut hi) = (0usize, b.len());
    while lo < hi {
        let mid = (lo + hi) / 2;
        let start = b[..mid].iter().rposition(|&c| c == b'\n').map_or(0, |p| p + 1).max(lo);
        let end = b[start..].iter().position(|&c| c == b'\n').map_or(b.len(), |p| start + p);
        let line = &body[start..end];
        let (k, n) = line.split_once('\t').unwrap_or((line, ""));
        match k.cmp(key) {
            std::cmp::Ordering::Equal => return n.trim().parse().unwrap_or(0),
            std::cmp::Ordering::Less => lo = end + 1,
            std::cmp::Ordering::Greater => hi = start,
        }
    }
    0
}

/// 2026-12-11: 主辞書 (azooKey の辞書) の読み (ひらがな) ごとの、その読みの語の値のいちばん高いもの (japanese_reading_values.txt。
/// 読みが 4 音まで・値 -9.0 以上の読みだけ。表記は含まない。tools/japanese_readings/make_reading_values.py)。
/// 値は -100 を掛けた整数で書いてあり (それ -3.83 → 383)、sorted_table_count で引く (表に無い読みは 0)
const READING_VALUES: &str = include_str!("japanese_reading_values.txt");

/// 日本語としてよく使う語とみる、主辞書の値の線 (この値以上。表に入れる線と同じ)。それ -3.8・あれ -2.4・まで -2.3・きて -7.9 は線の上、
/// 表の英単語でもある ほめ (home) -7.9・まけ (make) -7.7 も線の上。なめ (name) -9.1・ちめ (time) -13.5 は線の下
const COMMON_READING_LINE: f32 = -9.0;

/// ローマ字の並び word (小文字) の かな (重ねた子音は っ、n + 子音 と終わりの n は ん)。読めない所があれば None
fn romaji_reading(word: &str) -> Option<String> {
    let table = romaji_kana_table();
    let b = word.as_bytes();
    let mut out = String::new();
    let mut i = 0;
    while i < b.len() {
        let c = b[i];
        if !c.is_ascii_lowercase() { return None; }
        if i + 1 < b.len() && b[i + 1] == c && !is_vowel(c) && c != b'n' {
            out.push('っ');
            i += 1;
            continue;
        }
        if c == b'n' && (i + 1 == b.len() || (!is_vowel(b[i + 1]) && b[i + 1] != b'y' && b[i + 1] != b'n')) {
            out.push('ん');
            i += 1;
            continue;
        }
        let (len, kana) = (1..=(b.len() - i).min(4)).rev().find_map(|l| word.get(i..i + l).and_then(|k| table.get(k)).map(|kana| (l, *kana)))?;
        out.push_str(kana);
        i += len;
    }
    Some(out)
}

/// ローマ字の並び word (小文字) の読みが、日本語としてよく使う語か (主辞書のその読みの値が line 以上)
fn common_japanese_romaji(word: &str, line: f32) -> bool {
    if head_common_off() { return false; }
    romaji_reading(word).map(|kana| sorted_table_count(READING_VALUES, &kana)).is_some_and(|n| n > 0 && n as f32 <= -line * 100.0)
}

/// 試験のビルドでは AZK_HEAD_COMMON=off で、日本語としてよく使う語かを見ない (2026-12-11 の線の前と、同じ exe で比べるため)
fn head_common_off() -> bool {
    static OFF: OnceLock<bool> = OnceLock::new();
    *OFF.get_or_init(|| test_env("AZK_HEAD_COMMON").as_deref() == Some("off"))
}

/// 2026-12-11 (a/kanasplit): かなの語の途中から始まる表の英単語が、かなの語と後ろの略語を割る形の直し。試験のビルドでは AZK_KANA_SPLIT=0 で前の形に戻す
/// (同じ exe で前と後を比べるため)
fn kana_split_fix() -> bool {
    static ON: OnceLock<bool> = OnceLock::new();
    *ON.get_or_init(|| test_env("AZK_KANA_SPLIT").as_deref() != Some("0"))
}

/// 2026-12-11 (a/kanasplit): かなの語の途中から始まる英単語にかける上乗せ (1/100 単位)。表の英単語の点 100 に足して、短い略語の点 150 より 1 だけ高くする
const KANA_SWALLOW_PENALTY: i64 = 51;

/// 2026-12-11 (a/kanasplit): lower[a..e] が、かなの途中 (助詞でない 子音 + 母音 の音のすぐ後ろ、または 母音の後ろの ん (n・nn) のすぐ後ろ) から始まり、
/// 終わりの 1 字の手前までをふつうの音節で 1 音以上読めて、終わりの 1 字だけが読めない (そこから音節が始まらず、っ・ん でもない) 形か
/// (2026-12-12: 2 音以上から 1 音以上に。2 字の英単語 (u + p) が そう の う を巻き込む形も同じ)。
/// 形だけの見分けで、かなの語の頭かどうかまでは見ない (imade + bug のような所にも当たる)。使う所では、終わりの字から始まる略語が
/// 助詞 + 読めるかな と続いて実際に競るときだけ使う
fn kana_swallowing_word(lower: &str, a: usize, e: usize) -> bool {
    let b = lower.as_bytes();
    let n = b.len();
    if a < 2 || e >= n || e < a + 2 || !lower.is_char_boundary(a) || !lower.is_char_boundary(e) { return false; }
    let left = &lower[..a];
    let after_mora = if is_vowel(b[a - 1]) {
        SYLLABLES.iter().filter(|syl| syl.len() >= 2 && left.ends_with(**syl)).max_by_key(|syl| syl.len())
            .is_some_and(|syl| !SHORT_TERM_BOUNDARY.contains(syl))
    } else if b[a - 1] == b'n' && b[a - 2] == b'n' {
        a >= 3 && is_vowel(b[a - 3])
    } else {
        b[a - 1] == b'n' && is_vowel(b[a - 2]) && !is_vowel(b[a]) && b[a] != b'y'
    };
    if !after_mora { return false; }
    let body = &lower[a..e - 1];
    let last = b[e - 1];
    native_romaji_readable(body, false) && !kana_morae(body, 0, 1).is_empty()
        && !is_vowel(last) && last != b'n' && b[e] != last && !(last == b't' && b[e] == b'c')
        && !SYLLABLES.iter().any(|syl| lower[e - 1..].starts_with(syl))
}

/// 2026-12-11 (a/kanasplit): i のすぐ前の母音だけの音が、かなの語 (子音 + 母音 の音 + その母音。そう・けい) の終わりか。
/// 「前が 1 字だけの母音」(a + ml・i + ms) は、母音が略語と 1 語になりうる所。かなの語の終わりの母音は略語と 1 語にならない
/// (その母音 + 略語 が表の英単語・覚えた英字の語・略語なら除く。文脈用の表と英語以外の単語表 (どちらにも upc がある) は見ない)。母音の前の音が助詞 (は・の・か・が・に …) なら、母音は助詞のあとの語の頭 (これは + い + …) なので除く
fn vowel_ends_kana_word(lower: &str, i: usize, j: usize) -> bool {
    let b = lower.as_bytes();
    kana_split_fix() && i >= 3 && is_vowel(b[i - 1]) && is_vowel(b[i - 2]) && !is_vowel(b[i - 3])
        && SYLLABLES.iter().filter(|syl| syl.len() >= 2 && lower[..i - 1].ends_with(**syl)).max_by_key(|syl| syl.len())
            .is_some_and(|syl| !SHORT_TERM_BOUNDARY.contains(syl) && *syl != "ka")
        && { let joined = &lower[i - 1..j]; !(words().set.contains(joined) || learned_english(joined) || session_english(joined)) && !short_abbreviation(joined) }
}

/// 打った字の i から、かな の音を limit 個まで (重ねた子音は っ、n + 子音 は ん、小書きは前の音に付ける)。読めない所と末尾の n 1 つ (打ちかけ) で止まる
fn romaji_kana_table() -> &'static HashMap<&'static str, &'static str> {
    static TABLE: OnceLock<HashMap<&'static str, &'static str>> = OnceLock::new();
    TABLE.get_or_init(|| super::romaji_table::ROMAJI_TABLE.iter().copied().collect())
}

fn kana_morae(lower: &str, i: usize, limit: usize) -> Vec<String> {
    kana_morae_ends(lower, i, limit).into_iter().map(|(kana, _)| kana).collect()
}

/// kana_morae と同じ音に、打った字の中での終わりの位置を付けたもの
fn kana_morae_ends(lower: &str, mut i: usize, limit: usize) -> Vec<(String, usize)> {
    let table = romaji_kana_table();
    let b = lower.as_bytes();
    let mut out: Vec<(String, usize)> = vec![];
    while i < b.len() && out.len() <= limit {
        let c = b[i];
        if i + 1 < b.len() && b[i + 1] == c && c.is_ascii_lowercase() && !is_vowel(c) && c != b'n' {
            i += 1;
            out.push(("っ".into(), i));
            continue;
        }
        if c == b'n' && i + 1 < b.len() && b[i + 1].is_ascii_lowercase() && !is_vowel(b[i + 1]) && b[i + 1] != b'y' && b[i + 1] != b'n' {
            i += 1;
            out.push(("ん".into(), i));
            continue;
        }
        let Some((len, kana)) = (1..=(b.len() - i).min(4)).rev().find_map(|l| lower.get(i..i + l).and_then(|k| table.get(k)).map(|kana| (l, *kana))) else { break };
        if len == 1 && c == b'n' { break; }
        i += len;
        match out.last_mut() {
            Some(last) if kana.chars().all(|ch| "ぁぃぅぇぉゃゅょゎ".contains(ch)) => { last.0.push_str(kana); last.1 = i; }
            _ => out.push((kana.to_string(), i)),
        }
    }
    out.truncate(limit);
    out
}

/// 来にくい並びの線 (英字の語のすぐ後ろの 2 音・3 音の回数がこの数以下) と、日本語の語の頭としてよく出る 3 音の線 (この数を超えたら分けない)。
/// 試験のビルドでは AZK_AFTER_LATIN_SPLIT=2 音の線,3 音の線,語の頭の線 で替えられる (0 で切る)
const AFTER_LATIN_FLOORS: (u32, u32, u32) = (3, 3, 40);

fn after_latin_floors() -> Option<(u32, u32, u32)> {
    static FLOORS: OnceLock<Option<(u32, u32, u32)>> = OnceLock::new();
    *FLOORS.get_or_init(|| match test_env("AZK_AFTER_LATIN_SPLIT") {
        None => Some(AFTER_LATIN_FLOORS),
        Some(text) => {
            let v: Vec<u32> = text.split(',').filter_map(|s| s.trim().parse().ok()).collect();
            let d = AFTER_LATIN_FLOORS;
            if v.first() == Some(&0) { None } else { Some((v.first().copied().unwrap_or(d.0), v.get(1).copied().unwrap_or(d.1), v.get(2).copied().unwrap_or(d.2))) }
        }
    })
}

/// 2026-11-04 (仕事 11): 日本語の文の語の頭 (形態素の頭から 3 音) の回数 (japanese_heads.txt。日本語の Wikipedia の 3 万記事、41 回以上の並びだけ。
/// tools/after_latin/count_word_heads.py)。英字の語のすぐ後ろには来にくくても、語の頭としてよく出る並び (きてか 44・みてか 71・だれか 341・なって・しての) は、
/// 英単語のあとに助詞なしで続けた和文 (patch 来てから・highlight だれか) なので、英単語 2 つに分けない
fn japanese_head_count(key: &str) -> u32 {
    sorted_table_count(include_str!("japanese_heads.txt"), key)
}

/// i から始まるローマ字の読みの頭 (2 音・3 音) が、英字の語のすぐ後ろに来にくい並びか (日本語の Wikipedia での回数が線以下)。2 音そろわない (打ちかけ・読めない) ときは偽
fn rare_after_latin(lower: &str, i: usize, floors: (u32, u32, u32)) -> bool {
    let morae = kana_morae(lower, i, 3);
    if morae.len() < 2 { return false; }
    let count = |key: &str| sorted_table_count(AFTER_LATIN, key);
    count(morae[..2].concat().as_str()) <= floors.0 || (morae.len() == 3 && count(morae.concat().as_str()) <= floors.1)
}

/// 2026-12-18 (英字の読み直しの後ろ向き): 打ち終えの入力の終わりを助詞の前と同じに見るときの、1 音の助詞のかな
const END_AS_PARTICLE_KANA: &[&str] = &["を", "が", "の", "に", "で", "は", "も", "と"];

/// 2026-12-18 (英字の読み直しの後ろ向き): i から並びの終わりまでがちょうど 2 音で、その 2 音 + 1 音の助詞 (END_AS_PARTICLE_KANA) のどの 3 音も、
/// 英字の語のすぐ後ろに来にくく (線以下)、語の頭としてよく出る並びでもないなら真。助詞が続けば 3 音で来にくいと分かる並び (英単語 + ほめを) が、
/// 助詞の無い終わり (英単語 + ほめ) では 2 音しかなく、来にくいか決まらなかった。終わりによく来る語 (だめ・みて・それ・あれ) は、
/// どれかの助詞との 3 音がよく出るので当たらない
fn rare_before_end(lower: &str, i: usize, floors: (u32, u32, u32)) -> bool {
    let morae = kana_morae(lower, i, 3);
    if morae.len() != 2 { return false; }
    let reading = morae.concat();
    if romaji_reading(&lower[i..]).as_deref() != Some(reading.as_str()) { return false; }
    END_AS_PARTICLE_KANA.iter().all(|p| {
        let key = format!("{reading}{p}");
        sorted_table_count(AFTER_LATIN, &key) <= floors.1 && japanese_head_count(&key) <= floors.2
    })
}

/// 2026-12-18: 英字の読み直し (後ろ向き・前向き)。試験のビルドでは AZK_REREAD=0 で両方、AZK_REREAD_BWD=0・AZK_REREAD_FWD=0 で片方だけ当てない
fn reread_flag(name: &str) -> bool {
    test_env("AZK_REREAD").as_deref() != Some("0") && test_env(name).as_deref() != Some("0")
}

fn reread_backward() -> bool {
    static ON: OnceLock<bool> = OnceLock::new();
    *ON.get_or_init(|| reread_flag("AZK_REREAD_BWD"))
}

fn reread_forward() -> bool {
    static ON: OnceLock<bool> = OnceLock::new();
    *ON.get_or_init(|| reread_flag("AZK_REREAD_FWD"))
}

/// 2026-12-18 (英字の読み直しの後ろ向き): 打ち終えの終わりまでを英単語 2 つに分けるときに、後ろの語 (打ったかなから作る語) に求める出やすさの線。
/// 英語の次の語の表 (next_en.hwn) の 1 語の点 (-ln P × 1000) がこの値以下の語だけ。英語の FineWeb の 5.2 億語の中で 3 万回ほど出る語の点の中ほど。
/// 日本語の語の途中で入力を終えた形 (英単語 + めて・ばれ・すの) を、めったに使わない英単語 (mete・bare・suno) に分けない
const REREAD_END_WORD_LINE: u32 = 9920;

/// 2026-12-18: w (小文字) が英語の次の語の表にあり、1 語の点が REREAD_END_WORD_LINE 以下か。表が無ければ偽 (分けない)
fn reread_common_word(w: &str) -> bool {
    let Some(table) = super::next_word::spell_tables().iter().find(|t| t.spell_language() == "en") else { return false };
    table.spell_find(w).is_some_and(|id| table.spell_uni(id) <= REREAD_END_WORD_LINE)
}

/// 2026-12-04 (a/anchor の段 3): 日本語の文の中に英字のまま出てくる語の回数 (latin_ja_counts.txt。小文字にまとめた語<TAB>回数、語の順。tools/latin_ja)。
/// 表の英単語と、その 1 字短い形がどちらも表の英単語になる組の語だけを入れる (extension_score で比べる分)。
/// ほかに入れる語は tools/latin_ja/make_table.py の頭。語の後ろに + の付いた行 (campus+) は、終わりが s の語のうちほかの決まりで入らない物で、
/// settle_vowel_boundary の s + は の所だけで使う
const LATIN_JA: &str = include_str!("latin_ja_counts.txt");

/// 2026-12-29: 英単語の表に無いが、日本語の文の中に英字のままよく書かれる語 (babymetal) と回数。語の後ろで切ってよいかを見る所 (settle_vowel_boundary) だけで使う。
/// 表の語にはしないので、大小を直す・綴りを直す・空白を入れる判断には効かない
const JA_LATIN_WORDS: &str = include_str!("ja_latin_words.txt");

/// 2026-12-26: 文脈用の表の語が、日本語の文の中に英字のままよく書かれる語か (LATIN_JA の回数)。
/// 短い語ほど、かな 1 音と打ち損ねた子音の並びに当たりやすいので、線を高くする
fn written_in_japanese(w: &str) -> bool {
    sorted_table_count(LATIN_JA, w) >= match w.len() { 0..=3 => 200, 4 => 100, _ => 10 }
}

/// 2026-12-26: 並びの頭か助詞の後ろから始まり end で終わる、least〜4 音の日本語のよく使う読みがあるか
fn kana_word_ends(lower: &str, end: usize, least: usize) -> bool {
    (end.saturating_sub(10)..end).any(|a| lower.is_char_boundary(a) && (a == 0 || SHORT_TERM_BOUNDARY.iter().any(|p| lower[..a].ends_with(p)))
        && native_romaji_readable(&lower[a..end], false) && (least..=4).contains(&kana_morae(&lower[a..end], 0, 5).len())
        && common_japanese_romaji(&lower[a..end], COMMON_READING_LINE))
}

/// 2026-12-26: v の い が、い形容詞の終わり (しい・たかい・はやい) になりうるか。し のすぐ後ろか、3〜4 音のよく使う読みの終わりのとき
fn adjective_tail(lower: &str, v: usize) -> bool {
    let b = lower.as_bytes();
    if v < 3 || b[v] != b'i' || !is_vowel(b[v - 1]) || is_vowel(b[v - 2]) { return false; }
    ["si", "shi"].iter().any(|syl| lower[..v].ends_with(syl)) || kana_word_ends(lower, v + 1, 3)
}

/// 2026-12-26: かなの語の後ろに置く文脈用の表の語 lower[i..j] が、かなの切れ端 + 別の英字の語 か、前の母音と組む 2 字の英単語 + かな とも読めるか
fn takes_kana(lower: &str, i: usize, j: usize) -> bool {
    let short_latin = |w: &str| !native_romaji_readable(w, false) && !learned_kana(w)
        && (TWO_LETTER_DP.contains(&w) || short_abbreviation(w) || (w.len() >= 3 && (is_word(w) || words().context.contains(w))));
    ((i + 1)..j - 1).any(|m| native_romaji_readable(&lower[i..m], false) && is_vowel(lower.as_bytes()[m - 1])
        && (short_latin(&lower[m..j]) || (!matches!(&lower[i..m], "a" | "e" | "o") && lower[m..j].bytes().all(|c| !is_vowel(c) && c != b'y'))))
        || (is_vowel(lower.as_bytes()[i - 1]) && short_latin(&lower[i - 1..i + 1]) && native_romaji_readable(&lower[i + 1..j], false))
}

/// 2026-12-28: 長い英単語 (100。社名は 99) より 短い語 + 日本語 を採る所 (short_word_wins) での、短い語の点 (1/100 単位)。覚えた語・優先する語 (-100) には負ける
const SHORT_WORD_WINS: i64 = 98;

/// 2026-12-28: かな を日本語の語に分けて読むときの値 (小さいほど、よく使う語で読める)。語の値 (READING_VALUES) と、語 1 つごとの WORD_STEP の
/// 和の最小。表の読みは 4 音までなので 6 字まで見る。表に無い 1 字は UNKNOWN_KANA
fn kana_price(kana: &str) -> i64 {
    const WORD_STEP: i64 = 200;
    const UNKNOWN_KANA: i64 = 1200;
    const LONGEST: usize = 6;
    let ends: Vec<usize> = kana.char_indices().map(|(i, _)| i).chain([kana.len()]).collect();
    let n = ends.len() - 1;
    let mut best = vec![i64::MAX / 2; n + 1];
    best[0] = 0;
    for i in 0..n {
        for j in i + 1..=n.min(i + LONGEST) {
            let value = match sorted_table_count(READING_VALUES, &kana[ends[i]..ends[j]]) { 0 if j == i + 1 => UNKNOWN_KANA, 0 => continue, v => v as i64 };
            best[j] = best[j].min(best[i] + value + WORD_STEP);
        }
    }
    best[n]
}

/// 2026-12-29: 頭を大文字で打った表の英単語 lower[i..k] の後ろ (stop まで) が、2 字以上の日本語の語で始まるか。かなとしても読める英単語は、
/// 全部を日本語として読んだ値が、英単語 + 後ろの値より線 (READABLE_WORD_LINE) を超えて高いときだけ (Moteyo は mote + よ に切らない)
fn splits_before_japanese(lower: &str, i: usize, k: usize, stop: usize) -> bool {
    /// 英単語の値
    const KNOWN: i64 = 300;
    let Some(rest) = KanaLattice::new(lower, k, stop, false) else { return false };
    let Some(after) = (2..=6.min(rest.kana.len())).filter_map(|l| Some(rest.right[l] + rest.word(0, l)?)).min() else { return false };
    KanaLattice::new(lower, i, stop, false).is_none_or(|all| all.whole() - after - KNOWN > READABLE_WORD_LINE)
}

/// 2026-12-29: 母音の英字か n 1 字 + 語 (O型・A面・N響) の綴りか。子音の字の表 (initial_words.txt) は、小文字で打った所にも使うので、この 2 つは入っていない
fn is_capital_initial(word: &str) -> bool {
    static TABLE: std::sync::OnceLock<Vec<&'static str>> = std::sync::OnceLock::new();
    TABLE.get_or_init(|| include_str!("capital_initials.txt").lines().filter(|l| !l.starts_with('#')).collect()).binary_search(&word).is_ok()
}

/// 2026-12-28: 頭だけ大文字で打って、かなとしても読める並び lower[i..end] (Renamiwoyobu) で、どこまでを英字の 1 語にするか。英字にしたい人は頭を大文字で打つ、
/// という作者の決めを、名前や表に無い語でも守る。大文字 1 字だけなら Some(i + 1)、この決まりで決めない所 (読めない並び・元素記号や 1 字の記号 + 助詞) は None。
/// 切れ目は、並びの終わりか、助詞などの付属語 (noun_tails) の前 (表の英単語なら、後ろが日本語の語で始まる所も)。
/// 切れ目ごとに、英字の側の値と後ろの かな の値 (kana_price) を足して、いちばん安い所 (同じなら長い方) を採る。英字の側の値は、表の英単語・日本の名前なら KNOWN、
/// かなの語ならその読みの値、どれでもなければ名前らしさの値。
/// typing は並びの終わりが打っている途中か (打ちかけの子音は語に含める)、known は表の英単語か
fn capital_word_end(lower: &str, i: usize, end: usize, typing: bool, known: impl Fn(&str) -> bool) -> Option<usize> {
    const KNOWN: i64 = 300;
    const WORD: i64 = 200;
    /// 表に無い綴りの名前らしさの値に足す値
    const UNLISTED: i64 = -400;
    /// 大文字 1 字か元素記号 + 助詞 の、英字の側の値
    const SYMBOL: i64 = -100;
    /// 英単語の後ろに、助詞なしで日本語が続く形に足す値 (助詞の前の切れ目を先にする)
    const NO_PARTICLE: i64 = 500;
    /// 表に無い綴りが、助詞と、続く日本語の語まで伸びるときに足す値 (名前のすぐ後ろは、たいてい助詞)
    const PAST_PARTICLE: i64 = 500;
    /// 後ろの かな を見る長さ (字の数)
    const WINDOW: usize = 8;
    let b = lower.as_bytes();
    // 後ろに ー が続く並び (A + ちーむ) は、かなの語の途中
    if end < i + 3 || (end == lower.len() && RUN_BEFORE_HYPHEN.get()) { return None; }
    let readable = |to: usize| native_romaji_readable(&lower[i..to], false);
    // 打ちかけ (Tanukin の n のあと・Tanukik の k・Hakk の kk) の前まで
    let pending = |p: usize| is_syllable_prefix(&lower[p..end]) || (p + 1 < end && b[p] == b[p + 1] && is_syllable_prefix(&lower[p + 1..end]));
    // 読めない所があれば、そこを含む表の英単語 (…wo + github) の前まで
    let english_from = |q: usize| ((q + 4)..=lower.len().min(q + 30)).any(|e| known(&lower[q..e]) && !native_romaji_readable(&lower[q..e], false));
    // 読めない所がある表の英単語 (Design) は、今までの決まりで
    if !readable(end) && (i + 3..=end).any(|e| known(&lower[i..e]) && !readable(e)) { return None; }
    let (stop, open) = if readable(end) { (end, false) }
        else if let Some(p) = (i + 2..end).rev().take(3).find(|&p| typing && readable(p) && pending(p)) { (p, true) }
        else { ((i + 3..end).find(|&q| readable(q) && english_from(q))?, false) };
    let head = &lower[..stop];
    let kana = |from: usize, to: usize| {
        let mut morae = kana_morae_ends(&head[..to], from, usize::MAX - 1);
        if morae.last().map_or(from, |(_, e)| *e) + 1 == to && b[to - 1] == b'n' { morae.push(("ん".into(), to)); }
        morae
    };
    let text = |morae: &[(String, usize)]| morae.iter().map(|(kana, _)| kana.as_str()).collect::<String>();
    let tails = native_romaji_suffixes(&head[i..], false);
    let tail_price = |from: usize| if from == stop { 0 } else { kana_price(&text(&kana(from, stop)).chars().take(WINDOW).collect::<String>()) };
    // head[k..] が付属語 p で始まるか。ん で終わる打ち方 (kun) は、次が母音か y なら ん ではない (くに)
    let tail_at = |k: usize, p: &str| head[k..].starts_with(p)
        && !(p.ends_with('n') && !p.ends_with("nn") && b[k + p.len()..stop].first().is_some_and(|&c| is_vowel(c) || c == b'y'));
    let boundary = |k: usize| k < stop && tails[k - i] && noun_tails().iter().any(|p| tail_at(k, p));
    // lower[i..k] が読みの値の表の 2 音以上の語なら、その値 (名前や英単語かは見ない)。っ で終わる語は、付属語の前に立たない
    let common = |k: usize| {
        let morae = kana(i, k);
        if morae.len() < 2 || morae.last().is_none_or(|(kana, e)| *e != k || kana == "っ") { return None; }
        Some(sorted_table_count(READING_VALUES, &text(&morae))).filter(|&value| value > 0).map(|value| i64::from(value) + WORD)
    };
    // lower[i..k] を、ふつうの語 + 付属語 1 つ (list の中) に分けて読んだ値から、線 (tail_line。least より小さければ least) を引いた値。1 語の値がこれより高ければ分ける
    let noun_and_tail = |k: usize, list: &[&str], least: i64| list.iter().filter(|p| lower[i..k].ends_with(**p)).map(|p| (k - p.len(), p))
        .filter(|&(cut, _)| cut >= i + 2 && tails[cut - i])
        .filter_map(|(cut, p)| Some(common(cut)? + kana_price(&text(&kana(cut, k))) - with_japanese_names(|names| names.tail_line(p)).max(least))).min();
    // 読みの値の表に、語 + 助詞 (けっか + は) のまま 1 語で載っている読みか。分けた値より語 1 つ分は安い物 (さすが) は 1 語
    let compound = |k: usize| common(k).zip(noun_and_tail(k, STRONG_BOUNDARY, WORD)).is_some_and(|(whole, split)| whole > split);
    // ふつうの語 (せいかく) の終わり。後ろは、並びの終わりか付属語の前。その途中の切れ目 (せい + か…) では、後ろを 付属語 + 残り と読む
    let common_ends: Vec<usize> = (i + 3..=stop.min(i + 16)).filter(|&k| (k == stop || boundary(k)) && tails[k - i] && common(k).is_some() && !compound(k)).collect();
    let inside_common = |k: usize| common_ends.iter().any(|&e| e > k);
    // 語の後ろの値。1 字の英字・元素記号の後ろ (A + がら) は、語の途中ではないので tail_price のまま
    let after_word = |k: usize| if !inside_common(k) { tail_price(k) } else {
        noun_tails().iter().filter(|p| tail_at(k, p)).map(|p| k + p.len()).filter(|&from| from == stop || tails[from - i])
            .map(|from| kana_price(&text(&kana(k, from))) + tail_price(from)).min().unwrap_or_else(|| tail_price(k))
    };
    // cut から先が、付属語 + 2 字以上の日本語の語 (名前 + が + ふね) で始まるか。名前の終わりが助詞と同じ音のこと (Renasato) があるので、助詞だけでは決めない
    let particle_and_word = |cut: usize, k: usize| boundary(cut) && noun_tails().iter().filter(|p| tail_at(cut, p)).any(|p| {
        let morae = kana(cut + p.len(), k);
        morae.len() >= 2 && (2..=morae.len().min(6)).any(|n| reading_value(&text(&morae[..n])) > 0)
    });
    // 打っている途中の、付属語の頭 (名前 + su〔する〕・ma〔まで〕) の値。もっと長い名前や英単語の頭なら、まだ付属語とみない。
    // 表 (noun_tails.txt) で足した付属語の頭は、その音で終わる名前があるとき (ほど の ho) も、まだ付属語とみない
    let longer = || japanese_name_prefix(&lower[i..end]) || is_word_prefix(&lower[i..end]) || context_word_prefix(&lower[i..end]);
    let opening = |k: usize| if !typing || k >= stop || end < k + 2 || !tails[k - i] { None } else {
        let typed = &lower[k..end];
        let ends_names = || native_romaji_readable(typed, false) && with_japanese_names(|names| names.any_ends_with(typed));
        noun_tails().iter().filter(|p| p.len() > typed.len() && p.starts_with(typed) && (CAP_BOUNDARY.contains(p) || !ends_names()))
            .map(|p| kana_price(&text(&kana_morae_ends(p, 0, usize::MAX - 1)))).min().filter(|_| !longer())
    };
    let syllable = |len: usize| i + len <= stop && !is_vowel(b[i]) && is_syllable(&lower[i..i + len]);
    let two = is_vowel(b[i + 1]) && syllable(2);
    // 大文字と次の字で音を作る (Ta・Sha) なら、知らない綴りも名前とみる
    let name_head = two || (matches!(b[i + 1], b'h' | b's' | b'y') && syllable(3));
    // 大文字 1 字か元素記号と付属語 (A + や・Na + や) だけの綴りは、名前や英単語でもあっても語とみない
    let element = ELEMENT_SYMBOLS.iter().any(|e| e.eq_ignore_ascii_case(&lower[i..i + 2]));
    let bare = |k: usize| (!two && CAP_BOUNDARY.contains(&&lower[i + 1..k])) || (element && PAIR_PARTICLES.contains(&&lower[i + 2..k]));
    // 1 字のすぐ後ろの、3 字以上の付属語 (A + まで) の途中では切らない
    let within = if two { 0 } else { noun_tails().iter().filter(|p| p.len() >= 3 && lower[i + 1..stop].starts_with(**p)).map(|p| i + 1 + p.len()).max().unwrap_or(0) };
    // (値, 語の終わり, 表の語か)
    let mut found: Vec<(i64, usize, bool)> = vec![];
    let mut begun_at = None;
    for k in (i + 3)..=stop.min(i + 30) {
        let word = &lower[i..k];
        // 助詞などの前でない切れ目は、表の英単語の後ろが日本語の語で始まるときだけ
        let begun = if k < stop && !boundary(k) && (known(word) || is_japanese_name(word)) { opening(k) } else { None };
        let joined = k < stop && begun.is_none() && !boundary(k);
        if joined && !(tails[k - i] && !inside_common(k) && known(word) && splits_before_japanese(lower, i, k, stop)) { continue; }
        let spelled = readable(k);
        if (!spelled && !known(word)) || bare(k) || k < within { continue; }
        let morae = if spelled { kana(i, k) } else { vec![] };
        let listed = known(word) || (morae.len() >= 2 && is_japanese_name(word));
        let price = if listed { KNOWN } else if morae.len() < 2 || compound(k) { continue } else {
            match sorted_table_count(READING_VALUES, &text(&morae)) {
                0 if name_head => {
                    let price = UNLISTED + with_japanese_names(|names| names.price(word))?
                        + if found.iter().any(|&(_, cut, _)| begun_at == Some(cut) || particle_and_word(cut, k)) { PAST_PARTICLE } else { 0 }
                        + if found.iter().any(|&(_, cut, _)| common(cut).is_some() && particle_and_word(cut, k)) { PAST_PARTICLE } else { 0 };
                    if noun_and_tail(k, noun_tails(), 0).is_some_and(|split| price > split) { continue; }
                    price
                }
                0 => continue,
                value => i64::from(value) + WORD,
            }
        };
        if begun.is_some() { begun_at = Some(k); }
        found.push((price + begun.unwrap_or_else(|| after_word(k)) + if joined { NO_PARTICLE } else { 0 }, k, listed));
    }
    // 英字 1 字 + 語 の表 (Bmen・Kpoppu・Omen) に当たり、それより長い表の語が無ければ、大文字 1 字だけ。語の後ろは、並びの終わりか付属語の前
    // (次の字が子音なら、どこでも)
    let initial = with_initial_words(|table| {
        let listed = |word: &str| table.binary_search_by(|e| e.0.as_str().cmp(word)).is_ok_and(|at| table[at].1.is_ascii_uppercase()) || is_capital_initial(word);
        (i + 2..=stop.min(i + 24)).rev().find(|&m| tails[m - i] && (m == stop || boundary(m) || (!two && !is_vowel(b[i]))) && !bare(m) && !(element && m == i + 2) && listed(&lower[i..m]))
    });
    if let Some(m) = initial {
        if !found.iter().any(|&(_, k, listed)| listed && (k > m || (two && k == m))) { return Some(i + 1); }
    }
    if !two && boundary(i + 1) { found.push((SYMBOL + tail_price(i + 1), i + 1, false)); }
    if boundary(i + 2) && PAIR_PARTICLES.iter().any(|p| lower[i + 2..].starts_with(p)) {
        let word = &lower[i..i + 2];
        if ELEMENT_SYMBOLS.iter().any(|e| e.eq_ignore_ascii_case(word)) { found.push((SYMBOL + tail_price(i + 2), i + 2, false)); }
        else if two && known(word) { found.push((KNOWN + tail_price(i + 2), i + 2, true)); }
    }
    let &(_, k, _) = found.iter().min_by_key(|&&(price, k, _)| (price, std::cmp::Reverse(k)))?;
    if k < i + 3 || learned_kana(&lower[i..k]) { return None; }
    if k == stop && stop < end { return open.then_some(end); }
    Some(k)
}

/// 2026-12-28: lower[i..j] の短い語 (ok) と、そこから始まる表の長い語 (okra) のどちらでも後ろが日本語として読めるとき、短い語で切るか。
/// 短い語の後ろに、長い語の切れ目をまたぐ日本語の語があって (ok + らいげつ)、その読み方の値が、長い語の後ろの読み方 (okra + いげつ) より
/// 高くない (長い語の後ろが助詞でなければ、少し高くてもよい) ときだけ。社名などの長い語の名前では決めず、短い語が日本語の文の中に
/// 長い語の 10 倍以上書かれるとき (LATIN_JA の回数) に限る。readable は、その位置から日本語として読めるか
/// 前から始まる長い英単語の中の字 (infamy の my) は、短い語とみない (inside_longer_word)
fn short_word_wins(run: &str, lower: &str, i: usize, j: usize, readable: &[bool]) -> bool {
    !inside_longer_word(lower, i, j, readable, is_word) && short_word_wins_with(run, lower, i, j, readable, |w| (words().set.contains(w) || words().context.contains(w)) && !learned_kana(w),
        |w| domain_abbreviation_form(w).is_some())
}

/// 2026-12-28: lower[i..j] が、i より前から始まる 4 字以上の英単語に丸ごと含まれるか (その英単語の後ろが、並びの終わりか、日本語として読める所のとき)
fn inside_longer_word(lower: &str, i: usize, j: usize, readable: &[bool], is_word: impl Fn(&str) -> bool) -> bool {
    let n = lower.len();
    (i.saturating_sub(30)..i).any(|a| (j.max(a + 4)..=n.min(a + 30)).any(|e| (e == n || readable[e]) && is_word(&lower[a..e])))
}

/// short_word_wins の中身。known は「表の語か」、chosen は「利用者が選んだ分野の語か」(試験の語の表は 1 つのプロセスで最初の 1 回だけ決まるので、
/// 試験ではここに語を渡す)
fn short_word_wins_with(run: &str, lower: &str, i: usize, j: usize, readable: &[bool], known: impl Fn(&str) -> bool, chosen: impl Fn(&str) -> bool) -> bool {
    /// 比べる かな の長さ (短い語の後ろから。字の数)
    const WINDOW: usize = 8;
    /// 長い語の後ろが助詞でないときに、短い語の側が高くてもよい幅
    const MARGIN: i64 = 50;
    let short = &lower[i..j];
    let n = lower.len();
    if j >= n || !readable[j] || !(TWO_LETTER_DP.contains(&short) || SHORT_ABBREVIATIONS.contains(&short)) { return false; }
    let longest = run.as_bytes()[i..n.min(i + 30)].iter().take_while(|b| b.is_ascii_lowercase()).count();
    let mut long_ends = (j + 1..=i + longest).filter(|&k| readable[k] && known(&lower[i..k])).peekable();
    if long_ends.peek().is_none() { return false; }
    let count = sorted_table_count(LATIN_JA, short);
    // 短い語の後ろの かな (終わりの n 1 つは ん)
    let mut after: Vec<(String, usize)> = vec![];
    let mut length = 0;
    for (kana, end) in kana_morae_ends(lower, j, WINDOW) {
        length += kana.chars().count();
        if length > WINDOW { break; }
        after.push((kana, end));
    }
    let after_end = |ends: &[(String, usize)]| ends.last().map_or(j, |(_, end)| *end);
    if length < WINDOW && after_end(&after) + 1 == n && lower.ends_with('n') { after.push(("ん".into(), n)); }
    let end = after_end(&after);
    let text = |part: &[(String, usize)]| part.iter().map(|(kana, _)| kana.as_str()).collect::<String>();
    let whole = kana_price(&text(&after));
    let wins = |k: usize| {
        let long = &lower[i..k];
        if chosen(long) || count < 10 * sorted_table_count(LATIN_JA, long).max(1) || k >= end || (long.ends_with('n') && lower[k..].starts_with('n')) { return false; }
        let mut rest: Vec<(String, usize)> = kana_morae_ends(lower, k, WINDOW).into_iter().take_while(|(_, e)| *e <= end).collect();
        if rest.last().map_or(k, |(_, e)| *e) + 1 == end && end == n && lower.ends_with('n') { rest.push(("ん".into(), n)); }
        if rest.last().map(|(_, e)| *e) != Some(end) { return false; }
        let rest_price = kana_price(&text(&rest));
        // 長い語の切れ目が音の切れ目にもなるときは、そこをまたぐ語を使う読み方のほうが安いときだけ (またがない読み方なら、間の音は長い語の一部とみる)
        if let Some(at) = after.iter().position(|(_, e)| *e == k) {
            if whole >= kana_price(&text(&after[..=at])) + rest_price { return false; }
        }
        whole - rest_price <= if STRONG_BOUNDARY.iter().any(|p| lower[k..].starts_with(p)) { 0 } else { MARGIN }
    };
    long_ends.all(wins)
}

/// 2026-12-04 (a/anchor の段 3): 表の英単語 lower[i..k] の 1 字短い形も表の英単語で、終わりの字が子音、すぐ後ろが母音なら
/// (car + taiya と cart + aiya のように、伸ばすと後ろのかなの頭が子音から母音に替わる所)、伸ばさない形の点から伸ばした形の点を引いた値。
/// 点は、2 つの語の日本語の文の中の回数の比と、それぞれの後ろのかな 2 音の、英字の語のすぐ後ろでの回数 (after_latin.txt) の比の、対数の和。
/// 当たらない所は None。段 3b (4) では、すぐ後ろが子音でも、伸ばした字から 2 字の音節が始まり、すぐ後ろからも音節が始まる所
/// (test + した と tests + ひた) を比べる
fn extension_score(lower: &str, i: usize, k: usize) -> Option<f64> {
    extension_score_with(lower, i, k, |w| (words().set.contains(w) || words().context.contains(w) || learned_english(w)) && !learned_kana(w), anchor_level() >= 4)
}

/// extension_score の中身。known は「表の英単語か」(試験の語の表は 1 つのプロセスで最初の 1 回だけ決まるので、試験ではここに語を渡す)
/// broad は段 3b (すぐ後ろが子音の所も比べる)
fn extension_score_with(lower: &str, i: usize, k: usize, known: impl Fn(&str) -> bool, broad: bool) -> Option<f64> {
    let b = lower.as_bytes();
    if k < i + 4 || k >= b.len() { return None; }
    let last = b[k - 1];
    if is_vowel(last) || matches!(last, b'n' | b'y') || !last.is_ascii_lowercase() { return None; }
    if !is_vowel(b[k]) && !(broad && SYLLABLES.iter().any(|syl| lower[k..].starts_with(syl))) { return None; }
    if !SYLLABLES.iter().any(|syl| syl.len() >= 2 && lower[k - 1..].starts_with(syl)) { return None; }
    let (short, long) = (&lower[i..k - 1], &lower[i..k]);
    if !known(short) || !known(long) { return None; }
    let word_count = |w: &str| sorted_table_count(LATIN_JA, w) as f64;
    let head_count = |p: usize| {
        let morae = kana_morae(lower, p, 2);
        if morae.len() < 2 { 0.0 } else { sorted_table_count(AFTER_LATIN, &morae.concat()) as f64 }
    };
    Some(((word_count(short) + 1.0) / (word_count(long) + 1.0)).log10() + ((head_count(k - 1) + 1.0) / (head_count(k) + 1.0)).log10())
}

/// 段 3 のときだけ: 伸ばさない形の点のほうが高ければ、伸ばした英単語の区切りに 2/100 を足す (大文字で始まる語の道では表の語が長さぶん 1/100 ずつ
/// 安いので、伸ばさない形が 1/100 勝つ)。線 (0) は数を見る前に決めた
fn extension_penalty(lower: &str, i: usize, k: usize) -> i64 {
    if anchor_level() < 3 { return 0; }
    match extension_score(lower, i, k) { Some(s) if s > 0.0 => 2, _ => 0 }
}

/// 2026-11-04 (仕事 11): 区切ったあと、小文字で打った英単語 (3 字以上、表の語) のすぐ後ろのローマ字が、英字の語のすぐ後ろに来にくい並び
/// (powers + たげ・powers + たちお) なら、その英単語からローマ字のどこか (並びの終わりか、助詞から日本語が読める所) までを、表の英単語 2 つに
/// ちょうど分けられるかを見て、分けられればそうする (power + stage・sound + stage + で・power + station)。分けられなければ何も変えない。
/// 区切りの点に足す形も試したが、打ち間違いの多い並びで、表に無い語の長い塊が代わりに勝った (例文の打鍵 11,964 行の 330 行が変わった) ので、
/// 英単語 2 つに分けられる所だけを直す。is_word は分けた語が表の英単語か、japanese_at はその位置から助詞で日本語が読めるか
/// 2026-12-18 (英字の読み直しの後ろ向き): end_as_particle なら (打ち終えのとき)、英単語のすぐ後ろから並びの終わりまでがちょうど 2 音の所も、
/// 終わりを助詞の前と同じに見て来にくいかを決める (rare_before_end)。そのときは並びの終わりまでを英単語 2 つに分けられるときだけで、
/// 分けた後ろの語 (打ったかなから作る語) が end_word (よく使う英単語か) のときだけ
fn split_rare_after_english(run: &str, tokens: Vec<Token>, floors: (u32, u32, u32), end_as_particle: bool, is_word: impl Fn(&str) -> bool,
    end_word: impl Fn(&str) -> bool, japanese_at: impl Fn(usize) -> bool) -> Vec<Token> {
    let lower = run.to_ascii_lowercase();
    let n = lower.len();
    let mut starts = Vec::with_capacity(tokens.len() + 1);
    let mut at = 0;
    for t in &tokens {
        starts.push(at);
        at += t.raw.len();
    }
    starts.push(at);
    if at != n { return tokens; }
    for k in 0..tokens.len().saturating_sub(1) {
        let (s, end) = (starts[k], starts[k + 1]);
        let t = &tokens[k];
        if t.kind != TokenKind::English || tokens[k + 1].kind != TokenKind::Romaji || end - s < 3
            || !t.raw.bytes().all(|b| b.is_ascii_lowercase()) { continue; }
        let end_only = !rare_after_latin(&lower, end, floors);
        if end_only && !(end_as_particle && rare_before_end(&lower, end, floors)) { continue; }
        // 語の頭としてよく出る並び (patch + きてから) は和文
        let head = kana_morae(&lower, end, 3);
        if head.len() == 3 && japanese_head_count(head.concat().as_str()) > floors.2 { continue; }
        // 分けた後ろの切れ目は、もとの区切りの境目 (音節の途中で切らない)。間は小文字のローマ字の区切りだけ。長いほうから
        for j in ((k + 2)..=tokens.len()).rev() {
            let e = starts[j];
            if tokens[k + 1..j].iter().any(|x| x.kind != TokenKind::Romaji || !x.raw.bytes().all(|b| b.is_ascii_lowercase())) { continue; }
            if e < n && (end_only || !japanese_at(e)) { continue; }
            let Some(m) = ((s + 3)..=e.saturating_sub(3)).find(|&m| is_word(&lower[s..m]) && is_word(&lower[m..e])
                && (!end_only || end_word(&lower[m..e]))) else { continue };
            let mut out: Vec<Token> = tokens[..k].to_vec();
            out.push(Token { raw: run[s..m].to_string(), kind: TokenKind::English });
            out.push(Token { raw: run[m..e].to_string(), kind: TokenKind::English });
            out.extend_from_slice(&tokens[j..]);
            return split_rare_after_english(run, out, floors, end_as_particle, is_word, end_word, japanese_at);
        }
    }
    tokens
}

/// 表の英単語 (社名・製品名の表にしか無い語と、英語以外の単語表の語は使わない) で分ける
fn split_rare_after_english_in(run: &str, tokens: Vec<Token>) -> Vec<Token> {
    let Some(floors) = after_latin_floors() else { return tokens };
    let lower = run.to_ascii_lowercase();
    let suffixes = std::cell::OnceCell::new();
    split_rare_after_english(run, tokens, floors, FINISHING.get() && reread_backward(),
        |w| words().set.contains(w) && !words().brands.contains(w) && !learned_kana(w), reread_common_word,
        |e| cap_boundary(&lower[e..]) && suffixes.get_or_init(|| native_romaji_suffixes(run, false))[e])
}

/// 2026-11-25: 表に無い造語 (英字の語のあとに読める音節が 1 つ続く形。storm + pe) のすぐ後ろに、助詞なしで日本語を続けたとき、
/// 区切りは英字の語を読めない並びのすぐ後ろで切るので、残りの 1 音節だけが かな になって日本語の頭にくっついていた (storm・ぺ・つかってる)。
/// 英字の語 (3 字以上、ローマ字として読めない並びを含む) のすぐ後ろの区切りが、子音で始まる 1 音節 (助詞でない) で、次のどちらかなら、その音節も英字の語に含める:
/// - その音節からの 2 音が、英字の語のすぐ後ろに来にくい並び (after_latin の回数が線以下)。次の音節から、語の頭としてよく出る 3 音か、助詞が続く
/// - その音節からの 3 音が来にくい並び。次の音節から、語の頭としてよく出る 3 音が続く (助詞は除く。〜後に・〜氏の は 2 音でよく出るので替えない)
/// どちらも、その音節から始まる 3 音が語の頭としてよく出るなら (さがす・みてみる) 替えない。線は split_rare_after_english と同じ
fn extend_coined_word(run: &str, tokens: Vec<Token>, floors: (u32, u32, u32)) -> Vec<Token> {
    let lower = run.to_ascii_lowercase();
    let mut starts = Vec::with_capacity(tokens.len() + 1);
    let mut at = 0;
    for t in &tokens {
        starts.push(at);
        at += t.raw.len();
    }
    starts.push(at);
    if at != lower.len() || !run.is_ascii() { return tokens; }
    let count = |key: &str| sorted_table_count(AFTER_LATIN, key);
    let fits = |k: usize| -> bool {
        let (t, syllable) = (&tokens[k], &tokens[k + 1]);
        let (end, e) = (starts[k + 1], starts[k + 2]);
        let word = &lower[starts[k]..end];
        let b = syllable.raw.as_bytes();
        if t.kind != TokenKind::English || syllable.kind != TokenKind::Romaji || tokens[k + 2].kind != TokenKind::Romaji { return false; }
        if word.len() < 3 || !t.raw.bytes().all(|c| c.is_ascii_alphabetic()) || !t.raw.bytes().skip(1).all(|c| c.is_ascii_lowercase())
            || native_romaji_readable(word, false) { return false; }
        if b.len() < 2 || !b.iter().all(|c| c.is_ascii_lowercase()) || is_vowel(b[0]) || !is_syllable(&syllable.raw)
            || PARTICLES.contains(&syllable.raw.as_str()) { return false; }
        let head = kana_morae(&lower, end, 3);
        if head.len() < 3 || japanese_head_count(&head.concat()) > floors.2 { return false; }
        let next = kana_morae(&lower, e, 3);
        let strong_next = next.len() == 3 && japanese_head_count(&next.concat()) > floors.2;
        let particle_next = cap_boundary(&lower[e..]) && next.len() >= 2;
        (count(&head[..2].concat()) <= floors.0 && (strong_next || particle_next))
            || (count(&head.concat()) <= floors.1 && strong_next && !cap_boundary(&lower[e..]))
    };
    let mut out: Vec<Token> = Vec::with_capacity(tokens.len());
    let mut k = 0;
    while k < tokens.len() {
        if k + 2 < tokens.len() && fits(k) {
            out.push(Token { raw: run[starts[k]..starts[k + 2]].to_string(), kind: TokenKind::English });
            k += 2;
        } else {
            out.push(tokens[k].clone());
            k += 1;
        }
    }
    out
}

fn extend_coined_word_in(run: &str, tokens: Vec<Token>) -> Vec<Token> {
    let Some(floors) = after_latin_floors() else { return tokens };
    extend_coined_word(run, tokens, floors)
}

/// 矢印の近道の綴り (ローマ字の表の zh・zj・zk・zl。小文字で打ったものだけ)
fn is_arrow_spelling(pair: &[u8]) -> bool {
    matches!(pair, b"zh" | b"zj" | b"zk" | b"zl")
}

/// lower の z の位置 (z) を含む 4 字以上の語が、英単語の表・文脈用の表・社名と製品名の表・表記直しの表・英語の固有名詞の表のどれかにあるか。
/// 区切りの値に入らない表の語 (固有名詞の表の fernandez・文脈用の表の読める語) も、z のあとの h・j・k・l を矢印の綴りにしないため
fn z_inside_listed_word(lower: &str, z: usize) -> bool {
    let n = lower.len();
    let listed = |w: &str| is_word(w) || words().context.contains(w) || words().brands.contains(w) || canonical_case(w).is_some() || english_name_case(w).is_some();
    (z.saturating_sub(29)..=z).any(|a| ((z + 1).max(a + 4)..=n.min(a + 30)).any(|e| lower.is_char_boundary(a) && listed(&lower[a..e])))
}

/// 音の切れ目のすぐ後ろの矢印の近道の値 (1/100 単位)。表の英単語 (100) と表に無い語の規則 (200〜) の間
const ARROW_COST: i64 = 120;

/// 英字だけの連続 1 つを区切る (読めない文字の印つき。英単語へのまとめ直しはまだ)
fn segment_run_raw(run: &str, style: Style) -> (Vec<Token>, Vec<bool>) {
    segment_run_raw_with_prefix(run, style, 0)
}

/// english_end があれば、先頭の英単語を固定して、後ろは同じ音節規則で区切る。
fn segment_run_raw_with_prefix(run: &str, style: Style, english_end: usize) -> (Vec<Token>, Vec<bool>) {
    let lower = run.to_ascii_lowercase();
    let n = lower.len();
    let japanese_suffixes = std::cell::OnceCell::new();
    let stray_small_ends: std::cell::OnceCell<Vec<bool>> = std::cell::OnceCell::new();
    // 表に無い語の規則で使う、終わりまでの読み切り (打ちかけ込み・打ちかけなし)。語の切れ目は、ふつうの音節 (SYLLABLES) で読めるかで決める
    // (dwo = どぉ のようなまれな綴りで、argoc|dwo と切らない)
    let unknown_tables: std::cell::OnceCell<(Vec<bool>, Vec<bool>)> = std::cell::OnceCell::new();
    // 2026-12-04 (a/anchor、案 C の錨): 次の決め所までの読み切り (打ちかけなし)。略語の後ろの助詞の錨で使う
    let anchor_local: std::cell::OnceCell<Vec<bool>> = std::cell::OnceCell::new();
    // 2026-12-05 (a/anchor): 並び全体が英単語だけに分けられる (空白なしの英語の句) なら、表に無い語の決まりと略語の錨には案 C の変化を当てない (段 0 のまま)
    let english_whole = anchor_level() >= 1 && english_run(&lower);
    // 2026-10-24: 変換のローマ字表で終わりまで読み切れる位置 (そこから始まる読めない並びは無いので、table_romaji_head を引かずに飛ばす。
    // 日本語の文で 1 打鍵あたり 2 割ほど遅くなっていた分)
    let table_readable: std::cell::OnceCell<Vec<bool>> = std::cell::OnceCell::new();
    // A complete known English lexeme retains the existing English decision.
    // 2026-10-13: 英語以外の単語表 (スペイン語の dolo など) と一致しただけでは、l/x で明示した小書き (do + lo = どぉ) の保護を外さない
    // 2026-10-15: 英語の文の中でだけ使う語の表 (ala・taxa) に当たっても、同じ母音を伸ばす形 (ala = あぁ) は守る
    let (joined_small_kana, protected_small_kana) = if words().set.contains(&lower) {
        (vec![false; n + 1], vec![false; n + 1])
    } else if words().context.contains(&lower) {
        small_kana_boundaries_with(run, false)
    } else { small_kana_boundaries(run) };
    const INF: i64 = i64::MAX / 2;
    // 位置ごとに「直前の区切りがローマ字 (0) か英語 (1) か」の 2 つの状態を持つ (英語の直後の母音 1 つは割高にするため、
    // 状態を分けないと、いちばん安い道だけ残して別の続き方を落としてしまう。6astra の指摘)。
    // cost[i][s] = run[..i] を、最後の区切りが状態 s になるように区切る最小コスト (1/100 単位)。
    // from[i][s] = (直前の位置, 直前の状態, 最後の区切りが「読めない文字」か)
    let mut cost = vec![[INF; 2]; n + 1];
    let mut from: Vec<[(usize, usize, bool); 2]> = vec![[(0, 0, false); 2]; n + 1];
    let state_of = |kind: &TokenKind| if *kind == TokenKind::English { 1 } else { 0 };
    cost[english_end][usize::from(english_end > 0)] = 0;
    for i in english_end..n {
        for prev in 0..2 {
            if cost[i][prev] >= INF {
                continue;
            }
            let base = cost[i][prev];
            // relax の add はふつうの単位、relax_fine は 1/100 単位 (音ごとの推定の加点が小数のため)
            let relax_mark = |j: usize, add: i64, kind: TokenKind, unreadable: bool, cost: &mut Vec<[i64; 2]>, from: &mut Vec<[(usize, usize, bool); 2]>| {
                let s = state_of(&kind);
                // 2026-10-20: 英単語のすぐ後ろに空白なしで英単語が続く区切りは 1/100 だけ割高に。同点のときだけ効き、
                // 英単語 + 助詞 + 英単語 (haniword + de + test) を、長い英単語 (haniword + detest) より選ぶ。和文の中の英単語は助詞でつながる
                let add = if s == 1 && prev == 1 { add + 1 } else { add };
                if base + add < cost[j][s] {
                    cost[j][s] = base + add;
                    from[j][s] = (i, prev, unreadable);
                }
            };
            let relax_fine = |j: usize, add: i64, kind: TokenKind, cost: &mut Vec<[i64; 2]>, from: &mut Vec<[(usize, usize, bool); 2]>| {
                relax_mark(j, add, kind, false, cost, from)
            };
            let relax = |j: usize, add: i64, kind: TokenKind, cost: &mut Vec<[i64; 2]>, from: &mut Vec<[(usize, usize, bool); 2]>| {
                relax_fine(j, add * 100, kind, cost, from)
            };
            let rest = &lower[i..];
            let after_english = prev == 1;
            // ローマ字の音節 (大文字は英語のしるしなのでローマ字としては読まない)
            let kunrei_nn = style.kunrei_nn;
            for syl in SYLLABLES.iter().chain(UNCOMMON_SMALL_KANA) {
                if kunrei_nn && (HEPBURN_ONLY.contains(syl) || C_ROW.contains(syl)) {
                    continue;
                }
                if run.as_bytes()[i..].starts_with(syl.as_bytes()) {
                    // ヴァ行は 1 だけ割高 (辞書にある英単語 video と同点にして英語を残し、英単語でない プリマヴェール は日本語のまま)
                    let mut add = if RARE.contains(syl) || UNCOMMON_SMALL_KANA.contains(syl) { 4 } else if syl.starts_with('v') { 1 } else { 0 };
                    // 英単語のすぐ後ろに母音だけ (い・う・え・お) が来る区切りは不自然 (tex+い より て+ぃ)。あ は「や・が」などの頭ではないが同じ扱い
                    if syl.len() == 1 && i > 0 && after_english {
                        // Only relax after a leading English span, not ruby inside ...ru + byuu...
                        let mut english_start = i;
                        let mut preceding_state = prev;
                        while english_start > 0 && preceding_state == 1 {
                            let (start, state, _) = from[english_start][preceding_state];
                            english_start = start;
                            preceding_state = state;
                        }
                        // 英単語 + その母音 がもっと長い英単語になる (stag + e = stage) なら、例外にしない
                        // ch・sh・ts で終わる英単語 + 母音 は音節 (cha・shi) の途中で割っている (match + あです)
                        // どちらも小文字で打った語だけ (大文字の IELTS + 入れた、OS + 選び、Agents + 上で は割ってよい)
                        let typed_lower = run.as_bytes()[english_start..i].iter().all(|c| !c.is_ascii_uppercase());
                        let longer_word = typed_lower && is_word(&lower[english_start..i + 1]);
                        let digraph_split = typed_lower && ["ch", "sh", "ts"].iter().any(|d| lower[english_start..i].ends_with(d));
                        // 2026-12-05 (a/anchor、案 C の錨の続き): 残りの頭が 略語 + 助詞 + 読める かな の錨 (google + os + は + 速い) なら例外にしない
                        // (例外のままだと o + しゃ が 0 で、錨で足した略語の区切り (150) がいつも負けていた)
                        let abbreviation_anchored = anchor_level() >= 1 && !english_whole
                            && short_abbreviation_particle_anchor(run, &lower, i, anchor_local.get_or_init(|| local_romaji_suffixes(&lower, false)));
                        let japanese_tail = english_start == 0 && rest.len() >= 4 && !longer_word && !digraph_split && !abbreviation_anchored
                            && japanese_suffixes.get_or_init(|| japanese_suffixes_for(run))[i];
                        if !japanese_tail { add += 2; }
                    }
                    relax_fine(i + syl.len(), add * 100 + style.penalty(syl), TokenKind::Romaji, &mut cost, &mut from);
                }
            }
            for syl in SMALL_KANA {
                if run.as_bytes()[i..].starts_with(syl.as_bytes()) {
                    relax(i + syl.len(), if joined_small_kana[i] { 0 } else { 2 }, TokenKind::Romaji, &mut cost, &mut from);
                }
            }
            // 矢印の近道 (zh・zj・zk・zl = ← ↓ ↑ →) を、かなの音の切れ目 (母音・ん のすぐ後ろ) ではローマ字の綴りとして読む。
            // z のすぐ後ろに h・j・k・l が来るかなの綴りは無いので、残る読みは z で終わる・z をまたぐ英字の語か矢印だけ。
            // 値は表の英単語 (100) より高く、表に無い語の規則 (200〜)・子音の並びの英字 (300)・読めない字 (300) より安い。
            // どれかの表の 4 字以上の語がその z を含むとき (z_inside_listed_word: quartz + か・hangzhou・zloty) は使わず、今までどおりに読む。
            // 並びの頭は segment_plain_run が決める (zlib・zh だけの並びは今までどおり)。英字の語・促音の z・読めない字のすぐ後ろでも使わない
            if i > 0 && !after_english && i + 2 <= n && is_arrow_spelling(&run.as_bytes()[i..i + 2]) {
                let before = lower.as_bytes()[i - 1];
                // ん は、n 1 つ (前の区切りが n だけ) か nn。な行の音 (n + 母音) は母音で終わるので母音の側
                let after_n = before == b'n' && (from[i][0].0 + 1 == i || (i >= 2 && lower.as_bytes()[i - 2] == b'n'));
                if (is_vowel(before) || after_n) && !z_inside_listed_word(&lower, i) {
                    relax_fine(i + 2, ARROW_COST, TokenKind::Romaji, &mut cost, &mut from);
                }
            }
            // 促音 (kk → っk) と撥音 (n + 子音 → ん)
            if i + 1 < n {
                let (c, d) = (run.as_bytes()[i], run.as_bytes()[i + 1]);
                // 促音: 同じ子音の重ね (kk) と、ち の前の t (tchi = っち)。
                // 2026-10-13: 大文字の重ね (MMD・GG) と、読めない子音の直後の重ね (dmmade = dm+まで、fpssatuei) は促音にしない。
                // っ は母音か ん の後ろにしか来ない。ww は後ろに母音が無ければ促音ではなく w の連打 (草)
                let lowercase_pair = c.is_ascii_lowercase() && d.is_ascii_lowercase();
                // 英単語の直後 (Uber + って、Unity + やってた) なら促音でよい
                // 連続の先頭 (+ffmpeg の ff) は促音にしない (日本語の語は っ から始まらない)
                let after_mora = i > 0 && (after_english || is_vowel(lower.as_bytes()[i - 1]) || lower.as_bytes()[i - 1] == b'n');
                let w_laugh = c == b'w' && d == b'w' && {
                    let end = i + lower.as_bytes()[i..].iter().take_while(|&&b| b == b'w').count();
                    end == n || !is_vowel(lower.as_bytes()[end])
                };
                if lowercase_pair && after_mora && !w_laugh && c == d && !is_vowel(c) && c != b'n' {
                    // 2026-10-29: 英単語のすぐ後ろの促音は、その子音を足すと表の語になるとき (plugin + s = plugins) だけ 1 点高く
                    // (plugins + して が plugin + っして になっていた。同点ではローマ字の側が勝つ)。Unity + って・Excel + っぽい は足しても表の語にならないので今のまま
                    let english_plus = after_english && is_word(&lower[from[i][1].0..i + 1]);
                    relax_fine(i + 1, if english_plus { 1 } else { 0 }, TokenKind::Romaji, &mut cost, &mut from);
                }
                // 2026-10-28: 同じ子音の 3 つ重ね (matttya の ttt) は促音の打ち間違い (子音の超過)。2 つめも っ の打ちかけとして読み、
                // 英単語 (mat・set・it) を取らない。英語に 3 つ重ねの語はまず無い。1 つ多い子音は sokuon_repairs で見つけ、変換するときに打った文字から消す (composition.rs の repair_typos)
                let after_sokuon = i >= 2 && lower.as_bytes()[i - 1] == c
                    && (is_vowel(lower.as_bytes()[i - 2]) || lower.as_bytes()[i - 2] == b'n');
                if lowercase_pair && after_sokuon && !w_laugh && c == d && !is_vowel(c) && c != b'n'
                    && lower.as_bytes().get(i + 2).is_some_and(|&e| is_vowel(e) || e == b'y' || e == b'h')
                    && !english_then_sokuon(&lower, i - 1) {
                    relax_fine(i + 1, 10, TokenKind::Romaji, &mut cost, &mut from);
                }
                // tch (matcha = まっちゃ) はまれな打ち方なので割高に。英単語 (match・watch・kitchen) が勝つように (2026-10-13)
                // 打っている途中で tc で止まっている (appuruuotc) ときも、っ の打ちかけとして読む
                let tc_pending = i + 2 == n && RUN_AT_END.get() && !FINISHING.get();
                // tch で止まっている (toitch・hatch) あいだは、母音が来て っち になるかもしれないので英単語 (itch・hatch) に勝たせる。
                // 打ち終えた (Space) ときは割高のまま (match は英字)
                let tch_pending = i + 3 == n && RUN_AT_END.get() && !FINISHING.get();
                if lowercase_pair && after_mora && c == b't' && d == b'c' && (lower.as_bytes().get(i + 2) == Some(&b'h') || tc_pending) {
                    relax_fine(i + 1, if tc_pending || tch_pending { 50 } else { 150 }, TokenKind::Romaji, &mut cost, &mut from);
                }
                // ん は nn と打つ人には、n 1 つ + 子音 は英語のしるし (anki = Anki、annki = 暗記)
                if c == b'n' && !is_vowel(d) && d != b'y' && d != b'n' && !kunrei_nn {
                    relax_fine(i + 1, style.penalty("n"), TokenKind::Romaji, &mut cost, &mut from);
                }
            }
            // 末尾の打ちかけ (n, k, ky, sh …)
            if run.as_bytes()[i..].iter().all(|c| c.is_ascii_lowercase()) && (is_syllable_prefix(rest) || rest == "n") {
                // ん を nn と打つ人が Space を押した時点で n が 1 つだけ残っていたら、英語のしるし (run = run、runn = るん)。
                // 英単語でなければ今までどおり ん (kon → こん)
                // 2026-10-13: Space の時点で n 以外の打ちかけ (fetch の ch、git の t) が残るのは日本語ではありえないので割高に
                // 数字の直前 (toeic + 900、teap + 300) も同じ。2026-10-13: 記号・空白の直前も (but, → ぶt、 にしない。so. ok?)。n は除く (ばん + 2)
                let add = if rest == "n" && FINISHING.get() { finishing_n_penalty(style) }
                    else if rest != "n" && (FINISHING.get() || !RUN_AT_END.get()) { 200 } else { 0 };
                relax_fine(n, add, TokenKind::Romaji, &mut cost, &mut from);
            } else if run.as_bytes()[i..].iter().all(|c| c.is_ascii_lowercase())
                && SMALL_KANA.iter().any(|syl| syl.len() > rest.len() && syl.starts_with(rest))
            {
                // 小さいかなの打ちかけ (x, xt) も割高に (tex・text は英語のまま)
                relax(n, 2, TokenKind::Romaji, &mut cost, &mut from);
            }
            if english_end > 0 {
                relax_mark(i + 1, 300, TokenKind::Romaji, true, &mut cost, &mut from);
                continue;
            }
            // 大文字の続き (PC, OCR, LINE) は英字のまま。大文字で始まる英単語 (Google) も
            if run.as_bytes()[i].is_ascii_uppercase() {
                let mut j = i;
                while j < n && run.as_bytes()[j].is_ascii_uppercase() {
                    j += 1;
                }
                relax(j, 0, TokenKind::English, &mut cost, &mut from);
                // 2026-10-13: 大文字の連続の途中 (GPT の T) からは小文字に伸ばさない (GPTha = GPT + は)。
                // 大文字 2 つ以上で始まる語 (AI・DM・CAD) も、後ろの小文字には伸ばさない (AIde = AI + で、CADshita)。
                // 例外は表記直しの表にある書き方そのもの (VSCode) と、末尾の複数形の s (PDFs)
                let word_start = i == 0 || !run.as_bytes()[i - 1].is_ascii_uppercase();
                // 2026-10-13: 大文字 1 字 + 小文字 の知らない語 (Figma・Suica・Qwen・Cubase) は、後ろに助詞などが来る位置までを 1 語に。
                // 大文字 1 字のすぐ後ろが助詞なら、その 1 字だけ (K + の罰金。Knob + あっきん にしない)
                if word_start && j - i == 1 {
                    let b = run.as_bytes();
                    let mut lower_end = j;
                    while lower_end < n && b[lower_end].is_ascii_lowercase() { lower_end += 1; }
                    let suffixes = japanese_suffixes.get_or_init(|| japanese_suffixes_for(run));
                    // 2026-12-28: 頭だけ大文字の、かなとしても読める語 (Tanuki・Renasato + の)。大文字を挟む表の書き方 (YouTube) の途中では使わない
                    let camel = lower_end < n && ((lower_end + 1)..=n.min(i + 30)).any(|k| canonical_case(&lower[i..k]) == Some(&run[i..k]));
                    if !after_english && !camel {
                        let typing = lower_end == n && RUN_AT_END.get() && !FINISHING.get();
                        let known = |w: &str| words().set.contains(w) || (w.len() >= 3 && (words().context.contains(w) || learned_english(w)));
                        if let Some(k) = capital_word_end(&lower, i, lower_end, typing, known) {
                            // 頭の 1 字を外した所から始まる、優先する英単語 (点 -100) に負けない値
                            relax_fine(k, -150 - (k - i) as i64, TokenKind::English, &mut cost, &mut from);
                            if k < lower_end || lower_end == n { continue; }
                        }
                    }
                    // 知っている語 (3 文字以上) のすぐ後ろが助詞か入力の切れ目なら (Code + に、React + と、Snow)、その読みを優先して以下の規則は使わない
                    // 2 文字の語は母音の無いもの (Hz) だけ (de・no のような外国語の語を知っている語に数えない)
                    // 英語の辞書と文脈用の単語表だけで判定する (スペイン語の cabo・cuba を知っている語に数えない)
                    let known_at = |k: usize| {
                        let w = &lower[i..k];
                        (words().set.contains(w) || words().context.contains(w) || learned_english(w)) && !learned_kana(w)
                            && (k - i >= 3 || !w.bytes().any(is_vowel))
                    };
                    let known_stop = ((i + 2)..=lower_end.min(i + 20)).find(|&k| known_at(k)
                        && (k == n || (cap_boundary(&lower[k..]) && suffixes[k])));
                    // 2026-10-15: 大文字 1 字のすぐ後ろが助詞で日本語が続くなら、3 文字以下の知っている語 (ono・ode) より大文字 1 字を優先 (O + の反応・O + では)
                    let short_known_stop = known_stop.is_some_and(|k| k - i <= 3);
                    // 2026-12-02 (報告 22): 大文字 1 字 + 助詞 + 1 字の変数 (読めない子音) + 日本語 (Bnomkaime = B の m 回目) も、大文字 1 字だけ。
                    // 助詞のあとが読み切れない (m + k) ので上の決まりに当たらず、Bnom が 1 語になっていた。変数の前の切れ目は、かなとして読み切れる助詞の後ろ。
                    // 見る助詞は ん・か・よ・ね・て・わ・え のように語の一部になりやすいものを除く
                    let particle_variable = j < n && ["no", "wo", "ga", "ni", "de", "to", "mo", "ha", "he", "ya"].iter().any(|p| {
                        let q = j + p.len();
                        lower[j..].starts_with(p) && q + 1 < n && b[q].is_ascii_lowercase() && !is_vowel(b[q]) && b[q] != b'n' && b[q] != b'y'
                            && !is_vowel(b[q + 1]) && b[q + 1] != b'y' && b[q + 1] != b[q] && suffixes[q + 1]
                    });
                    if (known_stop.is_none() || short_known_stop) && j < n && ((cap_boundary(&lower[j..]) && suffixes[j]) || particle_variable) {
                        relax(j, -3, TokenKind::English, &mut cost, &mut from);
                    }
                    // 2026-10-15: 元素記号 (大文字 1 字か、大文字＋小文字の 2 字) を助詞でつなぐ形 (H + と + O・Na + と + Cl・Fe + と + Cu・H + も + O) は、
                    // 元素記号と助詞で切る。助詞のすぐ後ろが元素記号の形のときだけ (Nagasaki を Na + がさき、MotoGP を Mo + と + GP にしない)
                    for symbol_len in [1usize, 2] {
                        let e = i + symbol_len;
                        if e >= n || (symbol_len == 2 && !(b[i + 1].is_ascii_lowercase() && ELEMENT_SYMBOLS.contains(&&run[i..e]))) { continue; }
                        if let Some(particle) = PAIR_PARTICLES.iter().find(|p| lower[e..].starts_with(*p)) {
                            let after = e + particle.len();
                            // 助詞の後ろも元素記号の形 (大文字 1 字か、大文字＋小文字)。大文字が 2 つ続く略語 (MotoGP の GP) なら使わない
                            let next_is_symbol = after < n && b[after].is_ascii_uppercase() && !(after + 1 < n && b[after + 1].is_ascii_uppercase());
                            if next_is_symbol && b[e..after].iter().all(|c| c.is_ascii_lowercase()) {
                                relax(e, -3, TokenKind::English, &mut cost, &mut from);
                            }
                        }
                    }
                    // 読めない文字の直後で、残りが子音から日本語として読める最初の位置 (Pixiv|版、Yandex|しかない)。残りが 3 文字以上のときだけ
                    let first_readable = ((i + 2)..lower_end.min(i + 9)).find(|&k| suffixes[k]);
                    // 大文字が音節の頭 (Cu・De・Fu) なら語の一部なので、読める続き (Cubase の ubase) も 6 文字まで語に含める。
                    // 頭文字として置かれた大文字 (A + ランク、T + シャツ、K + の) は、読める続きを飲み込まない
                    let cap_syllable = j < n && !is_vowel(lower.as_bytes()[i]) && is_vowel(lower.as_bytes()[j]) && is_syllable(&lower[i..j + 1]);
                    let readable_limit = if cap_syllable { 6 } else { 0 };
                    // 知っている語のあとが日本語として読めるとき: 5 文字以上の語 (Video・Unity) ならその読みを優先し、
                    // 知らない語はその語より短く切らない (Markdow|ni にしない)。3 文字以上の語のあとに 3 文字以上の日本語 (Dot|kara) なら丸ごとにしない
                    // 知っている語 (3 文字以上) のあとが日本語として読めるなら (Bot + おやぶん、Uber + しとる)、知らない語の規則は使わない
                    let known_readable = ((i + 2)..=lower_end.min(i + 20)).any(|k| known_at(k) && (k == n || suffixes[k]));
                    // 続きのどこかで助詞から日本語が読めるなら、入力の最後まで丸ごと 1 語にはしない (Hz + する)
                    let inner_boundary = ((i + 2)..n).any(|p| cap_boundary(&lower[p..]) && suffixes[p]);
                    // 語の途中の大文字 (TikTok の 2 つ目の T) では使わない (英字の直後は、知っている語として丸ごと読むほうに任せる)
                    for k in (i + 2)..=lower_end.min(i + 8) {
                        // 2026-12-02 (報告 22): 大文字 1 字 + 助詞 + 1 字の変数 の形 (Bnomkaime) では、助詞を飲み込んだ知らない語 (Bnom) を作らない
                        if known_stop.is_some() || known_readable || after_english || particle_variable { break; }
                        if known_at(k) { continue; }
                        // 音節の途中では切らない (W + s|やほ にしない)
                        if k < n && !is_vowel(lower.as_bytes()[k - 1]) && SYLLABLES.iter().any(|syl| syl.len() > 1 && lower[k - 1..].starts_with(syl)) { continue; }
                        let tail = &lower[i + 1..k];
                        let limit = if k == n && RUN_BEFORE_DIGIT.get() { readable_limit.max(4) } else { readable_limit };
                        // n 1 つで終わる敬称 (kun・san) の直後が母音か y なら敬称ではない (Bhuzo + kuno = くの)
                        let honorific = k < n && suffixes[k] && ["sann", "san", "kunn", "kun", "tyann", "chann", "chan", "sama"].iter().any(|h| {
                            lower[k..].starts_with(h) && !(h.ends_with('n') && !h.ends_with("nn")
                                && lower.as_bytes().get(k + h.len()).is_some_and(|&c| is_vowel(c) || c == b'y'))
                        });
                        if native_romaji_readable(tail, false) && tail.len() > limit && !(honorific && tail.len() <= 4) { continue; }
                        let at_boundary = k < n && cap_boundary(&lower[k..]) && suffixes[k];
                        let at_first_readable = k < n && k >= i + 3 && first_readable == Some(k) && n - k >= 3 && !native_romaji_readable(tail, false)
                            && !is_vowel(lower.as_bytes()[k]) && lower.as_bytes()[k] != b'n' && lower.as_bytes()[k] != lower.as_bytes()[k - 1];
                        // 小文字の続きが大文字の直前で終わる (Mobius|P様)
                        let at_camel = k < n && k == lower_end && k >= i + 3 && b[k].is_ascii_uppercase();
                        let ok = if k < n {
                            at_boundary || at_first_readable || at_camel
                        } else {
                            k >= i + 3 && (FINISHING.get() || !RUN_AT_END.get()) && tail.len() <= 6 && !cap_boundary(tail) && !inner_boundary
                        };
                        if ok {
                            // 助詞の手前で切る候補 (Svelte|です) を、読めない文字の直後で切る候補 (Svel|てです) より優先する。
                            // ただし読めない文字のあとの読める部分を多く飲み込む候補は不利に (Pixivbann|の より Pixiv|版)
                            let last_unreadable = (i + 1..k).rev().find(|&p| !suffixes[p] && suffixes[p + 1]).map_or(i, |p| p);
                            let swallowed = if !native_romaji_readable(tail, false) { (k - last_unreadable - 1) as i64 } else { 0 };
                            // 境目が弱い助詞 (や・か・から・さん …) なら不利に (Yandexsi|か より Yandex|しかない)
                            let weak = at_boundary && !STRONG_BOUNDARY.iter().any(|b| lower[k..].starts_with(b));
                            let shape = if at_boundary || at_camel { 20 * swallowed + if weak { 25 } else { 0 } } else { 35 };
                            // 長さによらずほぼ一定 (短いほうを少しだけ優先)。長いほど安くすると日本語の助詞の位置まで伸びる (Figmadenippon)。
                            // 後ろが記号 (Example.config) なら語全体を優先
                            let whole = if k == n && !RUN_AT_END.get() { -50 } else { 0 };
                            // 知っている語 (大文字始まりは -長さ/100 ほど) よりは少し有利、ほかの読み (読めない文字 3〜300) よりはずっと安い
                            relax_fine(k, -100 + (k - i) as i64 + whole + shape, TokenKind::English, &mut cost, &mut from);
                        }
                    }
                }
                if word_start {
                    let b = run.as_bytes();
                    let mut e = j;
                    loop {
                        let mut l = e;
                        while l < n && b[l].is_ascii_lowercase() && l - e < 3 { l += 1; }
                        let mut u = l;
                        while u < n && b[u].is_ascii_uppercase() { u += 1; }
                        let middle = &lower[e..l];
                        if l == e || l - e > 2 || u == l || PARTICLES.contains(&middle) { break; }
                        e = u;
                    }
                    // 表記直しの表に、その先まで続く語 (McAfee) があるときは使わない (表の語のほうでまとめる)
                    let last_cap_continues = e < n && b[e].is_ascii_lowercase()
                        && ((e + 1)..=n.min(i + 30)).any(|k| canonical_case(&lower[i..k]) == Some(&run[i..k]));
                    if e > j && !last_cap_continues {
                        relax_fine(e, -((e - i) as i64), TokenKind::English, &mut cost, &mut from);
                    }
                }
                for k in (i + 2)..=n.min(i + 30) {
                    let w = &lower[i..k];
                    if k > j && (!word_start || j - i >= 2) {
                        let exact = canonical_case(w) == Some(&run[i..k]);
                        let plural = word_start && k == n && k == j + 1 && run.as_bytes()[j] == b's';
                        let short_known = word_start && k - j <= 2 && run.as_bytes()[j..k].iter().all(|c| c.is_ascii_lowercase())
                            && (words().set.contains(w) || words().context.contains(w)) && !cap_boundary(&lower[j..])
                            && lower[j..k].bytes().any(|b| !is_vowel(b))
                            && !(k < n && !is_vowel(lower.as_bytes()[k - 1]) && SYLLABLES.iter().any(|syl| syl.len() > 1 && lower[k - 1..].starts_with(syl)));
                        // 小文字の e・s が 1 字だけ付いた略語 (PCIe・PDFs) で、後ろが子音から始まり音節を割らないとき
                        // s から英単語が始まるなら (LM + studio) 使わない
                        // e も同じ (OS + 選び、OSe にしない)
                        let english_follows = (j + 3..=n.min(j + 20)).any(|e| is_detection_word(&lower[j..e], e == n));
                        let caps_suffix = word_start && k == j + 1 && matches!(run.as_bytes()[j], b'e' | b's') && !english_follows
                            && ((k == n && (RUN_AT_END.get() || RUN_BEFORE_DIGIT.get())) || (k < n && !is_vowel(lower.as_bytes()[k])
                                && !SYLLABLES.iter().any(|syl| syl.len() > 1 && lower[j..].starts_with(syl))));
                        if (caps_suffix || exact) && !plural && !short_known {
                            relax_fine(k, -((k - i) as i64), TokenKind::English, &mut cost, &mut from);
                            continue;
                        }
                        if !exact && !plural && !short_known { continue; }
                    }
                    // 英語以外の単語表の語 (Une・Aki) は使わない。2 文字はローマ字として読めないものだけ (Ai = あい にしない)。
                    // ただしこの 2 つの制限は母音の大文字 (A + 以上、U + ネクスト) のときだけ。子音の大文字 + 母音 (Go・Be・Fi・Hito・Memoria) は
                    // 大文字 1 字だけを英字にすると音節が割れる (G + お) ので、前と同じく外国語の単語表の語も 2 文字の語も使う
                    let cap_mora = j - i == 1 && !is_vowel(lower.as_bytes()[i]) && is_vowel(lower.as_bytes()[j]);
                    // 2026-11-01: 分野の略語は、大文字で打った頭の続きとしては表記どおりのときだけ (CDmada の CDma を CDMA・Cmat の Cma を CMA にしない)
                    let domain_case_ok = domain_abbreviation_form(w).is_none_or(|form| form == &run[i..k]);
                    let english_known = (words().set.contains(w) || (words().context.contains(w) && domain_case_ok) || learned_english(w) || session_english(w)
                        || (cap_mora && is_word(w))) && !learned_kana(w);
                    let before_particle = k < n && cap_boundary(&lower[k..]) && japanese_suffixes.get_or_init(|| japanese_suffixes_for(run))[k];
                    let known = english_known && (k - i >= 3 || cap_mora || !native_romaji_readable(w, false) || (k == n && !RUN_AT_END.get()) || before_particle);
                    let prefix = k == n && RUN_AT_END.get() && run.as_bytes()[i + 1..k].iter().all(|c| c.is_ascii_lowercase())
                        && (is_word_prefix(w) || context_word_prefix(w));
                    // A short initial must not consume half of the following kana syllable (T + syatu).
                    let kana_after_initial = k - i == 2 && k < n && run[i + 1..].len() >= 4
                        && native_romaji_readable(&run[i + 1..], false)
                        && SYLLABLES.iter().chain(SMALL_KANA.iter())
                            .any(|syl| syl.len() > 1 && run[i + 1..].starts_with(syl));
                    // 大文字の連続の途中で終わる語 (ASA の AS) は使わない (残りの A が後ろの sa と別の語にまとまる)
                    let inside_caps = k < j;
                    if (known || prefix) && !kana_after_initial && !inside_caps {
                        relax_fine(k, -((k - i) as i64) + extension_penalty(&lower, i, k), TokenKind::English, &mut cost, &mut from);
                    }
                }
            }
            // 2026-10-13: 小文字 1 字のすぐ後ろが大文字なら 1 語 (eSIM・iOS・eGPU、表記直しの表の iPad・iPhone)
            if run.as_bytes()[i].is_ascii_lowercase() && i + 1 < n && run.as_bytes()[i + 1].is_ascii_uppercase() {
                let mut j = i + 1;
                while j < n && run.as_bytes()[j].is_ascii_uppercase() {
                    j += 1;
                }
                // 日本語の語末の母音 (atarasii + MMD、yoi + AI) を取らないよう、表に無い語は打ち始めだけ
                // お・あ・う は日本語の接頭語 (おGPU) なので除く (iOS・eSIM・vLLM は残す)
                if i == 0 && j - (i + 1) >= 2 && !matches!(run.as_bytes()[i], b'o' | b'a' | b'u') {
                    relax(j, -1, TokenKind::English, &mut cost, &mut from);
                }
                // 2026-10-21: 大文字で終わる表の語 (iOS・iPadOS) も (前は j + 1 からで、がiOS が が + い + OS に割れていた)
                // 2026-10-29: 社名・製品名の表にしか無い表記 (iWeb・iChat・cPanel。97 語) は、並びの頭か、前が母音 (音の切れ目) のときだけ。
                // 前が子音だと頭の小文字はその音の母音 (tocuni + Web の ni の i) で、iWeb を取って残りの n と合わせ とcuniWeb になっていた
                // (B の手間 10-29。0.1.0 には社名の表が無かった)。10-25 の「社名の表にしか無い語は語の途中では使わない」と同じ考え
                let left_fits = i == 0 || is_vowel(lower.as_bytes()[i - 1]);
                for k in j..=n.min(i + 30) {
                    if canonical_case(&lower[i..k]) == Some(&run[i..k]) && (left_fits || !words().brands.contains(&lower[i..k])) {
                        relax_fine(k, -((k - i) as i64) * 100, TokenKind::English, &mut cost, &mut from);
                    }
                }
            }
            // 2026-10-13: 入力の末尾の w 1 つ (母音の後ろ。ですよねw) も草の w。打ち終えたときに前の音節と英単語 (new・row) にしない
            // 2026-11-27: ただし、並びの終わりまで届く 5 字以上の表の英単語 (window・shadow・tomorrow) が音の切れ目から始まるときは使わない
            // (前は、前がローマ字として読める …ow の語が、うぃんど + w のように かな と草の w に割れていた)
            if FINISHING.get() && RUN_AT_END.get() && i + 1 == n && lower.as_bytes()[i] == b'w' && i > 0 && is_vowel(lower.as_bytes()[i - 1])
                && !long_word_reaches_end(&lower, is_lexicon_word) {
                relax(n, -1, TokenKind::English, &mut cost, &mut from);
            }
            // 2026-10-13: w の連打 (草) は英字。後ろが母音なら わ行 の促音かもしれないので除く
            if lower.as_bytes()[i] == b'w' && (i == 0 || lower.as_bytes()[i - 1] != b'w') {
                let end = i + lower.as_bytes()[i..].iter().take_while(|&&b| b == b'w').count();
                if end - i >= 2 && (end == n || !is_vowel(lower.as_bytes()[end])) && run.as_bytes()[i..end].iter().all(|b| b.is_ascii_lowercase()) {
                    relax(end, -1, TokenKind::English, &mut cost, &mut from);
                }
            }
            // 2026-10-13: 母音を含まない子音の並び (dm・md・km・sns・hz) は、促音や 1 字ずつの読めない文字より、1 語の英字として読む
            // 母音を含まない入力全体 (qzxqzx・wsl) には効かせない (日本語の中に混ざった略語のための規則。知らない語の学習を妨げない)
            if run.as_bytes()[i].is_ascii_lowercase() && !is_vowel(run.as_bytes()[i]) && run.as_bytes()[i] != b'n' && lower.bytes().any(is_vowel) {
                let mut end = i;
                // y は英語では母音のように働く (type・sync) ので、子音の並びはその手前で止める (keltype = ke + l + type)
                while end < n && run.as_bytes()[end].is_ascii_lowercase() && !is_vowel(run.as_bytes()[end]) && run.as_bytes()[end] != b'y' && end - i < 8 {
                    end += 1;
                }
                for e in (i + 2)..=end {
                    if lower.as_bytes()[i..e].iter().all(|&b| b == lower.as_bytes()[i]) { continue; }
                    relax(e, 3, TokenKind::English, &mut cost, &mut from);
                }
            }
            // 2026-10-23: 単語表に無い小文字の語で、頭のほうにローマ字として読めない並びがあるもの (dynabook の dy、kyndryl の ky、
            // lynx の ly、mozc の zc)。読めない文字を 1 字ずつ残すと、間の読める音節がかなになり、後ろの英単語だけが英字になっていた (dyなbook・これhadyな)。
            // 読めない並びから語の切れ目 (助詞の手前・読めない文字のすぐ後ろで残りが日本語として読める所・並びの終わり) までを 1 語の英字にする。
            // 読めるかどうかは変換のローマ字表で見る (l・x の小書き・てゅ も読める)。コストは知っている語 (1) より高く、読めない文字 1 字 (3) より安い 2。
            // 読めない並びの前の読める音節: 並びの頭ならそのまま含める (argocd・mozc)。それ以外では、子音で始まる助詞でない 1 音節で、
            // 読めない並びが英単語の頭にならないときだけ (kinou + bitbucket・dagster は含め、kara + dynabook の ra は含めない)。母音の音節は含めない
            // (kino + udynabook にしない。日本語の語は母音で終わることが多い。absorb_unreadable と同じ)。
            // 読めない文字のあとの読める続きを飲み込むほど少し高く。母音も y も無い入力全体 (tsmc だけ) には効かせない (上の子音の並びの規則と同じ)
            if unknown_word_rule() && run.as_bytes()[i].is_ascii_lowercase() && !protected_small_kana[i] && lower.bytes().any(|b| is_vowel(b) || b == b'y')
                && !table_readable.get_or_init(|| table_romaji_suffixes(&lower, RUN_AT_END.get() && !FINISHING.get()))[i] {
                // 読めない所は、読み切れた頭 (3 字まで) のすぐ後ろ 3 字以内 (keltype は ke のあと lt が ltu の打ちかけとして読めるので 5 字目)
                let window = n.min(i + 7);
                let (readable, head) = table_romaji_head(&lower[i..window], window < n || (RUN_AT_END.get() && !FINISHING.get()));
                if readable < window - i && head <= 3 && readable - head <= 3 {
                    // 2026-12-04 (a/anchor、案 C の 1): 語の切れ目の「後ろが読めるか」は、並びの終わりまででなく次の決め所まで
                    // (並び全体が英単語だけなら前のまま。english_whole)
                    let (suffixes, complete) = unknown_tables.get_or_init(|| if anchor_level() >= 1 && !english_whole { (
                        local_romaji_suffixes(&lower, RUN_AT_END.get() && !FINISHING.get()),
                        local_romaji_suffixes(&lower, false),
                    ) } else { (
                        native_romaji_suffixes(&lower, RUN_AT_END.get() && !FINISHING.get()),
                        native_romaji_suffixes(&lower, false),
                    ) });
                    // 2026-12-04 (a/anchor、案 C の 2 の (ii)): 略語の形のすぐ後ろの、英字の語の後ろによく来る かな (dl + 交換) は越えない
                    let abbreviation_anchor = if anchor_level() >= 1 && !english_whole { abbreviation_anchor_at(&lower, i, complete) } else { None };
                    let head_text = &lower[i..i + head];
                    let cluster = &lower[i + head..n.min(i + head + 3)];
                    let head_ok = head == 0 || i == 0
                        || (is_syllable(head_text) && !is_vowel(lower.as_bytes()[i]) && !PARTICLES.contains(&head_text) && !is_word_prefix(cluster)
                            // 2026-12-12 (案 C の段 2): 頭の音が錨の表の助詞の終わり (ほど の ど) なら取り込まない (助詞を ほ + ど… に割らない)
                            && !(anchor_particles_on() && particle_anchor_forms().iter().any(|p| !sokuon_particle(p) && p.len() >= head && lower[..i + head].ends_with(p))));
                    // 語は 3 字以上で、読めない所を含む (tuf + desu の f のように、語の終わりの打ちかけが後ろの字とつながらないものも含む)。
                    // 助詞の手前の切れ目は頭から見る (mo + zc + desu・tuf + desu の desu の前より先へ伸ばさない)。
                    // 残りが読める所の切れ目は 3 字目から (kd|di・dy|do・c|rio は読めない並びの途中なので切らない)
                    for k in (i + 1)..=n.min(i + 24) {
                        if !head_ok || !run.as_bytes()[k - 1].is_ascii_lowercase() { break; }
                        if abbreviation_anchor.is_some_and(|a| k > a) { break; }
                        let b = lower.as_bytes();
                        // 4 字以上の知っている英単語の途中 (vaultwar|den の warden) は語の切れ目にしない。その英単語が並びの終わりか助詞の手前まで
                        // 続き、切れ目の両側に 2 字以上あるときだけ (dydo|desu の odes は数えない)
                        let inside_word = || (i..k.saturating_sub(1)).any(|q| ((k + 2)..=n.min(q + 30)).any(|r| r - q >= 4 && is_lexicon_word(&lower[q..r])
                            && (r == n || (cap_boundary(&lower[r..]) && suffixes[r]))));
                        // 2026-12-05 (a/anchor、案 C の 1 の続き): 切れ目から並びの終わりまでが英単語だけに分けられる所 (down + to + this・search + and + its) は、
                        // 助詞に見える音 (to・ha) があっても切れ目にしない (英語の句。前は助詞で止めて to を と にし、英語の句の空白も入らなかった)
                        let boundary = k < n && cap_boundary(&lower[k..]) && suffixes[k] && !inside_word()
                            && !(anchor_level() >= 1 && !english_whole && english_words_to_end(&lower[k..]));
                        // 2026-12-12 (案 C の段 2): 錨の表の助詞 (ほど・くらい・ばかり …) の手前より先へは伸ばさない (前は CAP_BOUNDARY の語だけで、
                        // 副助詞を越えて 英字の語 + 助詞 + 英字の語 を 1 語にしていた)。切れ目の点の軽さ (+35 なし) は付けない (付けると、母音を抜いた
                        // かな の語の切れ端 (はんぶ + n + しか の b + nn) が、錨の手前で終わる英字の語として かな に勝った)
                        // 錨で止めるのは、その所をまたぐ表の英単語 (4 字以上) が無いときだけ (英語の句の途中の insurance の sura・句の終わりの語の da + 助詞 の no
                        // で止めて、英語の句を かな に割っていた。inside_word は語の後ろが並びの終わりか助詞のときだけ見るので、句の途中の語を見逃す)
                        let anchor_stop = anchor_particles_on() && !boundary && k < n && starts_with_particle_anchor(&lower[k..]) && suffixes[k] && !inside_word()
                            && !(k.saturating_sub(30)..k).any(|q| ((k + 1)..=n.min(q + 30)).any(|r| r - q >= 4 && is_lexicon_word(&lower[q..r])));
                        let readable_rest = k < n && k - i >= 3 && n - k >= 3 && complete[k] && !complete[k - 1] && !is_vowel(b[k]) && b[k] != b'n' && b[k] != b[k - 1];
                        let unreadable = readable < k - i || (k < n && table_romaji_head(&lower[i..k], false).1 < k - i);
                        // 2026-11-27: 頭の 1 音節 + 読めない子音 1 字で語が終わる形 (ta + y + が) は語にしない。かな + 1 字の英字 + 助詞
                        // (書いた + y + が・確認した + k + が) で、前の音節を巻き込んで 書い + tay + が にしていた。字は読めない字のまま残す
                        // (母音の抜けの直しの候補はそのまま出る)。頭の無い並び・読めない字が 2 字以上の並び (dagster・mozc) は今までどおり
                        // 2026-11-28: かなの読みの途中 (前の字が英字で、前の区切りがローマ字) か、並びの頭で頭が 2 音節以上 (inu + x + no) のときだけ。
                        // 並びの頭の 1 音節 (jazz・切り出した mad・mod) と、英単語や式のすぐ後ろ (github + mad・2^10 + mod) は今までどおり語にする
                        let kana_inside = if i == 0 { head_text.bytes().filter(|&c| is_vowel(c)).count() >= 2 }
                            else { !after_english && run.as_bytes()[i - 1].is_ascii_alphabetic() };
                        let lone_consonant = !anchor_drop_old() && kana_inside && head > 0 && k == i + head + 1 && (k == n || boundary);
                        if k - i >= 3 && unreadable && (k == n || boundary || readable_rest) && !protected_small_kana[k] && !learned_kana(&lower[i..k]) && !lone_consonant {
                            // 読めない文字のあとの読める続き。語の終わりが知っている英単語なら (kel + type の pe)、その語の一部なので数えない
                            let last_unreadable = (i..k).rev().find(|&p| !suffixes[p] && suffixes[p + 1]).unwrap_or(i);
                            let known_tail = (i..=last_unreadable + 1).any(|q| k - q >= 3 && is_lexicon_word(&lower[q..k]));
                            let swallowed = if known_tail { 0 } else { (k - last_unreadable - 1) as i64 };
                            let add = 200 + if head == 0 { 5 } else { 0 } + 20 * swallowed + if k == n || boundary { 0 } else { 35 };
                            relax_fine(k, add, TokenKind::English, &mut cost, &mut from);
                        }
                        // 助詞の手前より先へは伸ばさない。残りが読める所は候補にするだけで、その先の切れ目 (keltype + tte) とも比べる
                        if boundary || anchor_stop { break; }
                    }
                }
            }
            // 英単語 (3 文字以上)。末尾なら打ちかけ (英単語の頭) も認める。
            // 2026-10-13: 大文字の連続の途中 (MMDen の D) からは始めない
            let inside_caps = i > 0 && run.as_bytes()[i].is_ascii_uppercase() && run.as_bytes()[i - 1].is_ascii_uppercase();
            let context_left_fits = i == 0 || (!after_english && SHORT_TERM_BOUNDARY.contains(&&lower[from[i][0].0..i]));
            // 2026-12-26: 助詞でない かな の語のすぐ後ろか (拾った + bot)。かなの並びが 2 音以上のときだけ
            // (並びの頭の 1 音は、表に無い英字の語の頭のことが多い)。読めない字の後ろは除く
            let kana_left = i > 0 && !after_english && !from[i][0].2 && {
                let token = &lower[from[i][0].0..i];
                (is_syllable(token) || token.bytes().all(|c| c == b'n') || SHORT_TERM_BOUNDARY.iter().any(|p| lower[..i].ends_with(p))) && {
                    let (mut r, mut st, mut count) = (i, 0, 0);
                    while r > 0 && st == 0 {
                        let (start, state, unreadable) = from[r][st];
                        if !unreadable { count += 1; }
                        r = start;
                        st = state;
                    }
                    count >= 2
                }
            };
            // 2026-11-25: かなの切れ端のすぐ後ろから始まる英単語が、その切れ端の頭から始まる表の英単語 (4 字以上) の終わりをまたぐ区切りは、2/100 だけ割高に
            // (google + mo|me|n + two の two は moment の t から始まる)。表の長い英単語を、かなの切れ端と別の短い英単語に割らない。
            // 英単語どうしが隣り合う区切りの 1/100 (haniword + de + test のため) で、google + moment + を が google + も・め・ん + two に負けていた。
            // 切れ端の頭は、いちばん安い道 (ローマ字で終わる状態) をさかのぼった所
            let stretch_start = (!after_english && i > 0).then(|| {
                let (mut r, mut st) = (i, 0);
                while r > 0 && st == 0 {
                    let (start, state, _) = from[r][st];
                    r = start;
                    st = state;
                }
                r
            });
            let straddles = |j: usize| -> i64 {
                match stretch_start {
                    // 切れ端が助詞 (haniword + de + test の de) なら割高にしない (助詞 + 英単語 は和文の中の英単語の形)
                    Some(r) if r < i && !PARTICLES.contains(&&lower[r..i])
                        && ((i + 1)..=j).any(|b| b - r >= 4 && words().set.contains(&lower[r..b]) && !learned_kana(&lower[r..b])) => 2,
                    _ => 0,
                }
            };
            for j in (i + 3)..=n.min(i + 30) {
                if inside_caps { break; }
                let w = &lower[i..j];
                // 2026-10-29: l・x で打った小書き (no + lo = のぉ・do + lo = どぉ) は守るが、そこから始まる 4 字以上の表の英単語 (社名・文脈用の表の語は除く) が
                // 語の切れ目 (並びの終わり・助詞の前) まで届くなら英単語として探す (konosaitono + login + gamenn が の + ぉ + ぎん になっていた。表に入れても直らなかった)
                // 2026-10-31: 切れ目の後ろは、並びの終わりまでではなく、次の表の英単語の手前まで読めればよい (japanese_until_english。
                // 文の後ろに英単語があると (…ni + linux + no + zeizyakusei + de + critical) linux が li|nu|x のままだった)
                let unprotected = protected_small_kana[i] && !protected_small_kana[j] && w.len() >= 4 && is_lexicon_word(w) && {
                    let suffixes = japanese_suffixes.get_or_init(|| japanese_suffixes_for(run));
                    j == n || (cap_boundary(&lower[j..]) && japanese_until_english(&lower, j, suffixes))
                };
                // 2026-12-21: 表の英字の語 (社名・製品名の表だけの語は除く。文脈用の表だけの語 regex は入れる) の終わりの l・x と続きの頭が、前のかなとくっつかない
                // 小さい字の綴りに読める並び (tex + yori = te + xyo + ri・model + yori = mo + de + lyo + ri) は、続きが日本語として読めるなら、l・x を語の終わりにも
                // 読めるようにする (stray_small_kana_ends): まれな形の小さい字の守り (protected) で止めず、語の終わりの l・x の割高 (splits_small_tsu) も足さない。
                // 費用はほかの英字の語と同じ (優先にはしない)。確実な所だけ: 語は 4 字以上か表記の決まった語 (TeX)・優先の語、始まりは並びの頭か助詞のすぐ後ろ
                // (小さい字を多く打つ書き方の かな + ぃ・ぅ・ょ を、短い語 tax・sex・mix や語の途中の並びで英字にしない)
                let after_stray_small = j < n && !protected_small_kana[i] && stray_small_ends.get_or_init(|| stray_small_kana_ends(run))[j]
                    && (is_lexicon_word(w) || context_only_word(w, false))
                    && (w.len() >= 4 || canonical_case(w).is_some() || is_priority(w))
                    && (i == 0 || (VOWEL_HEAD_PARTICLES.iter().any(|p| lower[..i].ends_with(p)) && native_romaji_readable(&lower[..i], false)))
                    && (native_romaji_readable(&lower[j..], RUN_AT_END.get() && !FINISHING.get()) || {
                        let suffixes = japanese_suffixes.get_or_init(|| native_romaji_suffixes(run, false));
                        japanese_until_english(&lower, j, suffixes)
                    });
                if (protected_small_kana[i] || protected_small_kana[j]) && !unprotected && !after_stray_small { continue; }
                // 2026-10-15: 小文字のすぐ後ろに大文字が来る並び (H + toO の toO) は、表記直しの表にその形で載っている語 (JavaScript・iPhone) でなければ
                // 英単語として読まない (toO を too にして HtoO が英字のまま残っていた)
                let typed = &run[i..j];
                if typed.as_bytes().windows(2).any(|p| p[0].is_ascii_lowercase() && p[1].is_ascii_uppercase()) && canonical_case(w) != Some(typed) {
                    continue;
                }
                // Old automatic joins can have been learned as deliberate English.
                // Do not let an unlisted learned span replace explicit kana commands inside Japanese.
                let suspicious_learned = i >= 4 && learned_english(w) && !session_english(w)
                    && !words().set.contains(w) && !words().latin.contains(w)
                    && joined_small_kana[i..j].iter().any(|joined| *joined)
                    && sentence_romaji_readable(&run[..i], false);
                if (!suspicious_learned && (is_priority(w) || edge_priority_here(&lower, i, j)))
                    || (is_word(w) && n_split_english(&lower, i, j, style))
                    // 2026-12-12 (u1212 の型 (1)): 並びの頭の表の語 + 強い助詞 + 読めるかな で、頭の読みが日本語のよく使う語でないとき
                    || (i == 0 && !suspicious_learned && head_word_before_particle(run, &lower, j, anchor_local.get_or_init(|| local_romaji_suffixes(&lower, false)))) {
                    relax_fine(j, -100 + if after_stray_small { 0 } else { splits_small_tsu(&lower, i, j) }, TokenKind::English, &mut cost, &mut from);
                } else if is_detection_word(w, j == n) {
                    // 英語以外の単語表だけにある語 (uti・clon・ani) は不利に (英単語・日本語の読みに負けるように)
                    let latin_only = !words().set.contains(w) && !words().context.contains(w) && !learned_english(w) && !session_english(w);
                    // 2026-10-28: 社名・製品名の表にしか無い語が、前は並びの頭か助詞・後ろは並びの終わりか助詞で日本語が続く所に収まるなら、少しだけ安く。
                    // 頭の英単語 + ローマ字 (able + とん・lie + んわれ) と同点になり、ローマ字の側が勝っていた (koreha + ableton + desu。表の 10,060 語のうち 988 語が
                    // 単独なら 1 語なのに文の中で崩れていた。B の写経 10-28 の flexceed)。語の途中・英単語のすぐ後ろでは今までどおり (gst・RSov の件)
                    let brand_fits = words().brands.contains(w) && context_left_fits && {
                        let suffixes = japanese_suffixes.get_or_init(|| japanese_suffixes_for(run));
                        j == n || (cap_boundary(&lower[j..]) && suffixes[j])
                    };
                    // 2026-10-31: 表記が全部大文字の略語 (DNA・RNA・ATP) も、並びの頭か助詞のすぐ後ろなら 1/100 だけ安く。前の助詞の音を取り込んだ
                    // 英単語との同点 (ha + dna と had + na・no + dna と nod + na) で略語のほうを選ぶ (生物の文で DNA が 50 か所崩れていた)。
                    // 助詞のあとに限るのは、長い英単語の途中 (sonar + nado の rna) を選ばないため。略語から始まるもっと長い表の英単語 (prin → print・
                    // lan → land) と、略語の前後にまたがる表の英単語 (tomcats の mcat・fumigated の ted) があるときも使わない (打っている途中の英単語を割らない)
                    let known = |a: usize, b: usize| is_word(&lower[a..b]) || words().context.contains(&lower[a..b]);
                    let caps = !latin_only && context_left_fits && caps_abbreviation(w)
                        && !((j + 1)..=n.min(i + 30)).any(|k| known(i, k))
                        && !(i.saturating_sub(30)..i).any(|a| (j..=n.min(a + 30)).any(|b| b - a >= 3 && known(a, b)));
                    // 2026-11-25: かなの語の途中 (助詞でないローマ字の音節のすぐ後ろ) から始まる英単語は 1/100 だけ割高に。同じ英字を、助詞で終わるかなの語 +
                    // 後ろの短い英単語 (きょう + に + cos) と読む区切りと同点のとき、かなの語を割って切れ端 (きょ) を残す長い語 (社名の表の unicos) を選ばない
                    // (同点では前から始まる区切りを選ぶので、長い語が勝っていた)
                    // 2026-11-26: 長い語そのものが「かな + 助詞 + 短い表の英単語 (3 字以上)」と読める形 (unicos = う・に + cos) のときだけ。英語の句の中の語
                    // (down + to + this の this・media + today) まで割高にすると、短い語 (to・a・the) がかなの側に回って句の空白が崩れた (t160)
                    let mid_kana = i > 0 && !after_english && !context_left_fits
                        && ((i + 2)..j.saturating_sub(2)).any(|m| native_romaji_readable(&lower[i..m], false)
                            && SHORT_TERM_BOUNDARY.iter().any(|p| lower[i..m].ends_with(p))
                            && (is_detection_word(&lower[m..j], j == n) || words().context.contains(&lower[m..j])));
                    relax_fine(j, if latin_only { 150 } else if brand_fits || caps { 99 } else { 100 } + splits_tch(&lower, j) + if after_stray_small { 0 } else { splits_small_tsu(&lower, i, j) } + straddles(j)
                        + if mid_kana { 1 } else { 0 } + extension_penalty(&lower, i, j)
                        // 2026-12-26: い形容詞の い から始まる社名 (険し + ichat) は、い を外した残りも表の語なら 1 だけ割高に (険しい + chat)
                        + if !after_english && !context_left_fits && w.len() >= 4 && words().brands.contains(w) && adjective_tail(&lower, i)
                            && (words().set.contains(&w[1..]) || words().context.contains(&w[1..])) { 1 } else { 0 }
                        // 2026-12-11 (a/kanasplit): かなの途中から始まり、読める音を巻き込んで読めない 1 字で終わる表の英単語は、その字から始まる短い略語が
                        // 助詞 + 読めるかな 2 音以上と続く (略語が実際に競る) ときだけ、略語 (点 150) より 1 だけ高く
                        // (かなの語 + 略語 + 助詞 を、頭の 1 音 + 英単語 + 残りの音 に割っていた。競る略語が無い所 (imade + bug) は今までどおり)
                        // 2026-12-26: 読める かな + 子音 1 字の英単語 (も + p の mop・た + p の tap) も同じ (…も + pc + は を mop + ちゃ と読んでいた)
                        + if kana_split_fix() && !after_english && ((!context_left_fits && kana_swallowing_word(&lower, i, j))
                            || (i > 0 && !is_vowel(lower.as_bytes()[j - 1]) && native_romaji_readable(&lower[i..j - 1], false)))
                            && swallow_anchor(run, &lower, j - 1, anchor_local.get_or_init(|| local_romaji_suffixes(&lower, false))) { KANA_SWALLOW_PENALTY } else { 0 },
                        TokenKind::English, &mut cost, &mut from);
                } else if (context_left_fits || kana_left) && context_only_word(w, j == n)
                    // 2026-12-26: 助詞でない かな の後ろでは、日本語の文の中によく書かれる語だけ (分野の略語は除く)。最後の 1 字が打ちかけの子音とも読める
                    // ところで入力が終わるとき (拾った + bot の ぼ + t) は、かな のままにする
                    && (context_left_fits || (domain_abbreviation_form(w).is_none() && written_in_japanese(w)
                        && (j < n || !(native_romaji_readable(w, true) || native_romaji_readable(&w[..w.len() - 1], false)) || adjective_tail(&lower, i - 1))
                        && !takes_kana(&lower, i, j)))
                    && {
                    // 2026-11-01: 打った字は小文字だけか、表記直しの表の表記どおり (CDmada の CDma を分野の略語 CDMA にしない)。
                    // 分野の略語は、最後の字から次の音節が始まる所 (c 行で打った ca + gya + ku の cag + ya) では使わない
                    let typed = &run[i..j];
                    (typed.bytes().all(|b| b.is_ascii_lowercase()) || canonical_case(w) == Some(typed))
                        && !(domain_abbreviation_form(w).is_some() && SYLLABLES.iter().any(|syl| syl.len() >= 2 && lower[j - 1..].starts_with(syl)))
                } && {
                    let suffixes = japanese_suffixes.get_or_init(|| japanese_suffixes_for(run));
                    let fits = |e: usize| e == n || (cap_boundary(&lower[e..]) && suffixes[e]);
                    fits(j) && !((j + 1)..=n.min(i + 30)).any(|e| is_word(&lower[i..e]) && fits(e))
                } {
                    // 2026-10-25: 文脈用の表にしか無い読めない語は、語の切れ目に収まるときだけ知っている語と同じに (short_term_fits に近い考え):
                    // 前は 並びの頭・助詞、後ろは 並びの終わり・助詞で日本語が続く所 (bot + を が ぼ + two・bot + w + おつくる になっていた)。
                    // 語の途中 (adm + いんけんげん・n + vim) と英単語のすぐ後ろ (koreha + res の hares + tic) では使わない。
                    // 同じ所から始まる知っている語が切れ目まで届くなら、そちらに譲る (linode・pasmo)
                    // 2026-12-26: 助詞でない かな の後ろでは、かなだけの並びの後ろなら同じ点 (拾った + bot + を を 拾った + ぼ + two にしない)、ほかは 1 だけ割高に。
                    // 語が巻き込んだ音まで (静かな) が日本語の語なら、その音は語に入れない (静かな + two + も)
                    let japanese_until = |end: usize| kana_word_ends(&lower, end, 2) || (lower[..end].ends_with("na") && kana_word_ends(&lower, end - 2, 2));
                    let even = context_left_fits || (cost[i][0] == 0 && (j == n || SHORT_TERM_BOUNDARY.contains(&&lower[j..])
                        || !(native_romaji_readable(&w[..w.len() - 1], false) && japanese_until(j - 1))));
                    relax_fine(j, 100 + splits_tch(&lower, j) + if after_stray_small { 0 } else { splits_small_tsu(&lower, i, j) } + if even { 0 } else { 1 },
                        TokenKind::English, &mut cost, &mut from);
                } else if j == n && RUN_AT_END.get() && is_word_prefix(w) && !(i == 0 && leading_sokuon_kana(w)) {
                    // 2026-10-13: 語の頭でしかないもの (rha = rhapsody の頭) は、語として読める区切り (user + は) と並んだら負けるように
                    relax(j, 2, TokenKind::English, &mut cost, &mut from);
                }
            }
            // 2026-10-13: ローマ字として読めない 2 文字の英単語 (or・at・if・of・up) は英語に (o+r の r が読めない文字として残るより安く)
            // 2026-10-31: 2 文字の単位・記号 (kg・km・mL・Hz・pH) も。かなのすぐ後ろ (sonnnakgdesu) で前の な を巻き込んだ表に無い語 (nakg) にしていた。
            // 表に無い略語の一部 (nmr の nm・ims の ms・aml の ml・kyuumri の um) を切り出さないよう、単位として読んでよい形 (unit_word_shape) で、
            // 後ろが並びの終わりか子音で始まる音で、前が 1 字だけの母音 (a + ml・i + ms) でないときだけ
            // 2026-12-05 (a/anchor、案 C の錨の続き): 段 1 からは英単語のすぐ後ろでも入り、略語の錨 (google + os + は + 速い) のときだけ略語にする
            // (前は錨の条件が英単語のすぐ後ろなのに、この中は英単語のすぐ後ろでないときだけで、錨が一度も効いていなかった)
            if (!after_english || (anchor_level() >= 1 && !english_whole)) && i + 2 <= n && run.as_bytes()[i..i + 2].iter().all(|b| b.is_ascii_lowercase()) {
                let w2 = &lower[i..i + 2];
                let lone_vowel_before = i >= 1 && is_vowel(lower.as_bytes()[i - 1]) && (i == 1 || is_vowel(lower.as_bytes()[i - 2]));
                // 後ろは子音で始まる音 (母音の前の子音は次の音の頭: kban = k + ばん・mgi)。単位の 2 字目からの綴り (ms + hita の shi) を割らない
                let unit2 = QUANTITY_UNITS.iter().chain(LETTER_UNITS).any(|u| u.eq_ignore_ascii_case(w2)) && unit_word_shape(w2)
                    && !lone_vowel_before && (i + 2 == n || (!is_vowel(lower.as_bytes()[i + 2]) && SYLLABLES.iter().any(|syl| lower[i + 2..].starts_with(syl))))
                    && !SYLLABLES.iter().any(|syl| syl.len() >= 2 && lower[i + 1..].starts_with(syl));
                if !after_english && (TWO_LETTER_DP.contains(&w2) || unit2) && !native_romaji_readable(w2, false) && !learned_kana(w2) {
                    // 2026-12-12 (a/kanasplit): かなの途中から始まり、読める音 (そう の う) を巻き込んで読めない 1 字で終わる 2 字の英単語 (u + p) は、
                    // その字から始まる短い略語が助詞 + 読めるかな 2 音以上と続く (略語が実際に競る) ときだけ、略語 (点 150) より 1 だけ高く
                    // (同点では前から始まる区切りを選ぶので、かなの語 + 略語 + 助詞 が かなの頭 + up + 残りの音 になっていた)
                    let swallow = kana_split_fix() && !context_left_fits && kana_swallowing_word(&lower, i, i + 2)
                        && swallow_anchor(run, &lower, i + 1, anchor_local.get_or_init(|| local_romaji_suffixes(&lower, false)));
                    // 2026-12-28: この語から始まる長い英単語 (点 100・社名は 99) より、この語＋日本語 (ok + らいげつ) と読むほうがよい所では、長い語より 1 安く
                    let wins = !english_whole && short_word_wins(run, &lower, i, i + 2, anchor_local.get_or_init(|| local_romaji_suffixes(&lower, false)));
                    relax_fine(i + 2, if wins { SHORT_WORD_WINS } else { 150 } + splits_tch(&lower, i + 2) + if swallow { 1 } else { 0 }, TokenKind::English, &mut cost, &mut from);
                }
                // 2026-11-27: 2〜3 字の略語 (os・ux・eq、よく打つ分野の略語の表の ES・ER) も同じ値で英字に (o + s の s が読めない文字として残るより安く、
                // 促音 (itta の t) より高い)。ローマ字として読めるもの・音節の途中で切れるもの (et + su・es + a)・前が 1 字だけの母音のときは使わない。
                // 後ろは並びの終わりか、日本語として読める所だけ。表記は日本語にすき間なくつながるときだけ大文字 (japanese_context_case)
                for len in 2..=if anchor_drop_old() { 1 } else { SHORT_ABBREVIATION_MAX } {
                    let j = i + len;
                    if j > n || !run.as_bytes()[i..j].iter().all(|b| b.is_ascii_lowercase()) { continue; }
                    let w = &lower[i..j];
                    // 2026-12-11 (a/kanasplit): 前の母音がかなの語の終わり (そう・けい) なら「前が 1 字だけの母音」とみない
                    if TWO_LETTER_DP.contains(&w) || !short_abbreviation(w) || native_romaji_readable(w, false) || learned_kana(w)
                        || (lone_vowel_before && !vowel_ends_kana_word(&lower, i, j) && !adjective_tail(&lower, i - 1)) { continue; }
                    let b = lower.as_bytes();
                    // 2026-11-28: c + 母音で始まる語にも使わない。か・く・こ・せ・し を c で打つ人 (ca・cu・co・ce・ci) の文で、
                    // 訓令式の判定ではその音を読まないため、c で打った音 + 促音の重ね (catte = かって) が分野の略語の表の c + 母音 + 子音 の語になっていた
                    if b[i] == b'c' && is_vowel(b[i + 1]) { continue; }
                    // 2026-12-04 (a/anchor、案 C の錨): 英字の語のすぐ後ろの略語のあとが、助詞 + 次の決め所まで 2 音以上の読める かな なら
                    // (google + os + は + 速い)、略語の終わりの字と助詞で 1 音 (s + ha = しゃ) になっても略語で切る。前は o + しゃ と読み、
                    // 英字の語の後ろの略語を落としていた (表に 1 語である macos などは前から切れていた)
                    // 2026-12-11 (a/kanasplit): かなのすぐ後ろと並びの頭の略語にも同じ錨を使う (略語の終わりの字と助詞で 1 音 (c + ha = ちゃ) になる所で、
                    // かなの語 + 略語 + 助詞 + 読めるかな を、略語を外して読めない字を残す形にしていた)
                    let particle_anchor = anchor_level() >= 1 && (after_english || kana_split_fix()) && j < n && STRONG_BOUNDARY.iter().any(|p| lower[j..].starts_with(p) && {
                        let after = j + p.len();
                        after < n && anchor_local.get_or_init(|| local_romaji_suffixes(&lower, false))[after] && kana_morae(&lower, after, 2).len() >= 2
                    });
                    // 2026-12-26: かなのすぐ後ろの略語のあとが、ちょうど助詞 1 つで入力が終わるとき (広いけど + pc + は) も錨とみる (広いけ + dopc + は と読んでいた)
                    let particle_anchor = particle_anchor || (!after_english && STRONG_BOUNDARY.contains(&&lower[j..]));
                    if after_english && !particle_anchor { continue; }
                    if j < n && !particle_anchor && (is_vowel(b[j]) || b[j] == b'y' || SYLLABLES.iter().any(|syl| syl.len() >= 2 && lower[j - 1..].starts_with(syl))) { continue; }
                    let suffixes = japanese_suffixes.get_or_init(|| japanese_suffixes_for(run));
                    if j < n && !suffixes[j] { continue; }
                    // 表の 4 字以上の英単語の途中から始まる所でも使わない (その語が並びの終わりか日本語として読める所で終わるとき)。
                    // 医学の略語 TGA・TDE・TKI が regimen + t + ga の t から始まり、regiment + が を regime + ん + TGA と割っていた
                    // 2026-12-11 (a/kanasplit): ただし、その英単語がかなの途中から始まって読める音を巻き込み、終わりの読めない字がこの略語の頭で、
                    // 略語の後ろに錨 (助詞 + 読めるかな 2 音以上) があるとき (kana_swallowing_word) は除かない
                    // 2026-12-12: 略語に錨があるとき、語の終わりの字と後ろの字で 1 音になる (c + ha の ちゃ を割って終わる: 社名の表の upch) 表の語も見ない
                    if (i.saturating_sub(30)..i).any(|a| ((i + 1)..=n.min(a + 30)).any(|e| e - a >= 4 && (e == n || suffixes[e]) && words().set.contains(&lower[a..e])
                        && !(kana_split_fix() && particle_anchor && e == i + 1 && kana_swallowing_word(&lower, a, e))
                        && !(kana_split_fix() && particle_anchor && e < n && SYLLABLES.iter().any(|syl| syl.len() >= 2 && lower[e - 1..].starts_with(syl))))) { continue; }
                    // 2026-12-26: い形容詞の い から始まる略語 (険し + ip + ちゃ) は 1 だけ割高に (険しい + pc + は)
                    // 2026-12-28: 長い英単語より、この略語＋日本語 と読むほうがよい所では、長い語より安く (2 字の英単語と同じ)
                    let wins = !after_english && !english_whole && short_word_wins(run, &lower, i, j, anchor_local.get_or_init(|| local_romaji_suffixes(&lower, false)));
                    relax_fine(j, if wins { SHORT_WORD_WINS } else { 150 } + splits_tch(&lower, j) + if !after_english && adjective_tail(&lower, i) { 1 } else { 0 }, TokenKind::English, &mut cost, &mut from);
                }
            }
            // 読めない文字はそのまま (ほかの区切り方より真に安いときだけ「読めない文字」として残る)
            relax_mark(i + 1, 300, TokenKind::Romaji, true, &mut cost, &mut from);
        }
    }
    // 後ろからたどる。同じコストなら、最後の区切りが前から始まるほう (abiding 全体 > ローマ字の din+g。状態を分ける前と同じ選び方)、
    // それも同じならローマ字で終わるほう
    // 2026-10-25: ただし、英単語 + 助詞で終わる区切り (chat + を) と、かなのあとの英単語で終わる区切り (ちゃ + two) が同じコストなら、
    // 英単語 + 助詞のほう (chatwo・jetwo・chathe が ちゃtwo・じぇtwo・ちゃthe になっていた。並びの途中 chatwosuru は前から chat + を)。
    // 助詞の前の英単語のほうが前から始まるときだけ。同じ所から始まる英単語どうし (pasmo 全体 > pas + も) は長いほう
    // 2026-12-26: ただし、かなの後ろの長いほうが文脈用の表にしか無い語で、日本語の文の中では短いほうが多く書かれるなら、短いほう + 助詞
    // (それは + bot + は が それは + botha になっていた)。並びの頭 (botha だけを打ったとき) と英単語の後ろは長いほうのまま
    let particle_after_english = {
        let ((q, q_state, _), (p, p_state, _)) = (from[n][0], from[n][1]);
        q_state == 1 && SHORT_TERM_BOUNDARY.contains(&&lower[q..n]) && p > 0 && p_state == 0
            && (from[q][1].0 < p || (from[q][1].0 == p && context_only_word(&lower[p..n], true)
                && sorted_table_count(LATIN_JA, &lower[p..q]) > sorted_table_count(LATIN_JA, &lower[p..n])))
    };
    let mut tokens = vec![];
    let mut flags = vec![];
    let mut j = n;
    let mut s = match cost[n][1].cmp(&cost[n][0]) {
        std::cmp::Ordering::Less => 1,
        std::cmp::Ordering::Equal if from[n][1].0 < from[n][0].0 && !particle_after_english => 1,
        _ => 0,
    };
    while j > 0 {
        let (i, prev, unreadable) = from[j][s];
        let kind = if s == 1 { TokenKind::English } else { TokenKind::Romaji };
        tokens.push(Token { raw: run[i..j].to_string(), kind });
        flags.push(unreadable && j == i + 1);
        j = i;
        s = prev;
    }
    tokens.reverse();
    flags.reverse();
    (tokens, flags)
}

/// 2026-10-21: 訓令式・音ごとの推定の例外 (日本語に戻す) を確かめるときの比べ相手。ヘボン式の綴りと n 1 つの加点は外し、c 行の扱いだけ元のまま残す。
/// c 行はヘボン式でも訓令式でもないので、c 行のせいで英語になった語 (訓令式の人の code・cute) は日本語に戻さない
fn plain_style(style: Style) -> Style {
    let mut table = [0u8; ADAPTIVE.len()];
    for (k, (syl, _, _)) in ADAPTIVE.iter().enumerate() {
        if C_ROW.contains(syl) {
            // 訓令式の人は c 行を読まない (読めない文字の 3 より高い加点と同じ)
            table[k] = if style.kunrei_nn { 255 } else { style.adaptive.map_or(0, |t| t[k]) };
        }
    }
    Style { kunrei_nn: false, adaptive: Some(table) }
}

thread_local! {
    /// 上の例外を当てる語の長さの上限 (ベンチで比べるため。ふだんは制限なし)
    static EXCEPTION_MAX_LEN: std::cell::Cell<Option<usize>> = const { std::cell::Cell::new(None) };
}

/// すでに英字を含む小文字の並びで、先頭の表の語と、その後ろのかなの境目を見直す。
/// 読める日本語や、まだ続きうる長い英単語を守るため、区切り直す条件は通常の表引きより狭くする。
fn repair_leading_english_boundary(run: &str, style: Style, tokens: Vec<Token>) -> Vec<Token> {
    if anchor_level() < 1 || run.len() < 5 || !run.bytes().all(|b| b.is_ascii_lowercase()) {
        return tokens;
    }
    let Some(first_english) = tokens.iter().position(|t| t.kind == TokenKind::English) else {
        return tokens;
    };
    let english_start: usize = tokens[..first_english].iter().map(|t| t.raw.len()).sum();
    if english_start > 3 {
        return tokens;
    }

    let typing = RUN_AT_END.get() && !FINISHING.get();
    let known = |w: &str| is_word(w) || words().context.contains(w);
    let whole_word = known(run);
    if learned_kana(run) || (whole_word && (!typing || is_priority(run) || words().brands.contains(run)))
        || (!whole_word && typing && (is_word_prefix(run) || context_word_prefix(run))) {
        return tokens;
    }

    let first = 4.max(english_start + 1);
    let last = (run.len() - 1).min(30);
    let suffixes = std::cell::OnceCell::new();
    let fits = |end: usize| {
        let (word, tail) = run.split_at(end);
        // 母音だけの音から始まる切れ目を拾うと、かなの頭を取った長い英単語がまた勝つ。
        // 語末子音が 1 字だけ増えた表の語は、打鍵中だけかなの打ちかけとしても扱う。
        !is_vowel(run.as_bytes()[end]) && (!whole_word || (tail.len() == 1 && tail != "n" && is_syllable_prefix(tail)))
            && (typing || tail.bytes().any(is_vowel))
            && (words().set.contains(word) || words().context.contains(word) || is_priority(word))
            && !words().brands.contains(word) && !learned_kana(word)
            && suffixes.get_or_init(|| native_romaji_suffixes(run, typing))[end]
            && table_romaji_head(word, true).0 < end
    };
    let Some(mut end) = (first..=last).rev().find(|&end| fits(end)) else { return tokens; };
    if end > first && fits(end - 1) {
        let tail = &run[end - 1..];
        let short_boundary = cap_boundary(tail);
        let long_boundary = cap_boundary(&run[end..]);
        // 1 字戻すと sh などの音節の頭を回復できる場合、その頭をかなに残す。
        let syllable = (!long_boundary || short_boundary)
            && (SYLLABLES.iter().any(|syl| tail.starts_with(syl) && syl.bytes().any(is_vowel))
                || (typing && is_syllable_prefix(tail)));
        // 促音は、既存の境界の綴りに当たり、長い語の後ろには同じ証拠がない場合に戻す。
        let sokuon = run.as_bytes()[end - 1] == run.as_bytes()[end] && !long_boundary
            && (short_boundary || (typing && CAP_BOUNDARY.iter().any(|head| head.starts_with(tail))));
        if syllable || sokuon {
            end -= 1;
        }
    }
    // 1 字長い語も表にあり、その後ろが母音なら、段 3 と同じ点 (2 つの語と後ろのかなの、日本語の文の中の回数) で比べる
    if extension_score(run, 0, end + 1).is_some_and(|score| score < 0.0) {
        end += 1;
    }

    let old = &tokens[first_english];
    // 前の区切りの両側がどちらも表の英単語なら、境目は合っている (後ろの語を、終わりの子音と助詞で っ と読んでかなに戻さない)
    if known(&old.raw) && tokens.get(first_english + 1).is_some_and(|next| next.kind == TokenKind::English && next.raw.len() >= 4 && known(&next.raw)) {
        return tokens;
    }
    if english_start == 0 && ((old.raw.len() == end && tokens[1..].iter().all(|t| t.kind == TokenKind::Romaji))
        || (old.raw.len() > end && (words().brands.contains(&old.raw) || is_priority(&old.raw)
            || (old.raw.len() > end + 1 && known(&old.raw))))) {
        return tokens;
    }
    let mut at = 0;
    for token in &tokens {
        let next = at + token.raw.len();
        // すでに読めている音節の途中まで英単語を伸ばさない。
        if end <= next {
            if end < next && at < end && token.kind == TokenKind::Romaji {
                return tokens;
            }
            break;
        }
        at = next;
    }
    if table_romaji_suffixes(run, typing)[0] {
        return tokens;
    }
    let (repaired, unreadable) = segment_run_raw_with_prefix(run, style, end);
    if unreadable.iter().any(|&flag| flag) { return tokens; }
    LEADING_REPAIRED.set(true);
    repaired
}

thread_local! {
    /// 先頭の英単語の境目の見直し (repair_leading_english_boundary) をするか
    static LEADING_REPAIR: std::cell::Cell<bool> = const { std::cell::Cell::new(true) };
    /// その見直しで区切りが替わったか
    static LEADING_REPAIRED: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
}

/// 先頭の英単語の境目の見直しをしないで f を呼ぶ (f が途中で落ちても、見直しをする方に戻す)
fn without_leading_repair<T>(f: impl FnOnce() -> T) -> T {
    struct Restore(bool);
    impl Drop for Restore {
        fn drop(&mut self) { LEADING_REPAIR.set(self.0); }
    }
    let _restore = Restore(LEADING_REPAIR.replace(false));
    f()
}

/// 英字だけの連続 1 つを区切る
fn segment_run(run: &str, style: Style) -> Vec<Token> {
    let tokens = segment_run_unadjusted(run, style);
    if LEADING_REPAIR.get() { restore_th_dh(run, settle_vowel_boundary(run, style, repair_leading_english_boundary(run, style, tokens))) } else { tokens }
}

fn segment_run_unadjusted(run: &str, style: Style) -> Vec<Token> {
    let (tokens, flags) = segment_run_raw(run, style);
    // ん を nn と打つ人 (kunrei_nn・音ごとの推定で n 1 つに加点がある人) は n 1 つ + 子音 を英語のしるしにしているが、そのせいでだけ
    // 英語になった語 (pan・man の寄せ集めなど。長さは問わない。利用者専用の語・覚えた語・優先する語・大文字を含む語は除く) しか違いがなく、
    // n 1 つを ん と読めば全体がローマ字として読み切れるときは日本語を優先する (anpanmantyoko = アンパンマンチョコ、
    // tenpura = てんぷら、sinbun = しんぶん)
    if style.kunrei_nn || style.adaptive.is_some() {
        // 訓令式の規則 (n+子音、shi などのヘボン式の綴り) のせいで英語になった語 (ヘボン式として読むと英語にならない語) しか違いがなければ、
        // ヘボン式として読んだ区切りを使う (ashitahagoogledesagasu = 明日は google で さがす)
        let (plain, plain_flags) = segment_run_raw(run, plain_style(style));
        // 音ごとの推定 (auto) では、例外は 3 文字以下の語だけ (shin・font のように長い語は、その人がまず使わない綴りなら英語のまま)。
        // 2026-10-11 のベンチ (bench/adaptive_replay.txt): 日本語の文 3660 行を 4 通りの打ち方で流して誤検出 0 のまま、
        // 訓令式の人の英単語の検出率 0.78 → 0.96。設定で kunrei_nn を選んだ人は今までどおり長さを問わない (shinbun = しんぶん)
        let max_len = EXCEPTION_MAX_LEN.get().unwrap_or(if style.adaptive.is_some() { 3 } else { usize::MAX });
        let plain_english: HashSet<String> =
            plain.iter().filter(|t| t.kind == TokenKind::English).map(|t| t.raw.to_ascii_lowercase()).collect();
        // n で終わる英単語 + n + 母音 (mainni = main + に) は、n 1 つで ん と打つ読み方 (まいんに) に戻さない
        let lower_run = run.to_ascii_lowercase();
        let mut at = 0;
        let mut n_split = false;
        for t in &tokens {
            if t.kind == TokenKind::English && n_split_english(&lower_run, at, at + t.raw.len(), style) {
                n_split = true;
            }
            at += t.raw.len();
        }
        let extra: Vec<&Token> = tokens
            .iter()
            .filter(|t| t.kind == TokenKind::English && !plain_english.contains(&t.raw.to_ascii_lowercase()))
            .collect();
        // 2026-11-24: nn の人がこの並びの中ですでに n を 1 つ打ち忘れている (ヘボン式として読んだ区切りで、末尾の語より前に n 1 つ＋子音 の ん がある) なら、
        // 末尾の n も打ち忘れと見る。打ち方の記録は判断を傾けるだけで、ふだんと違う打ち方でも日本語として読める所は日本語に
        // (kantan = かんたん・sinbun = しんぶん。前は末尾の n で終わる英単語を日本語に戻さず、か・ん・tan になっていた。並びがその語だけの run・pan は英字のまま)
        let lapsed_n_before = |end: usize| {
            let mut at = 0;
            plain.iter().enumerate().any(|(k, t)| {
                let start = at;
                at += t.raw.len();
                start < end && t.kind == TokenKind::Romaji && t.raw.eq_ignore_ascii_case("n")
                    && plain.get(k + 1).and_then(|u| u.raw.bytes().next()).is_some_and(|c| {
                        let c = c.to_ascii_lowercase();
                        c.is_ascii_lowercase() && !is_vowel(c) && c != b'y' && c != b'n'
                    })
            })
        };
        // 利用者専用の英単語・覚えた語・優先する語・大文字を含む語は、訓令式の規則で英語になっていても例外にしない (anki = Anki)
        let only_short = !extra.is_empty()
            && extra.iter().all(|t| {
                let w = t.raw.to_ascii_lowercase();
                !learned_english(&w)
                    && !session_english(&w)
                    && !words().priority.contains(&w)
                    && !words().personal.contains(&w)
                    && t.raw.chars().all(|c| c.is_ascii_lowercase())
                    && t.raw.len() <= max_len
                    && !(FINISHING.get() && finishing_n_penalty(style) > 0 && run.ends_with(t.raw.as_str()) && w.ends_with('n') && !w.ends_with("nn")
                        && !(t.raw.len() <= 3 && lapsed_n_before(run.len() - t.raw.len())))
            });
        // ヘボン式の区切りも同じ所を英字にしているなら (vpn と vp、stage と stag)、日本語に戻す例外ではないので使わない
        let mut extra_spans = vec![];
        let mut at = 0;
        for t in &tokens {
            if t.kind == TokenKind::English && !plain_english.contains(&t.raw.to_ascii_lowercase()) { extra_spans.push((at, at + t.raw.len())); }
            at += t.raw.len();
        }
        let mut at = 0;
        let mut plain_overlaps = false;
        for t in &plain {
            let span = (at, at + t.raw.len());
            if t.kind == TokenKind::English && extra_spans.iter().any(|&(a, b)| span.0 < b && a < span.1) { plain_overlaps = true; }
            at += t.raw.len();
        }
        if only_short && !n_split && !plain_overlaps && !plain_flags.iter().any(|f| *f) {
            let plain = absorb_unreadable(plain, &plain_flags);
            return merge_case_terms(merge_latin_terms(join_before_english_by_lift(run, join_english_suffix(run, join_head_into_english(run, extend_vowel_head(run, extend_coined_word_in(run, split_rare_after_english_in(run, promote_readable_words(run, promote_before_suru(run, promote_short_terms(plain)))))))))));
        }
    }
    let tokens = absorb_unreadable(tokens, &flags);
    let tokens = promote_short_terms(tokens);
    // 2026-11-06 (英単語＋する): サ変の形のすぐ前の英単語 (release + する・commit + する) を英字に
    let tokens = promote_before_suru(run, tokens);
    // 2026-12-28: かなが日本語の語にならない英単語 + 助詞なしの日本語 (image + かえる) を英字に
    let tokens = promote_readable_words(run, tokens);
    // 2026-11-04 (仕事 11): 英単語 + 来にくい かな (powers + たげ) を、英単語 2 つ (power + stage) に分けられれば分ける
    let tokens = split_rare_after_english_in(run, tokens);
    // 2026-11-25: 表に無い造語 + 1 音節 (storm + ぺ) のすぐ後ろに日本語が続くなら、その音節も造語に含める
    let tokens = extend_coined_word_in(run, tokens);
    // 2026-12-03: 並びの頭の母音だけの かな + 子音で終わる英字のかたまり + 助詞 は、頭の母音も英字に (uu + id = uuid)
    let tokens = extend_vowel_head(run, tokens);
    // 2026-12-11: 並びの頭の母音 1 字 + 表の英単語 (長さを問わない)・読める英単語 + 読めない英単語 は、頭も英字に (e + wallet・name + space)
    let tokens = join_head_into_english(run, tokens);
    // 2026-12-28: c で始まる音のある読める英単語 (cider の型) + すぐ後ろの英単語 は、c で打たない人なら 1 語の英字に
    let tokens = join_c_head_into_english(run, tokens, style);
    // 2026-12-28: 表の英単語・名前 + 英語の語尾 (ese・ish) は、表に無くても 1 語の英字に
    let tokens = join_english_suffix(run, tokens);
    // 2026-12-18: 英字の語のすぐ前で かな に読んだ表の英単語が、2 語の表で強く結びつくなら英字に (home + gym・tile + art)
    let tokens = join_before_english_by_lift(run, tokens);
    // 隣り合うローマ字はまとめずに音節ごと (Backspace で 1 音節ずつ消すため) にしておく
    merge_case_terms(merge_latin_terms(tokens))
}

/// 2026-12-18 (英字の読み直しの前向き): 2 語の表の結びつきの線。P(錨|前の語) ÷ P(錨) の自然対数 × 1000 がこの値以上の組だけ読み直す
/// (693 = 2 倍)。試験のビルドでは AZK_REREAD_LIFT で替えられる
const REREAD_LIFT_LINE: u32 = 693;

fn reread_lift_line() -> u32 {
    static LINE: OnceLock<u32> = OnceLock::new();
    *LINE.get_or_init(|| test_env("AZK_REREAD_LIFT").and_then(|v| v.trim().parse().ok()).unwrap_or(REREAD_LIFT_LINE))
}

/// 2026-12-18 (英字の読み直しの前向き): w の全部が、助詞・助動詞 (PARTICLES・MIXED_AFTER・錨の表の助詞) の並びとして読めるか (made・demo・tomo)
fn particles_only(w: &str) -> bool {
    let n = w.len();
    let mut ok = vec![false; n + 1];
    ok[0] = true;
    for i in 0..n {
        if !ok[i] { continue; }
        for j in (i + 1)..=n {
            let p = &w[i..j];
            if PARTICLES.contains(&p) || MIXED_AFTER.contains(&p) || particle_anchor_forms().contains(p) { ok[j] = true; }
        }
    }
    ok[n]
}

/// 2026-12-18 (英字の読み直しの前向き、まとめ役 13:44): 英字の語 (錨) のすぐ前で かな に読んだ表の英単語 (home + gym・tile + art) を、
/// 2 語の表で錨と強く結びつくときだけ英字にする。全部そろうときだけ:
/// - 錨のすぐ前の、かな の区切りの境目から錨までの小文字の並び w (3 字以上) が判定の表の英単語
/// - w の左が切れ目: 並びの頭・英字の語のすぐ後ろ・助詞 (MIXED_BEFORE) の区切りのすぐ後ろ
/// - 2 語の表に (w, 錨) の組があり、結びつきが線 (reread_lift_line) 以上
/// - w が助詞・助動詞の並びだけで読めない (made・demo・tomo)
/// w は錨に近い所から探す。英字にした w を新しい錨として、もう 1 回だけ前を見る (1 つの錨から最大 2 語: windows + home + edition の home)。
/// join_head_into_english の (二) は、頭の読みが日本語のよく使う語 (ほめ) ならつながないが、ここは 2 語の表の結びつきで決める
fn join_before_english_by_lift(run: &str, tokens: Vec<Token>) -> Vec<Token> {
    if !reread_forward() || !tokens.iter().any(|t| t.kind == TokenKind::English) { return tokens; }
    let Some(table) = super::next_word::spell_tables().iter().find(|t| t.spell_language() == "en") else { return tokens };
    join_before_english_by_lift_with(run, tokens, table, reread_lift_line(), |w| is_word(w) && !learned_kana(w))
}

/// join_before_english_by_lift の中身。is_word は判定の表の英単語か (試験では語を渡す)
fn join_before_english_by_lift_with(run: &str, tokens: Vec<Token>, table: &dyn PhraseTable, line: u32, is_word: impl Fn(&str) -> bool) -> Vec<Token> {
    let mut tokens = tokens;
    let mut q = 1;
    while q < tokens.len() {
        if tokens[q].kind != TokenKind::English || tokens[q - 1].kind != TokenKind::Romaji { q += 1; continue; }
        let mut anchor = q;
        for _ in 0..2 {
            let Some(s) = join_one_before(run, &mut tokens, anchor, table, line, &is_word) else { break };
            // 錨の前の tokens[s..anchor] が 1 つの区切りになった
            q -= anchor - s - 1;
            anchor = s;
        }
        q += 1;
    }
    tokens
}

/// tokens[a] (英字の語) のすぐ前の かな の区切りから、読み直す語 w を探して英字の 1 区切りにする。した所の頭の番号を返す
fn join_one_before(run: &str, tokens: &mut Vec<Token>, a: usize, table: &dyn PhraseTable, line: u32, is_word: &dyn Fn(&str) -> bool) -> Option<usize> {
    if a == 0 || tokens[a - 1].kind != TokenKind::Romaji { return None; }
    let anchor_id = table.find(&tokens[a].raw.to_ascii_lowercase())?;
    let mut starts = Vec::with_capacity(a + 1);
    let mut at = 0;
    for t in &tokens[..=a] {
        starts.push(at);
        at += t.raw.len();
    }
    let end = starts[a];
    if end > run.len() { return None; }
    let first = (0..a).rev().take_while(|&x| tokens[x].kind == TokenKind::Romaji).last()?;
    for s in (first..a).rev() {
        let w = &run[starts[s]..end];
        if w.len() > 30 { break; }
        if w.len() < 3 || !w.bytes().all(|b| b.is_ascii_lowercase()) { continue; }
        let left = s == 0 || tokens[s - 1].kind == TokenKind::English || MIXED_BEFORE.contains(&tokens[s - 1].raw.to_ascii_lowercase().as_str());
        if !left || !is_word(w) || particles_only(w) { continue; }
        let Some(w_id) = table.find(w) else { continue };
        let Some(pair) = table.successors(w_id).get(&anchor_id).copied() else { continue };
        if table.uni(anchor_id) < pair.saturating_add(line) { continue; }
        let raw = w.to_string();
        tokens.drain(s..a);
        tokens.insert(s, Token { raw, kind: TokenKind::English });
        return Some(s);
    }
    None
}

fn merge_latin_terms(tokens: Vec<Token>) -> Vec<Token> {
    if words().latin.is_empty() { return tokens; }
    merge_latin_words(tokens, |word| words().latin.contains(word) && !learned_kana(word))
}

fn merge_latin_words(tokens: Vec<Token>, is_word: impl Fn(&str) -> bool) -> Vec<Token> {
    let mut out = Vec::with_capacity(tokens.len());
    let mut i = 0;
    while i < tokens.len() {
        let mut word = String::new();
        let mut english = false;
        let mut end = i + 1;
        for j in i..tokens.len() {
            word.push_str(&tokens[j].raw.to_ascii_lowercase());
            if word.len() > 30 { break; }
            english |= tokens[j].kind == TokenKind::English;
            let pending = FINISHING.get() && j + 1 == tokens.len() && word.len() >= 3 && tokens[j].raw != "n" && is_syllable_prefix(&tokens[j].raw);
            if j == i || (!english && !pending) || !is_word(&word) { continue; }
            // 2026-10-15: まとめた綴りの途中で小文字のあとに大文字が来る (to + O = toO) なら、語として打ったものではないのでまとめない (HtoO = H と O)
            let typed: String = tokens[i..=j].iter().map(|t| t.raw.as_str()).collect();
            if typed.as_bytes().windows(2).any(|p| p[0].is_ascii_lowercase() && p[1].is_ascii_uppercase()) { continue; }
            // 英字のすぐ後ろの助詞 (BBA + A + に) は外国語の語としてまとめない
            if tokens[j].kind == TokenKind::Romaji && PARTICLES.contains(&tokens[j].raw.to_ascii_lowercase().as_str())
                && tokens[i..j].iter().any(|t| t.kind == TokenKind::English) { continue; }
            // queso must not become que + そ, but never turn an all-kana word into Latin.
            let mut candidate = out.clone();
            candidate.push(Token { raw: word.clone(), kind: TokenKind::English });
            let index = candidate.len() - 1;
            candidate.extend(tokens[j + 1..].iter().cloned());
            if short_term_fits(&candidate, index) { end = j + 1; }
        }
        if end > i + 1 {
            out.push(Token { raw: tokens[i..end].iter().map(|t| t.raw.as_str()).collect(), kind: TokenKind::English });
        } else { out.push(tokens[i].clone()); }
        i = end;
    }
    out
}

fn merge_case_terms(tokens: Vec<Token>) -> Vec<Token> {
    merge_english_names(tokens, |name| canonical_case(name).is_some() && !learned_kana(name))
}

// Join only registered names; never pull neighboring Japanese syllables into a name.
fn merge_english_names(tokens: Vec<Token>, is_name: impl Fn(&str) -> bool) -> Vec<Token> {
    let mut out = Vec::with_capacity(tokens.len());
    let mut i = 0;
    while i < tokens.len() {
        let mut end = i + 1;
        if tokens[i].kind == TokenKind::English {
            let mut name = tokens[i].raw.to_ascii_lowercase();
            for j in i + 1..tokens.len() {
                if tokens[j].kind != TokenKind::English || name.len() + tokens[j].raw.len() > 30 {
                    break;
                }
                name.push_str(&tokens[j].raw.to_ascii_lowercase());
                if is_name(&name) {
                    end = j + 1;
                }
            }
        }
        if end == i + 1 {
            out.push(tokens[i].clone());
        } else {
            out.push(Token {
                raw: tokens[i..end].iter().map(|t| t.raw.as_str()).collect(),
                kind: TokenKind::English,
            });
        }
        i = end;
    }
    out
}

/// 文の切れ目になりやすい助詞などの音節。英単語の頭をさかのぼるときはここで止める
/// 2026-10-15: 元素記号 (2 字のもの)。H と O・Na と Cl のように助詞でつなぐ形を、元素記号と助詞で切るのに使う
const ELEMENT_SYMBOLS: &[&str] = &[
    "He", "Li", "Be", "Ne", "Na", "Mg", "Al", "Si", "Cl", "Ar", "Ca", "Sc", "Ti", "Cr", "Mn", "Fe", "Co", "Ni", "Cu", "Zn",
    "Ga", "Ge", "As", "Se", "Br", "Kr", "Rb", "Sr", "Zr", "Nb", "Mo", "Tc", "Ru", "Rh", "Pd", "Ag", "Cd", "In", "Sn", "Sb",
    "Te", "Xe", "Cs", "Ba", "La", "Ce", "Pr", "Nd", "Pm", "Sm", "Eu", "Gd", "Tb", "Dy", "Ho", "Er", "Tm", "Yb", "Lu", "Hf",
    "Ta", "Re", "Os", "Ir", "Pt", "Au", "Hg", "Tl", "Pb", "Bi", "Po", "At", "Rn", "Fr", "Ra", "Ac", "Th", "Pa", "Np", "Pu",
    "Am", "Cm",
];

/// 2026-10-15: 2 つの記号をつなぐ助詞 (H と O・A や B・C も D)
const PAIR_PARTICLES: &[&str] = &["to", "ya", "mo", "ka", "no", "ga", "wo", "ni", "de", "ha", "he"];

const PARTICLES: &[&str] = &[
    "ha", "ga", "wo", "no", "ni", "de", "to", "mo", "he", "ya", "ka", "yo", "ne", "te", "wa", "e", "nn", "n",
];

/// 2026-12-03: 並びの頭が母音だけの かな (u・uu・o・ai など、3 字まで) で、そのすぐ後ろの英字のかたまりが
/// 子音 (n・y 以外) で終わり、並びの終わりか助詞の前にあるなら、頭の母音も英字のかたまりに含める (uu + id = uuid・o + auth = oauth)。
/// 日本語のローマ字は ん のほかは子音で終わらず、母音だけの かな のすぐ後ろに英字のかたまりが続く形はまれ。英字のかたまりの手前を、母音で始まる音節まで
/// さかのぼらない決まり (absorb_unreadable) は、頭が子音の音節 (gu + id・uso + id) では今までどおり。
/// 2026-12-03 (まとめ役 01:30): 文の途中で使う語 (この uuid・ランダムな uuid) のため、並びの頭だけでなく、助詞 (VOWEL_HEAD_PARTICLES) のすぐ後ろも
/// 頭とみる。形容動詞の語尾の な (ランダムな) は助詞と区別がつかないので、入れるかは VOWEL_HEAD_AFTER_NA で決める
const VOWEL_HEAD_PARTICLES: &[&str] = &["no", "wo", "ga", "ni", "de", "to", "mo", "ha", "he", "ya"];
const VOWEL_HEAD_AFTER_NA: bool = true;

fn extend_vowel_head(run: &str, tokens: Vec<Token>) -> Vec<Token> {
    extend_vowel_head_checked(run, tokens, true, VOWEL_HEAD_AFTER_NA, |w| common_japanese_romaji(w, particle_head_line()))
}

/// 2026-12-11: 助詞のすぐ後ろの頭で、助詞と頭の母音をつないだ読みを見る線 (並びの頭の語と同じ -9.0。-8.0 との違いは、一般の文の
/// 母音の打ち落としの行などで、表に無い英字のかたまり (な + い + 語) を かな + 表の語 にする行が 9 行から 14 行に増えるだけで、悪くした行は無かった)。
/// 試験のビルドでは AZK_PARTICLE_HEAD_LINE で替えられる
const PARTICLE_HEAD_LINE: f32 = COMMON_READING_LINE;

fn particle_head_line() -> f32 {
    static LINE: OnceLock<f32> = OnceLock::new();
    *LINE.get_or_init(|| test_env("AZK_PARTICLE_HEAD_LINE").and_then(|v| v.parse().ok()).unwrap_or(PARTICLE_HEAD_LINE))
}

fn extend_vowel_head_with(run: &str, tokens: Vec<Token>, after_particles: bool, after_na: bool) -> Vec<Token> {
    extend_vowel_head_checked(run, tokens, after_particles, after_na, |_| false)
}

/// after_particles: 助詞のすぐ後ろも頭とみるか。after_na: な のすぐ後ろも頭とみるか (試験で両方を見る)。
/// common: 助詞と頭の母音をつないだローマ字 (mo + u = mou) が日本語のよく使う語か。そうなら助詞は語の一部 (もう・ない・はい) とみて、頭とみない (2026-12-11)
fn extend_vowel_head_checked(run: &str, tokens: Vec<Token>, after_particles: bool, after_na: bool, common: impl Fn(&str) -> bool) -> Vec<Token> {
    let vowels_only = |t: &Token| t.kind == TokenKind::Romaji && !t.raw.is_empty() && t.raw.bytes().all(|b| is_vowel(b.to_ascii_lowercase()));
    let head_at = |i: usize| i == 0 || (after_particles && tokens[i - 1].kind == TokenKind::Romaji && {
        let p = tokens[i - 1].raw.to_ascii_lowercase();
        (VOWEL_HEAD_PARTICLES.contains(&p.as_str()) || (after_na && p == "na")) && {
            let vowels: String = tokens[i..].iter().take_while(|t| vowels_only(t)).map(|t| t.raw.to_ascii_lowercase()).collect();
            !common(&format!("{p}{vowels}"))
        }
    });
    let mut joins: Vec<(usize, usize)> = vec![];
    let (mut i, mut at) = (0usize, 0usize);
    while i < tokens.len() {
        if head_at(i) {
            let k = tokens[i..].iter().take_while(|t| vowels_only(t)).count();
            let head_len: usize = tokens[i..i + k].iter().map(|t| t.raw.len()).sum();
            // 英字のかたまりは 4 字まで (id・auth のような語のかけら)。5 字以上 (dynabook・github) はそれだけで 1 語なので、前の母音を取り込まない
            // (kinou + dynabook の u は 昨日 の う。試験 unknown_words_with_unreadable_head)
            if k > 0 && i + k < tokens.len() && head_len <= 3 && tokens[i + k].kind == TokenKind::English && tokens[i + k].raw.len() <= 4 {
                let english = &tokens[i + k];
                let last = english.raw.as_bytes().last().map_or(b'a', |b| b.to_ascii_lowercase());
                let end = at + head_len + english.raw.len();
                if last.is_ascii_lowercase() && !is_vowel(last) && last != b'n' && last != b'y' && run.is_char_boundary(end) {
                    let rest = run[end..].to_ascii_lowercase();
                    if rest.is_empty() || cap_boundary(&rest) {
                        joins.push((i, i + k));
                        at = end;
                        i += k + 1;
                        continue;
                    }
                }
            }
        }
        at += tokens[i].raw.len();
        i += 1;
    }
    if joins.is_empty() { return tokens; }
    let mut out = vec![];
    let mut at = 0usize;
    let mut i = 0usize;
    for (start, english) in joins {
        while i < start { at += tokens[i].raw.len(); out.push(tokens[i].clone()); i += 1; }
        let len: usize = tokens[start..=english].iter().map(|t| t.raw.len()).sum();
        out.push(Token { raw: run[at..at + len].into(), kind: TokenKind::English });
        at += len;
        i = english + 1;
    }
    out.extend(tokens.into_iter().skip(i));
    out
}

/// 2026-12-11: 並びの頭の かな が、すぐ後ろの英字のかたまり (表の英単語) と 1 語になる 2 つの形で、頭の かな も英字に含める。
/// (一) 頭が母音 1 字だけ (a・i・u・e・o) なら、英単語の長さを問わない (e + wallet・e + reader)。extend_vowel_head は 4 字までのかたまりだけを見るので、
///      5 字以上の英単語の前の母音 1 字が かな に残っていた。頭が 2〜3 字の母音 (あい・あおい) は今までどおり 4 字まで (あおい + 英単語 のように日本語の語のことが多い)。
///      英単語が母音で始まるときは当てない (うえ + 英単語 が u + 母音で始まる英単語 に区切られた形で、頭は 2 字の母音の語のことがある)。
/// (二) 頭のローマ字として読める並びが、それだけで表の英単語 (3 字以上: name・base) で、すぐ後ろの英字のかたまりも表の英単語 (3 字以上で、ローマ字として
///      読めない: space・class) なら、つないで 1 語にする。表に無い 2 語の複合語で、読める側だけが かな に割れていた (なめ + space・ばせ + class)。
///      2026-12-11: 頭の読みが日本語としてよく使う語 (主辞書のその読みの値が COMMON_READING_LINE 以上: それ = sore・まで = made・きて = kite・
///      ほめ = home) ならつながない (それ + push を 1 語にしない。迷う形は打ち方に任せる)。
/// どちらも頭は並びの頭だけ (助詞のすぐ後ろの母音 1 字は、ない・はい・もう の終わりの音のことが多い。のため・をして のような かな の語も表の英単語に当たる)。
/// 英単語のあとは並びの終わりか助詞・する など (cap_boundary)。後ろの英単語が名前 (表記直しの表・社名・製品名の表で大文字の形を持つ語: github・python) なら
/// つながない (それ + github・え + python のように、前は日本語の語のことが多い)
fn join_head_into_english(run: &str, tokens: Vec<Token>) -> Vec<Token> {
    let (vowel, word) = head_join_parts();
    let is_name = |w: &str| canonical_case(w).is_some() || japanese_context_case(w).is_some();
    let common = |w: &str| common_japanese_romaji(w, COMMON_READING_LINE);
    let tokens = join_head_into_english_with(run, tokens, vowel, word, is_lexicon_word, is_name, common);
    // 2026-12-12 (u1212 の型): (二) を、並びの途中の助詞のすぐ後ろにも (−9 の線も同じ)
    if word && particle_join_on() { join_after_particle_into_english_with(run, tokens, is_lexicon_word, is_name, common) } else { tokens }
}

/// 2026-12-28: かなで読んだ並びの終わりが、c で始まる音 (ca・cu・co・ce・ci) を含む表の英単語 (4 字以上) で、すぐ後ろの英字のかたまりも表の英単語
/// (3 字以上で、ローマ字として読めない) なら、つないで 1 語にする。join_head_into_english の (二) は、頭の読みが日本語のよく使う語 (こで = code) なら
/// つながないが、か・く・こ・せ・し を c で打つ人は少ないので、c の綴りは英字の側の手がかりになる。c でも打つ人 (types_c) の語はつながない。
/// 語の前は、並びの頭・英字の語のすぐ後ろ・日本語の語の終わり。後ろの英単語のあとは並びの終わりか助詞・する など (cap_boundary)
fn join_c_head_into_english(run: &str, tokens: Vec<Token>, style: Style) -> Vec<Token> {
    let known = |w: &str| is_lexicon_word(w) || (words().context.contains(w) && !learned_kana(w));
    join_c_head_into_english_with(run, tokens, known, |syl| style.adaptive.is_some() && types_c_spelling(&super::romaji_style::load(), syl))
}

/// 2026-12-28: か・く・こ・せ・し を、c で始まる綴り (syl) でも打つ人か。その音の回数のうち、c の綴りが 2 回以上あり、5% 以上のとき
fn types_c_spelling(stats: &super::romaji_style::Stats, syl: &str) -> bool {
    ADAPTIVE.iter().find(|(s, _, _)| *s == syl).and_then(|(_, group, variant)| {
        let spellings = stats.groups.get(*group)?;
        let count = spellings.get(*variant).copied()?;
        Some(count >= 2.0 && count >= spellings.values().sum::<f64>() * 0.05)
    }).unwrap_or(false)
}

fn join_c_head_into_english_with(run: &str, mut tokens: Vec<Token>, known: impl Fn(&str) -> bool, types_c: impl Fn(&str) -> bool) -> Vec<Token> {
    let lowercase = |s: &str| !s.is_empty() && s.bytes().all(|b| b.is_ascii_lowercase());
    let typing = RUN_AT_END.get() && !FINISHING.get();
    let mut q = 1;
    while q < tokens.len() {
        if tokens[q].kind != TokenKind::English || tokens[q - 1].kind != TokenKind::Romaji { q += 1; continue; }
        let starts: Vec<usize> = tokens.iter().scan(0, |at, t| { let s = *at; *at += t.raw.len(); Some(s) }).collect();
        let first = (0..q).rev().take_while(|&x| tokens[x].kind == TokenKind::Romaji).last().unwrap_or(q);
        let (begin, middle, end) = (starts[first], starts[q], starts[q] + tokens[q].raw.len());
        let english = &run[middle..end];
        let rest = run[end..].to_ascii_lowercase();
        if !lowercase(&run[begin..middle]) || !lowercase(english) || english.len() < 3 || !known(english) || native_romaji_readable(english, false)
            || !(rest.is_empty() || cap_boundary(&rest) || (typing && CAP_BOUNDARY.iter().any(|b| b.starts_with(&rest)))) { q += 1; continue; }
        let c_sounds = |s: usize| (s..q).filter(|&x| C_ROW.contains(&tokens[x].raw.as_str())).collect::<Vec<_>>();
        let head = (first..q).find(|&s| {
            let word = &run[starts[s]..middle];
            let sounds = c_sounds(s);
            word.len() >= 4 && !sounds.is_empty() && !sounds.iter().any(|&x| types_c(&tokens[x].raw)) && known(word) && native_romaji_readable(word, false)
                && (s == first || KanaLattice::new(run, begin, middle, false).is_some_and(|kana| kana.around(starts[s], middle, false).is_some()))
        });
        if let Some(s) = head {
            let joined = Token { raw: run[starts[s]..end].into(), kind: TokenKind::English };
            tokens.drain(s..=q);
            tokens.insert(s, joined);
            q = s + 1;
        } else {
            q += 1;
        }
    }
    tokens
}

/// 2026-12-28: 英単語・名前に付けて新しい語を作る英語の語尾 (3 字)。付いた形は表に無いことが多い
const ENGLISH_SUFFIXES: &[&str] = &["ese", "ish", "ify", "ism"];

/// word[..end] + 英語の語尾 の元の語。e で終わる語が、語尾の前で e を落とす形 (name → namish) も
fn suffix_stem(stem: &str, known: impl Fn(&str) -> bool) -> Option<String> {
    if stem.len() >= 3 && known(stem) { return Some(stem.to_string()); }
    let whole = format!("{stem}e");
    (stem.len() >= 3 && known(&whole)).then_some(whole)
}

/// 2026-12-28: 表の英単語・名前のすぐ後ろの英語の語尾 (ese・ish・ify・ism) を、その語につないで 1 語の英字にする。語尾が かな に読めて
/// (ese = えせ)、語だけが英字になっていた。全部そろうときだけ:
/// - 語尾のあとは、並びの終わり・助詞・する など (cap_boundary。打っている途中は、その打ちかけも)
/// - 元の語が英字に区切られている。そうでなければ (e を落とした形など)、語と語尾の全体が かな に読めず、語の前が並びの頭か日本語の語の終わり
///   (頭だけ大文字の列は、英字の語の始まりと分かるので、語尾まで かな に読めても、頭の 1 字で切れていてもつなぐ)
/// 打っている途中の終わりの ish・ify は、い + し の打ちかけのことがあるので、次の字を見るまで待つ
fn join_english_suffix(run: &str, tokens: Vec<Token>) -> Vec<Token> {
    join_english_suffix_with(run, tokens, suffix_head)
}

/// 英語の語尾を付けられる語 (表の英単語・名前)
fn suffix_head(w: &str) -> bool {
    (is_word(w) || words().context.contains(w) || canonical_case(w).is_some() || english_name_case(w).is_some()) && !learned_kana(w)
}

fn join_english_suffix_with(run: &str, mut tokens: Vec<Token>, known: impl Fn(&str) -> bool) -> Vec<Token> {
    let lower = run.to_ascii_lowercase();
    let typing = RUN_AT_END.get() && !FINISHING.get();
    let mut from = 3;
    while let Some(p) = (from..lower.len().saturating_sub(2)).find(|&p| lower.get(p..p + 3).is_some_and(|x| ENGLISH_SUFFIXES.contains(&x))) {
        from = p + 1;
        let q = p + 3;
        let rest = &lower[q..];
        let open = typing && !rest.is_empty() && CAP_BOUNDARY.iter().any(|b| b.starts_with(rest));
        if !(rest.is_empty() || cap_boundary(rest) || open) || (typing && rest.is_empty() && native_romaji_readable(&lower[p..q], true) && !reads_as_morae(&lower[p..q])) { continue; }
        let starts: Vec<usize> = tokens.iter().scan(0, |at, t| { let s = *at; *at += t.raw.len(); Some(s) }).chain([run.len()]).collect();
        // 語尾の終わりが、語尾の途中から始まる英字の区切りか、表に無い英字の区切りの中にあるとき (i|smde|su = ism + です) は、そこで切って後ろを かな に戻す
        let mut after: Vec<Token> = vec![];
        let m = match starts.binary_search(&q) {
            Ok(m) => m,
            Err(m) if tokens[m - 1].kind == TokenKind::English && (starts[m - 1] > p || !known(&lower[starts[m - 1]..starts[m]])) => {
                let mut at = q;
                let Some(m) = kana_morae_ends(&lower, q, usize::MAX - 1).into_iter().find_map(|(_, end)| {
                    after.push(Token { raw: run[at..end].into(), kind: TokenKind::Romaji });
                    at = end;
                    starts.binary_search(&end).ok()
                }) else { continue };
                m
            }
            Err(_) => continue,
        };
        let head = (0..m).take_while(|&k| starts[k] + 3 <= p).find(|&k| {
            let i = starts[k];
            let b = run.as_bytes();
            let capital = b[i].is_ascii_uppercase() && (i == 0 || !b[i - 1].is_ascii_uppercase());
            if !(capital || b[i].is_ascii_lowercase()) || !b[i + 1..q].iter().all(u8::is_ascii_lowercase) || learned_kana(&lower[i..q]) || suffix_stem(&lower[i..p], &known).is_none() { return false; }
            // 頭だけ大文字の所は、英字の語の始まりと分かっている
            if capital || (tokens[k].kind == TokenKind::English && starts[k + 1] == p) { return true; }
            if native_romaji_readable(&lower[i..q], typing && rest.is_empty()) { return false; }
            let before = (0..k).rev().take_while(|&x| tokens[x].kind == TokenKind::Romaji).last();
            before.is_none_or(|b| KanaLattice::new(&lower, starts[b], i, false).is_some_and(|kana| kana.around(i, i, false).is_some()))
        });
        if let Some(k) = head {
            tokens.splice(k..m, std::iter::once(Token { raw: run[starts[k]..q].into(), kind: TokenKind::English }).chain(after));
            from = q;
        }
    }
    tokens
}

/// 2026-12-12 (u1212 の型): join_head_into_english_with の (二) (読める英単語 + 読めない英単語 を 1 語に) を、並びの頭だけでなく、並びの途中の
/// 英字の語 + 助詞 (強い助詞と、錨の表の助詞) のすぐ後ろにも当てる (英単語 + って + 読める英単語 + 読めない英単語 で、読める側が かな に割れていた)。
/// 条件は (二) と同じ: 読める側は 3 字以上の表の英単語で、読みが日本語のよく使う語でない (common)、読めない側は 3 字以上の表の英単語で名前でない、
/// 後ろは並びの終わりか助詞・する など。母音 1 字の (一) は広げない (助詞のすぐ後ろの母音 1 字は ない・はい の終わりの音のことが多い)
fn join_after_particle_into_english_with(run: &str, tokens: Vec<Token>, is_word: impl Fn(&str) -> bool, is_name: impl Fn(&str) -> bool,
    common: impl Fn(&str) -> bool) -> Vec<Token> {
    let lowercase = |s: &str| !s.is_empty() && s.bytes().all(|b| b.is_ascii_lowercase());
    let particle = |s: &str| STRONG_BOUNDARY.contains(&s) || particle_anchor_forms().contains(s);
    let mut tokens = tokens;
    let mut q = 1;
    while q < tokens.len() {
        if tokens[q].kind != TokenKind::English || tokens[q - 1].kind != TokenKind::Romaji { q += 1; continue; }
        let starts: Vec<usize> = tokens.iter().scan(0, |at, t| { let s = *at; *at += t.raw.len(); Some(s) }).collect();
        let s0 = (0..q).rev().take_while(|&x| tokens[x].kind == TokenKind::Romaji).last().unwrap_or(q);
        let end = starts[q] + tokens[q].raw.len();
        let english = &run[starts[q]..end];
        let rest = run[end..].to_ascii_lowercase();
        let tail_ok = lowercase(english) && english.len() >= 3 && is_word(english) && !is_name(english) && !native_romaji_readable(english, false)
            && (rest.is_empty() || cap_boundary(&rest));
        // 頭 tokens[s..q] の手前 tokens[s0..s] が助詞で、その助詞のすぐ前が英字の語 (英字の語 + 助詞 + 2 語)。かなの語 + 助詞 の後ろはつながない
        // (日本語の文の中の 読める表の英単語 + 読めない表の英単語 をつないでいた。一般の文 18,971 行のうち 4 行)
        let after_english_word = s0 >= 1 && tokens[s0 - 1].kind == TokenKind::English;
        let split = if !tail_ok || !after_english_word { None } else { ((s0 + 1)..q).find(|&s| {
            let head = &run[starts[s]..starts[q]];
            particle(&run[starts[s0]..starts[s]].to_ascii_lowercase())
                && lowercase(head) && head.len() >= 3 && is_word(head) && native_romaji_readable(head, false) && !common(head)
        }) };
        if let Some(s) = split {
            let joined = Token { raw: run[starts[s]..end].into(), kind: TokenKind::English };
            tokens.drain(s..=q);
            tokens.insert(s, joined);
            q = s + 1;
        } else {
            q += 1;
        }
    }
    tokens
}

/// 試験のビルドでは AZK_HEAD_JOIN で替えられる (0 = どちらも当てない・1 = (一) だけ・2 = (二) だけ。ほか・無し = 両方)。ベンチで前と後を同じ exe で比べるため
fn head_join_parts() -> (bool, bool) {
    static PARTS: OnceLock<(bool, bool)> = OnceLock::new();
    *PARTS.get_or_init(|| match test_env("AZK_HEAD_JOIN").as_deref() {
        Some("0") => (false, false),
        Some("1") => (true, false),
        Some("2") => (false, true),
        _ => (true, true),
    })
}

/// join_head_into_english の中身。vowel・word は (一)・(二) を当てるか、is_word は表の英単語か、is_name は名前か、
/// common は頭のローマ字の読みが日本語のよく使う語か (試験では語を渡す)
fn join_head_into_english_with(run: &str, tokens: Vec<Token>, vowel: bool, word: bool, is_word: impl Fn(&str) -> bool, is_name: impl Fn(&str) -> bool,
    common: impl Fn(&str) -> bool) -> Vec<Token> {
    let k = tokens.iter().take_while(|t| t.kind == TokenKind::Romaji).count();
    if !(vowel || word) || k == 0 || k >= tokens.len() { return tokens; }
    let head_len: usize = tokens[..k].iter().map(|t| t.raw.len()).sum();
    let end = head_len + tokens[k].raw.len();
    if end > run.len() || !run.is_char_boundary(head_len) || !run.is_char_boundary(end) { return tokens; }
    let (head, english) = (&run[..head_len], &run[head_len..end]);
    let lowercase = |s: &str| !s.is_empty() && s.bytes().all(|b| b.is_ascii_lowercase());
    if !lowercase(head) || !lowercase(english) || english.len() < 3 || !is_word(english) || is_name(english) || native_romaji_readable(english, false) {
        return tokens;
    }
    let rest = run[end..].to_ascii_lowercase();
    if !(rest.is_empty() || cap_boundary(&rest)) { return tokens; }
    let single_vowel = head.len() == 1 && is_vowel(head.as_bytes()[0]) && !is_vowel(english.as_bytes()[0]);
    let readable_word = head.len() >= 3 && is_word(head) && native_romaji_readable(head, false) && !common(head);
    if !((vowel && single_vowel) || (word && readable_word)) { return tokens; }
    let mut out = vec![Token { raw: run[..end].into(), kind: TokenKind::English }];
    out.extend(tokens.into_iter().skip(k + 1));
    out
}

/// 読めない文字が英単語の直前にくっついていたら (keltype = ke・l・[type])、英単語の頭とみなして英字にまとめる。
/// 前のローマ字の音節も、助詞などに当たるまでさかのぼって含める (korehakeltype → これは + keltype)
fn absorb_unreadable(tokens: Vec<Token>, unreadable: &[bool]) -> Vec<Token> {
    let mut out: Vec<Token> = vec![];
    let mut out_unreadable: Vec<bool> = vec![];
    for (token, flag) in tokens.into_iter().zip(unreadable.iter().copied()) {
        if token.kind == TokenKind::English && out_unreadable.last() == Some(&true) {
            let mut start = out.len() - 1;
            while start > 0 && out_unreadable[start - 1] {
                start -= 1;
            }
            // 2026-10-13: さかのぼるのは子音で始まる 1 音節まで (ke + l + type = keltype)。何音節もさかのぼると日本語ごと英字になる
            // (atarasii + k + pop)。ただし、さかのぼった音節と読めない文字で知っている語になるなら、そこまで (i + bi + s + Paint = ibis)
            let unread: String = out[start..].iter().map(|t| t.raw.to_ascii_lowercase()).collect();
            let mut back = start;
            let mut word = unread.clone();
            let mut best_known = None;
            while back > 0 && start - back < 4 {
                let previous = &out[back - 1];
                let lower = previous.raw.to_ascii_lowercase();
                if previous.kind != TokenKind::Romaji || PARTICLES.contains(&lower.as_str()) || !is_syllable(&lower) { break; }
                back -= 1;
                word = lower + &word;
                if word.len() >= 3 && (is_word(&word) || words().context.contains(&word)) { best_known = Some(back); }
            }
            if let Some(known_start) = best_known {
                start = known_start;
            } else if start > 0 {
                let previous = &out[start - 1];
                let lower = previous.raw.to_ascii_lowercase();
                if previous.kind == TokenKind::Romaji && !PARTICLES.contains(&lower.as_str()) && is_syllable(&lower)
                    && lower.len() >= 2 && !is_vowel(lower.as_bytes()[0]) {
                    start -= 1;
                }
            }
            let mut raw: String = out.drain(start..).map(|t| t.raw).collect();
            out_unreadable.truncate(start);
            raw.push_str(&token.raw);
            out.push(Token { raw, kind: TokenKind::English });
            out_unreadable.push(false);
            continue;
        }
        out.push(token);
        out_unreadable.push(flag);
    }
    out
}

fn is_syllable(s: &str) -> bool {
    SYLLABLES.contains(&s)
}

/// 2026-11-03: Shift で始めた一時的な英字 (設定 input.shift_ascii_mode) を かな に戻す位置を決める規則 (ふだんは TEMP_ASCII_RULES。測るときに切り替える)
#[derive(Clone, Copy, Debug)]
pub struct TempAsciiRules {
    /// ① 英字の側が数字・記号で終わる (C₂ + について・E5 + 系・Win10 + で)
    pub after_digit: bool,
    /// ② 英字の側が表の英単語 (3 字以上) で、ローマ字の側が助詞・敬称などで始まる (Google + で・Python + の)
    pub known_particle: bool,
    /// ② を、英単語がローマ字として読めないとき (Google・Python) だけにする。読める語 (Take・Shin) のあとの助詞は、名前の途中のことがある
    /// (Takemoto = Take + もと、Shinya = Shin + や。名前の組で壊すのが 28 → 4。英単語 + 助詞の直る数は 2,000 → 1,909)
    pub known_unreadable: bool,
    /// ③ 英字の側が大文字 1 字で、ローマ字の側が敬称で始まる (A + さん)
    pub initial_honorific: bool,
    /// ④ 並び全体がローマ字として読めず、ローマ字の側がこの字数以上 (X + 線・T + シャツ。0 は使わない)
    pub unreadable_tail: usize,
    /// 区切りが英字の語のあとをローマ字と見れば、どれでも (測るときの比べ用)
    pub any: bool,
    /// 2026-11-03 (仕事 9c): 名前の表 (japanese_names_romaji.txt) で守って、もっと かな に戻す。並びの頭がそのまま名前で後ろが助詞・敬称なら
    /// 名前の後ろで切り (Aikoは・Takemotoさん)、名前か名前の打ちかけなら決めない。そうでなければ、大文字 1 字 + 読めるローマ字 (A + もんだい・
    /// S + さいず) と、表の英単語 (読める語も) + 助詞 (Amazon + で) でも切る。
    /// 2026-11-04 から初期値 (syllable_guard と組で)。Wikipedia の文と名前・英単語の組 (test の半分) で、大文字 1 字の組で直る 1,869 → 2,589/3,000・
    /// 頭が大文字の語の組で直る 1,890 → 2,118/3,000・表にある名前が割れる 12 → 6/5,701・表に無い名前 (測りの名前を全部除いた表で流す) が割れる 12 → 1,024/5,806・
    /// 名前 + 助詞が正しい 0 → 3,358/3,575・英単語 + 助詞 1,909 → 1,995/2,014
    pub name_guard: bool,
    /// name_guard の大文字 1 字で切る形を、頭の 2 字が音節の頭 (Ko・Shi・Kyo・Da) でないときだけにする (表に無い名前 Kotomi を K + おとみ にしない)
    pub syllable_guard: bool,
}

pub const TEMP_ASCII_RULES: TempAsciiRules = TempAsciiRules {
    after_digit: true, known_particle: true, known_unreadable: true, initial_honorific: true, unreadable_tail: 2, any: false,
    name_guard: true, syllable_guard: true,
};

const HONORIFICS: &[&str] = &["sann", "san", "kunn", "kun", "tyann", "chann", "chan", "sama"];

/// 社名・製品名の表 (english_brands.txt) に、この字で始まる語があるか (小文字で見る)
fn brand_prefix(prefix: &str) -> bool {
    static SORTED: OnceLock<Vec<String>> = OnceLock::new();
    let sorted = SORTED.get_or_init(|| {
        let mut v: Vec<String> = words().brands.iter().cloned().collect();
        v.sort();
        v
    });
    let i = sorted.partition_point(|w| w.as_str() < prefix);
    sorted.get(i).is_some_and(|w| w.starts_with(prefix))
}

/// 一時的な英字の並び run (Shift で打った大文字から、いま打った小文字まで。画面の字のまま) の、かな に戻す位置 (字の数)。
/// 区切り (segment) が英字の語のあとをローマ字と見たときだけ、その位置を規則で確かめて使う。
/// 区切りは知らない名前を割ることがある (Aiko = A + いこ、Haruto = Haru + と) ので、規則に当たらなければ今までどおり英字のまま
pub fn temp_ascii_return(run: &str) -> Option<usize> {
    temp_ascii_return_with(run, TEMP_ASCII_RULES)
}

pub fn temp_ascii_return_with(run: &str, rules: TempAsciiRules) -> Option<usize> {
    // 下付き・上付きの数字 (C₂) は数字として、全角の英数字は半角として見る (字の数は変わらない)
    const SUB: &str = "₀₁₂₃₄₅₆₇₈₉";
    const SUP: &str = "⁰¹²³⁴⁵⁶⁷⁸⁹";
    let ascii: String = run.chars().map(|c| {
        if let Some(d) = SUB.chars().position(|s| s == c).or_else(|| SUP.chars().position(|s| s == c)) {
            char::from(b'0' + d as u8)
        } else if ('\u{FF01}'..='\u{FF5E}').contains(&c) {
            char::from_u32(c as u32 - 0xFEE0).unwrap_or(c)
        } else {
            c
        }
    }).collect();
    if !ascii.is_ascii() || !ascii.as_bytes().first().is_some_and(u8::is_ascii_uppercase) {
        return None;
    }
    let tokens = segment(&ascii);
    if tokens.iter().map(|t| t.raw.len()).sum::<usize>() != ascii.len() {
        return None;
    }
    let lower = ascii.to_ascii_lowercase();
    // 並びがまだ英単語・社名の打ちかけ (Bord・Sni・Leoho・Smartsh) なら、② ③ ④ ⑤ では決めない。ローマ字の側の - は長音 (J + リーグ)
    let letters = lower.replace('-', "");
    let typing_word = is_word_prefix(&letters) || context_word_prefix(&letters) || brand_prefix(&letters);
    let letters_only = lower.bytes().all(|b| b.is_ascii_alphabetic());
    if rules.name_guard && letters_only {
        // 名前か名前の打ちかけなら決めない (Takemo の途中で Take + も にしない)。2026-11-04 (仕事 19 の 2): 英語の固有名詞 (Einstein) も、
        // 4 字から (Jha・Nge は J + は・N + ゲージ の打ちかけのことが多く、Jharkhand・Ngema の頭で待つと戻せなかった)
        if japanese_name_prefix(&lower) || (lower.len() >= 4 && english_name_prefix(&lower)) { return None; }
        // 頭がそのまま名前で、後ろが助詞・敬称なら、名前の後ろで切る (Aiko + は・Takemoto + さん・Einstein + の)。助詞・敬称の打ちかけ (Aikoh の h) なら待つ
        if let Some(k) = (2..lower.len()).rev().find(|&k| is_japanese_name(&lower[..k]) || english_name_case(&lower[..k]).is_some()) {
            let rest = &lower[k..];
            if !typing_word && (cap_boundary(rest) || HONORIFICS.iter().any(|h| rest.starts_with(h))) && native_romaji_readable(rest, true) {
                return Some(k);
            }
            if CAP_BOUNDARY.iter().chain(HONORIFICS).any(|b| b.starts_with(rest)) { return None; }
        }
    }
    // 最後の英字の語より後ろで、英字を含む最初のローマ字の語の頭
    let (mut pos, mut start, mut word) = (0, None, None);
    for t in &tokens {
        if t.kind == TokenKind::English {
            start = None;
            word = Some((pos, t.raw.as_str()));
        } else if start.is_none() && t.raw.bytes().any(|b| b.is_ascii_alphabetic()) {
            start = Some(pos);
        }
        pos += t.raw.len();
    }
    let known = |w: &str| w.len() >= 3 && (is_word(w) || words().brands.contains(w) || canonical_case(w).is_some()) && !learned_kana(w);
    let p = start.filter(|&p| p > 0);
    let head_word = p.and_then(|p| word.filter(|(at, w)| at + w.len() == p)).map(|(_, w)| w.to_ascii_lowercase());
    if rules.name_guard && letters_only && !typing_word {
        // ⑤ 表の英単語 (読める語も) + 助詞 (Amazon + で)。名前と名前の打ちかけは上で除いた
        if let (Some(p), Some(w)) = (p, head_word.as_deref()) {
            if known(w) && cap_boundary(&lower[p..]) { return Some(p); }
        }
        // ⑤ 大文字 1 字 + 読めるローマ字 (区切りの道具の位置によらず 1 字目で切る: A + もんだい・S + さいず)。頭の英字の語が表の英単語なら使わない。
        // syllable_guard なら、頭の 2 字が音節の頭 (Ko・Shi・Kyo・Da) でないときだけ
        let head_is_word = tokens.first().is_some_and(|t| t.kind == TokenKind::English && known(&t.raw.to_ascii_lowercase()));
        if !head_is_word && lower.len() >= 3 && native_romaji_readable(&lower[1..], true)
            && (!rules.syllable_guard || !SYLLABLES.iter().any(|syl| syl.len() >= 2 && lower.starts_with(syl))) {
            return Some(1);
        }
    }
    let p = p?;
    let tail = &lower[p..];
    let after_digit = !ascii.as_bytes()[p - 1].is_ascii_alphabetic();
    let known_particle = !typing_word && head_word.as_deref().is_some_and(|w| known(w)
        && (!rules.known_unreadable || !native_romaji_readable(w, false))) && cap_boundary(tail);
    let initial_honorific = !typing_word && p == 1 && HONORIFICS.iter().any(|h| tail.starts_with(h));
    let unreadable = !typing_word && rules.unreadable_tail > 0 && tail.len() >= rules.unreadable_tail
        && native_romaji_readable(&tail.replace('-', ""), true) && !native_romaji_readable(&letters, true);
    let ok = rules.any || (rules.after_digit && after_digit) || (rules.known_particle && known_particle)
        || (rules.initial_honorific && initial_honorific) || unreadable;
    ok.then_some(p)
}

thread_local! {
    /// 試験で名前の表を差し替える (None なら表のファイルを読む)
    static NAMES_FOR_TEST: std::cell::RefCell<Option<NameTable>> = const { std::cell::RefCell::new(None) };
}

/// 2026-11-03 (仕事 9c): よくある日本の名前のローマ字 (japanese_names_romaji.txt。2026-11-05 から Mozc の公開辞書の人名と Wikidata の日本の人物の名前のカナから
/// tools/names/build_names_v2.py・select_names.py で作る。34,353 綴り)。
/// 小文字で並べたもの。試験のビルドでは AZK_NAMES_FILE で別の表を読める (表に無い名前を測るため)
fn japanese_names() -> &'static NameTable {
    static NAMES: OnceLock<NameTable> = OnceLock::new();
    NAMES.get_or_init(|| {
        let path = test_env("AZK_NAMES_FILE").map(std::path::PathBuf::from)
            .or_else(|| test_env("AZK_WORDS_DIR").map(std::path::PathBuf::from).or_else(dll_dir).map(|d| d.join("japanese_names_romaji.txt")));
        let text = path.and_then(|p| std::fs::read_to_string(p).ok()).unwrap_or_default();
        NameTable::new(text.lines().map(str::trim).filter(|l| !l.starts_with('#')))
    })
}

/// 名前の表。IME 本体はどのアプリにも読み込まれるので、名前を 1 つずつ分けて持たず (約 2MB)、並べ替えて改行でつないだ 1 本の文字列 (約 0.3MB) で持つ。
/// letters は、名前の中の続いた 3 字の回数 (LETTERS^3。0 は名前の頭の前と終わりの後ろ)
struct NameTable {
    text: String,
    letters: Vec<u16>,
    /// letters を、3 字目ごとに足した回数
    ends: [u32; NameTable::LETTERS],
    /// 付属語 (noun_tails) ごとの、名前の終わりとしての珍しさ (1/100 単位。その音で終わる名前の割合の対数)
    tails: Vec<i64>,
}

impl NameTable {
    const LETTERS: usize = 27;

    fn new<'a>(names: impl Iterator<Item = &'a str>) -> Self {
        let mut names: Vec<String> = names.filter(|name| !name.is_empty()).map(str::to_ascii_lowercase).collect();
        names.sort();
        names.dedup();
        let mut letters = vec![0u16; Self::LETTERS.pow(3)];
        let mut ends = [0; Self::LETTERS];
        for at in names.iter().flat_map(|name| Self::triples(name)) {
            letters[at] = letters[at].saturating_add(1);
            ends[at % Self::LETTERS] += 1;
        }
        let tails = noun_tails().iter().map(|p| names.iter().filter(|name| name.len() > p.len() + 2 && name.ends_with(p)).count().max(1))
            .map(|count| (100.0 * (names.len().max(1) as f64 / count as f64).ln()).round() as i64).collect();
        NameTable { text: names.join("\n"), letters, ends, tails }
    }

    /// 名前の頭から終わりまでの、続いた 3 字の番号 (a〜z のほかの字があれば空)
    fn triples(name: &str) -> Vec<usize> {
        if !name.bytes().all(|c| c.is_ascii_lowercase()) { return vec![]; }
        let codes: Vec<usize> = [0, 0].into_iter().chain(name.bytes().map(|c| usize::from(c - b'a') + 1)).chain([0]).collect();
        codes.windows(3).map(|w| (w[0] * Self::LETTERS + w[1]) * Self::LETTERS + w[2]).collect()
    }

    /// 並べた名前のうち、p か、p より後ろの最初の名前
    fn from(&self, p: &str) -> Option<&str> {
        let b = self.text.as_bytes();
        let (mut lo, mut hi) = (0usize, b.len());
        while lo < hi {
            let mid = (lo + hi) / 2;
            let start = b[..mid].iter().rposition(|&c| c == b'\n').map_or(0, |p| p + 1).max(lo);
            let end = b[start..].iter().position(|&c| c == b'\n').map_or(b.len(), |p| start + p);
            if &self.text[start..end] < p { lo = end + 1 } else { hi = start }
        }
        self.text.get(lo..)?.split('\n').next().filter(|name| !name.is_empty())
    }

    /// ふつうの語 + 付属語 p にも読める綴り (けっかは・がいが) を 1 語とみるのに要る、値の差。p の音で終わる名前が多い (の・と) ほど小さい
    fn tail_line(&self, p: &str) -> i64 {
        noun_tails().iter().position(|tail| *tail == p).map_or(0, |at| ((self.tails[at] - 380) * 2).clamp(0, 500))
    }

    /// end で終わる名前があるか (end より長い名前だけ)
    fn any_ends_with(&self, end: &str) -> bool {
        self.text.split('\n').any(|name| name.len() > end.len() && name.ends_with(end))
    }

    /// 表に無い綴りの、名前らしさの値 (1/100 単位。小さいほど名前らしい)。続いた 3 字の出やすさの対数の和
    fn price(&self, word: &str) -> Option<i64> {
        let all = f64::from(self.ends.iter().sum::<u32>());
        let triples = Self::triples(word);
        if all == 0.0 || triples.is_empty() { return None; }
        let mut price = 0.0;
        for at in triples {
            let pair = at - at % Self::LETTERS;
            let two: f64 = self.letters[pair..pair + Self::LETTERS].iter().map(|&count| f64::from(count)).sum();
            let one = f64::from(self.ends[at % Self::LETTERS]);
            price -= 100.0 * ((f64::from(self.letters[at]) + 3.0 * (one + 0.5) / all) / (two + 3.0)).ln();
        }
        Some(price.round() as i64)
    }
}

/// 2026-11-04 (仕事 19 の 2): 英語の固有名詞 (english_names.txt。Wikidata の言語版の多い人の姓・地名・組織の英語のラベルで、ローマ字として読めない語)。
/// (小文字, 表記) を小文字の順に。区切りの判定の語には入れない (入れると hand over が han + Dover に、merge が teMer + ge になった)。
/// 使うのは、すでに英字の語になった所の字の形 (einsteinno → Einsteinの) と、Shift で打った英字の守り (日本の名前の表と同じ所) だけ。
/// 試験のビルドでは AZK_ENGLISH_NAMES で別の表を読める (off で読まない)
fn english_names() -> &'static Vec<(String, String)> {
    static NAMES: OnceLock<Vec<(String, String)>> = OnceLock::new();
    NAMES.get_or_init(|| {
        let path = match test_env("AZK_ENGLISH_NAMES") {
            Some(off) if off == "off" => None,
            Some(path) => Some(std::path::PathBuf::from(path)),
            None => test_env("AZK_WORDS_DIR").map(std::path::PathBuf::from).or_else(dll_dir).map(|d| d.join("english_names.txt")),
        };
        let text = path.and_then(|p| std::fs::read_to_string(p).ok()).unwrap_or_default();
        let mut names: Vec<(String, String)> = parse_case_table(&text).into_iter().filter(|(lower, _)| lower.len() >= 4).collect();
        names.sort();
        names
    })
}

thread_local! {
    /// 試験で英語の固有名詞の表を差し替える (None なら表のファイルを読む)
    static ENGLISH_NAMES_FOR_TEST: std::cell::RefCell<Option<Vec<(String, String)>>> = const { std::cell::RefCell::new(None) };
}

#[cfg(test)]
pub fn set_test_english_names(list: &[&str]) {
    let mut names: Vec<(String, String)> = list.iter().map(|w| (w.to_ascii_lowercase(), w.to_string())).collect();
    names.sort();
    ENGLISH_NAMES_FOR_TEST.with(|n| *n.borrow_mut() = Some(names));
}

fn with_english_names<T>(f: impl FnOnce(&[(String, String)]) -> T) -> T {
    ENGLISH_NAMES_FOR_TEST.with(|names| match names.borrow().as_ref() {
        Some(names) => f(names),
        None => f(english_names()),
    })
}

/// 2026-12-05: ふつうの英単語か。英単語の表 (SCOWL) の語か、文脈用の表 (SCOWL の size 60) の語。社名・製品名・表記直し・用語の表にだけある語は入れない
pub fn ordinary_english_word(w: &str) -> bool {
    let ws = words();
    (ws.set.contains(w) && !ws.table_only.contains(w)) || ws.context.contains(w)
}

/// 2026-12-05: 英語の文の中では、句読点や / を含んだまま 1 つの英字の語になる並び (sentence_word。graphql/gitlab・webassembly)・powershell.) があり、
/// 並び全体では表に無いので、決まった表記 (GraphQL・WebAssembly・PowerShell) が当たらず小文字のまま確定していた。英字の部分ごとに canonical_case を当てる。
/// メール・URL・ファイルの名前・パス・識別子 (@・://・英数字の前の .・頭の / ~・\・_ を含む) は打ったまま。語の中の ' - は語の字に数える (don't・wi-fi)。
/// 直した所が無ければ None
pub fn canonical_case_parts(text: &str) -> Option<String> {
    canonical_case_parts_with(text, canonical_case, ordinary_english_word)
}

/// canonical_case_parts の中身。lookup は小文字の語の決まった表記、ordinary はふつうの英単語 (ordinary_english_word) か (試験ではここに表を渡す)。
/// 2026-12-05: 英字の語が 2 つ以上ある並び (英文の途中の our blue notion. のような並び) では、ふつうの英単語は表の表記にしない
/// (前は表記直しの表にある語 (notion・python・ram) を、英文の中で句読点の直前に来たときだけ大文字にしていた。句読点の無い英文の並びは表を当てない)。
/// 英字の語が 1 つだけの並び (語 + 句読点) は、句読点の無い語と同じく表の表記にする
fn canonical_case_parts_with<'a>(text: &str, lookup: impl Fn(&str) -> Option<&'a str>, ordinary: impl Fn(&str) -> bool) -> Option<String> {
    if !text.is_ascii() || !text.bytes().any(|b| b.is_ascii_punctuation()) { return None; }
    let several = text.split(|c: char| !(c.is_ascii_alphabetic() || c == '\'' || c == '-')).filter(|p| p.bytes().any(|b| b.is_ascii_alphabetic())).count() > 1;
    let bytes = text.as_bytes();
    if text.contains('@') || text.contains("://") || text.contains('_') || text.contains('\\') || text.starts_with(['/', '~'])
        || bytes.windows(2).any(|w| w[0] == b'.' && w[1].is_ascii_alphanumeric()) { return None; }
    let mut out = String::with_capacity(text.len());
    let mut changed = false;
    let mut i = 0;
    while i < bytes.len() {
        if !bytes[i].is_ascii_alphabetic() {
            out.push(bytes[i] as char);
            i += 1;
            continue;
        }
        let start = i;
        while i < bytes.len() && (bytes[i].is_ascii_alphabetic()
            || (matches!(bytes[i], b'\'' | b'-') && bytes.get(i + 1).is_some_and(u8::is_ascii_alphabetic))) { i += 1; }
        let word = &text[start..i];
        match if several && ordinary(word) { None } else { lookup(word) } {
            Some(form) if form != word => { out.push_str(form); changed = true; }
            _ => out.push_str(word),
        }
    }
    changed.then_some(out)
}

/// 英語の固有名詞の表の表記 (einstein → Einstein)。小文字だけの語
pub fn english_name_case(w: &str) -> Option<String> {
    if !w.bytes().all(|b| b.is_ascii_lowercase()) { return None; }
    with_english_names(|names| names.binary_search_by(|(lower, _)| lower.as_str().cmp(w)).ok().map(|i| names[i].1.clone())).or_else(|| suffixed_name_case(w))
}

/// 2026-12-28: 表に無い「名前 + 英語の語尾」の表記 (名前の決まった形に語尾を付ける)
fn suffixed_name_case(w: &str) -> Option<String> {
    if w.len() < 6 || !ENGLISH_SUFFIXES.contains(&&w[w.len() - 3..]) || is_word(w) || words().context.contains(w) { return None; }
    let (stem, suffix) = w.split_at(w.len() - 3);
    let form = |x: &str| canonical_case(x).map(str::to_string)
        .or_else(|| with_english_names(|names| names.binary_search_by(|(lower, _)| lower.as_str().cmp(x)).ok().map(|i| names[i].1.clone())));
    form(stem).or_else(|| form(&format!("{stem}e"))).and_then(|f| f.get(..stem.len()).map(|f| format!("{f}{suffix}")))
}

fn english_name_prefix(p: &str) -> bool {
    with_english_names(|names| {
        let i = names.partition_point(|(lower, _)| lower.as_str() < p);
        names.get(i).is_some_and(|(lower, _)| lower.starts_with(p))
    })
}

fn with_japanese_names<T>(f: impl FnOnce(&NameTable) -> T) -> T {
    NAMES_FOR_TEST.with(|names| match names.borrow().as_ref() {
        Some(names) => f(names),
        None => f(japanese_names()),
    })
}

fn is_japanese_name(w: &str) -> bool {
    with_japanese_names(|names| names.from(w) == Some(w))
}

fn japanese_name_prefix(p: &str) -> bool {
    with_japanese_names(|names| names.from(p).is_some_and(|name| name.starts_with(p)))
}

#[cfg(test)]
pub fn set_test_names(list: &[&str]) {
    NAMES_FOR_TEST.with(|n| *n.borrow_mut() = Some(NameTable::new(list.iter().copied())));
}

/// 打った文字列全体を区切る。英字以外 (記号・数字) はローマ字側に回す
pub fn segment(raw: &str) -> Vec<Token> {
    let _learning = SegmentLearning::new();
    english_punctuation(merge_contractions(raw, segment_with(raw, style())))
}

/// 2026-10-30: 英語の短縮形 (it's・I'm・don't・can't・you're・we'll・I've・she'd) を 1 つの英字の語にする。
/// 前は ' のあとの s・t・m を英字の語に数えず (it + ' + s)、Space が確定と空白にならずに変換へ回り、英語の文の文脈も続かなかった
/// (it's correct. の . が 。 になった)。n't の n はローマ字の ん になっていた (can't → かん't)。かなモードで ' を打つ日本語はまず無い
fn merge_contractions(raw: &str, tokens: Vec<Token>) -> Vec<Token> {
    if !raw.contains('\'') || !raw.is_ascii() {
        return tokens;
    }
    // 区切りの切れ目 (バイトの位置)
    let mut cuts = vec![0];
    for token in &tokens {
        cuts.push(cuts.last().unwrap() + token.raw.len());
    }
    if *cuts.last().unwrap() != raw.len() {
        return tokens;
    }
    let bytes = raw.as_bytes();
    let mut spans: Vec<(usize, usize)> = vec![];
    for (p, _) in raw.match_indices('\'') {
        // ' の後ろの字 (切れ目で終わる s・t・m・re・ve・ll・d)
        let after = bytes[p + 1..].iter().take_while(|b| b.is_ascii_alphabetic()).count();
        let suffix_end = ["re", "ve", "ll", "s", "t", "m", "d"].iter()
            .filter(|x| after >= x.len() && raw[p + 1..p + 1 + x.len()].eq_ignore_ascii_case(x) && cuts.contains(&(p + 1 + x.len())))
            .map(|x| p + 1 + x.len()).max();
        let Some(end) = suffix_end else { continue };
        let suffix = raw[p + 1..end].to_ascii_lowercase();
        // ' の前の語 (切れ目から始まるいちばん長いもの)
        let start = cuts.iter().copied().filter(|&c| c < p && bytes[c..p].iter().all(|b| b.is_ascii_alphabetic())).find(|&c| {
            let word = raw[c..p].to_ascii_lowercase();
            match suffix.as_str() {
                "t" => word.len() >= 3 && word.ends_with('n')
                    && (matches!(word.as_str(), "can" | "won" | "don" | "ain" | "shan") || is_word(&word[..word.len() - 1])),
                "m" => word == "i",
                "s" => is_word(&word) || matches!(word.as_str(), "it" | "he" | "she" | "that" | "what" | "who" | "there" | "here" | "let"),
                _ => is_word(&word) || matches!(word.as_str(), "i" | "you" | "we" | "they" | "he" | "she" | "it" | "who" | "that" | "there"),
            }
        });
        if let Some(start) = start {
            spans.push((start, end));
        }
    }
    if spans.is_empty() {
        return tokens;
    }
    let mut out = vec![];
    let mut at = 0;
    let mut k = 0;
    while k < tokens.len() {
        if let Some(&(start, end)) = spans.iter().find(|(start, _)| *start == at) {
            out.push(Token { raw: raw[start..end].to_string(), kind: TokenKind::English });
            while at < end {
                at += tokens[k].raw.len();
                k += 1;
            }
            continue;
        }
        at += tokens[k].raw.len();
        out.push(tokens[k].clone());
        k += 1;
    }
    out
}

thread_local! {
    // 2026-10-14: 未確定の文字列の前が、日本語を含む文の途中か (english_punctuation に使う)
    static JAPANESE_BEFORE: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
    // 確定した文字列だけから見た、今の文に日本語があるか (キャレットの前を読ませてくれないアプリ用)。入力欄が変わったら None
    static COMMITTED_JAPANESE: std::cell::Cell<Option<bool>> = const { std::cell::Cell::new(None) };
}

fn japanese_char(c: char) -> bool {
    matches!(c, '\u{3040}'..='\u{30ff}' | '\u{3400}'..='\u{4dbf}' | '\u{4e00}'..='\u{9fff}' | '\u{f900}'..='\u{faff}'
        | '\u{ff66}'..='\u{ff9f}' | '\u{ff10}'..='\u{ff19}'
        | '、' | '，' | '「' | '」' | '『' | '』' | '（' | '）' | '・' | '々' | '〜')
}

/// 文字列の最後の文 (文の終わり 。！？ 改行、空白か末尾が続く . ! ? より後ろ) に日本語の字があるか。
/// 文の終わりが見つからず日本語も無ければ None (もっと前を見ないと分からない)
fn japanese_in_last_sentence(text: &str) -> Option<bool> {
    let chars: Vec<char> = text.chars().collect();
    for k in (0..chars.len()).rev() {
        let c = chars[k];
        if japanese_char(c) {
            return Some(true);
        }
        let next_blank = chars.get(k + 1).map_or(true, |n| n.is_whitespace());
        if matches!(c, '。' | '！' | '？' | '：' | '「' | '\n' | '\r') || (matches!(c, '.' | '!' | '?' | ':') && next_blank) {
            return Some(false);
        }
    }
    None
}

/// 確定した文字列を覚える (今の文に日本語があるかを引き継ぐ)。None で忘れる (入力欄が変わったとき)
pub fn note_commit(text: Option<&str>) {
    COMMITTED_JAPANESE.set(text.map_or(None, |text| japanese_in_last_sentence(text).or(COMMITTED_JAPANESE.get())));
}

/// 未確定の文字列を始めるときに、前の文字列を見ておく。before = (キャレットの前の文字列, 入力欄の先頭まで届いたか)、読めなければ None。
/// 文の始まりまでさかのぼって日本語があれば日本語の文。届かず決まらなければ、確定した文字列から見た状態で決める
pub fn set_text_before(before: Option<(&str, bool)>) {
    let committed = || COMMITTED_JAPANESE.get().unwrap_or(false);
    JAPANESE_BEFORE.set(match before {
        Some((text, reached_start)) => japanese_in_last_sentence(text).unwrap_or_else(|| if reached_start { false } else { committed() }),
        None => committed(),
    });
}

/// 2026-10-14: 英単語のすぐ後ろの , . は 、 。 にせずコンマ・ピリオドのまま。ただし日本語の文の中
/// (明日はhtml、) では 、 。 のまま。文 (。！？ にあたる . ! ? と 「 」 で区切る) ごとに、日本語のはっきりした手がかりが
/// あるか (japanese_evidence)、すぐ後ろに字が続く , . があるか (英語なら後ろに空白を入れる)、最初の文なら未確定の文字列の前が
/// 日本語を含む文の途中かで決める。後ろに日本語を打ち足せば、
/// さかのぼって 、 。 に戻る (区切りは毎回打った列全体から作り直すため)。
/// 英字の語にはさまれた . (example.com・config.json) は文の終わりではなく、いつもピリオドのまま
fn english_punctuation(mut tokens: Vec<Token>) -> Vec<Token> {
    let alnum_end = |t: &Token| t.kind == TokenKind::English && t.raw.chars().last().is_some_and(|c| c.is_ascii_alphanumeric());
    let alnum_start = |t: &Token| t.kind == TokenKind::English && t.raw.chars().next().is_some_and(|c| c.is_ascii_alphanumeric());
    for k in 1..tokens.len().saturating_sub(1) {
        if tokens[k].kind == TokenKind::Romaji && tokens[k].raw == "." && alnum_end(&tokens[k - 1]) && alnum_start(&tokens[k + 1]) {
            tokens[k].kind = TokenKind::English;
        }
    }
    let ends = |t: &Token| t.kind == TokenKind::Romaji && matches!(t.raw.as_str(), "." | "!" | "?" | "[" | "]");
    // 英語ではコンマ・ピリオドの後ろに空白を入れる。すぐ後ろに字が続く , . は日本語の 、 。 の打ち方 (OK、了解・API、DB、UI)
    let tight: Vec<bool> = (0..tokens.len()).map(|k| {
        tokens[k].kind == TokenKind::Romaji && matches!(tokens[k].raw.as_str(), "," | ".")
            && tokens.get(k + 1).and_then(|t| t.raw.chars().next()).is_some_and(|c| c.is_ascii_alphanumeric() || !c.is_ascii())
    }).collect();
    let mut start = 0;
    while start < tokens.len() {
        let end = (start..tokens.len()).find(|&k| ends(&tokens[k])).map_or(tokens.len(), |k| k + 1);
        // 2026-10-30: 英語の文の途中 (確定した it's + 空白 のあとに correct.tokanozyohaitta.) の最初の文は、すぐ後ろに字が続く . も
        // 英語の文の終わりの . (。 にしない)。. を打った時点では後ろが日本語かは分からない。日本語の手がかりが文の中にあれば今までどおり
        let japanese_sentence = if start == 0 && in_english_sentence() {
            japanese_evidence(&tokens[start..end])
        } else {
            (start == 0 && JAPANESE_BEFORE.get()) || tight[start..end].contains(&true) || japanese_evidence(&tokens[start..end])
        };
        if !japanese_sentence {
            for k in start.max(1)..end {
                if tokens[k].kind == TokenKind::Romaji && matches!(tokens[k].raw.as_str(), "," | ".") && tokens[k - 1].kind == TokenKind::English {
                    tokens[k].kind = TokenKind::English;
                }
            }
        }
        start = end;
    }
    tokens
}

/// 文の中に、日本語の文だとはっきり分かる手がかりがあるか。英語の文にも、ローマ字で読める語 (in・to・Osaka・ramen) や
/// 日本語の語 (I like 寿司, ...) は混ざるので、ローマ字の語があるだけでは日本語の文としない。手がかりにするのは、
/// 英字の語にすき間なくつながったローマ字 (ashitaha+html・css+woyaru)、は・を で終わる語 (kyouha)、
/// です・ます・した を含む語、10 字以上のローマ字の語 (watashinoyumehato)、打ったかな
fn japanese_evidence(tokens: &[Token]) -> bool {
    let letters = |t: &Token| t.kind == TokenKind::Romaji && !t.raw.is_empty() && t.raw.chars().all(|c| c.is_ascii_alphabetic());
    let mut k = 0;
    while k < tokens.len() {
        if !letters(&tokens[k]) {
            if tokens[k].kind == TokenKind::Romaji && tokens[k].raw.chars().any(|c| !c.is_ascii()) {
                return true;
            }
            k += 1;
            continue;
        }
        let first = k;
        while k < tokens.len() && letters(&tokens[k]) {
            k += 1;
        }
        let word: String = tokens[first..k].iter().map(|t| t.raw.to_ascii_lowercase()).collect();
        let glued = (first > 0 && tokens[first - 1].kind == TokenKind::English && tokens[first - 1].raw.chars().last().is_some_and(|c| c.is_ascii_alphanumeric()))
            || (k < tokens.len() && tokens[k].kind == TokenKind::English && tokens[k].raw.chars().next().is_some_and(|c| c.is_ascii_alphanumeric()));
        let shaped = word.len() >= 10 || (word.len() >= 4
            && (word.ends_with("ha") || word.ends_with("wo") || word.starts_with("wo")
                || ["desu", "masu", "shita", "sita", "mashi", "deshi"].iter().any(|e| word.contains(e))));
        if glued || shaped {
            return true;
        }
    }
    false
}

/// ピリオドで終わる英語の略語。打ったピリオドまで英字のまま入れる (ex. → エx。 にしない)。
/// 日本語の語尾と区別がつかないもの (no. = の。、min. = …みん。) は入れない
const ABBREVIATIONS: &[&str] = &[
    "ex.", "e.g.", "i.e.", "etc.", "vs.", "cf.", "approx.", "fig.", "figs.", "eq.", "ref.", "refs.", "vol.", "pp.",
    "mr.", "mrs.", "ms.", "dr.", "prof.", "jr.", "sr.", "inc.", "ltd.", "corp.", "dept.", "est.", "avg.", "sec.",
    "ch.", "a.m.", "p.m.", "u.s.", "u.k.", "e.x.",
];

/// raw[..end] が略語で終わり、その前が語の切れ目なら略語の始まりの位置
fn abbreviation_start(raw: &str, end: usize) -> Option<usize> {
    let lower = raw[..end].to_ascii_lowercase();
    for abbreviation in ABBREVIATIONS {
        if !lower.ends_with(abbreviation) {
            continue;
        }
        let start = end - abbreviation.len();
        if start == 0 {
            return Some(start);
        }
        let previous = raw.as_bytes()[start - 1];
        if !previous.is_ascii_alphabetic() {
            return Some(start);
        }
        // 前が英字なら、その英字の連続がローマ字として読み切れるときだけ (korehaex. → これは + ex.)
        let run_start = raw[..start].rfind(|c: char| !c.is_ascii_alphabetic()).map_or(0, |i| i + 1);
        let (tokens, flags) = segment_run_raw(&raw[run_start..start], style_for_abbreviation());
        if tokens.iter().all(|t| t.kind == TokenKind::Romaji) && !flags.iter().any(|f| *f) {
            return Some(start);
        }
    }
    None
}

thread_local! {
    static ABBREVIATION_STYLE: std::cell::Cell<Option<Style>> = const { std::cell::Cell::new(None) };
}

fn style_for_abbreviation() -> Style {
    ABBREVIATION_STYLE.get().unwrap_or_else(style)
}

/// アクセント付きのラテン文字 (ñ é ü ø ß …)
fn is_accented_latin(c: char) -> bool {
    !c.is_ascii() && c.is_alphabetic() && ('\u{00C0}'..='\u{024F}').contains(&c) && c != '\u{00D7}' && c != '\u{00F7}'
}

/// 2026-10-13: 大文字で始まる語のすぐ後ろに来やすい日本語の頭 (助詞・敬称・する)。Figma|で、Suica|の、Qwen|した、K|の
const CAP_BOUNDARY: &[&str] = &["ha", "ga", "wo", "no", "ni", "de", "to", "mo", "he", "ya", "ka", "tte", "sann", "san", "kunn", "kun",
    "tyann", "chann", "chan", "sama", "sita", "shita", "suru", "site", "shite", "dato", "datte", "kara", "made", "dake", "toka", "nado", "yori"];

const STRONG_BOUNDARY: &[&str] = &["ha", "ga", "wo", "no", "ni", "de", "to", "mo", "he"];

/// 2026-10-13: 英単語が、l・x で打った小さい っ (ltu・ltsu・xtu・xtsu) や x で打った小さいかな (xa・xya) の頭の l・x で終わる区切り (moral + tute、max + abaito) は割高に。
/// 小書きを l・x で明示して打つのは日本語 (小書きは x でも l でも打たれる。moraltute → もらって)。
/// l・x の手前までがローマ字で読めるときだけ (mora + ltu)。tmux + tsukatteru の tmu は読めないので英単語のまま
fn splits_small_tsu(lower: &str, i: usize, j: usize) -> i64 {
    if j == 0 || j - 1 <= i { return 0; }
    let rest = &lower[j - 1..];
    // 2026-10-13 夜: x で打つ小さいかな (xa = ぁ・xya = ゃ) も同じ (まぁ = ma + xa を max + a にしない。まぁバイトでも)
    let small = ["ltu", "ltsu", "xtu", "xtsu", "xa", "xi", "xu", "xe", "xo", "xya", "xyu", "xyo", "xwa"].iter().any(|p| rest.starts_with(p));
    if small && native_romaji_readable(&lower[i..j - 1], false) { 300 } else { 0 }
}

/// 2026-10-13: t で終わる英単語のすぐ後ろが ch + 母音 (mat + ちゃ、it + ち、bot + ち) なら割高に (1/100 単位)。
/// tch と打つのは英単語の一部 (match) か っち (matcha・botchi) で、t で終わる語 + ち と割ることはまずない
fn splits_tch(lower: &str, j: usize) -> i64 {
    let b = lower.as_bytes();
    if j < 1 || b[j - 1] != b't' { return 0; }
    let rest = &lower[j..];
    // 打っている途中で ch・c で止まっている (metch) ときも同じ (母音が来る前に met を英字にしない)
    let pending = RUN_AT_END.get() && !FINISHING.get() && (rest == "ch" || rest == "c");
    if pending || (rest.starts_with("ch") && b.get(j + 2).is_some_and(|&c| is_vowel(c))) { 200 } else { 0 }
}

/// 2026-10-31: j から後ろが日本語として読めるか。並びの終わりまでローマ字として読めるか (suffixes[j])、
/// 読めるローマ字の並びのすぐ後ろに表の英単語 (3 字以上) が来るなら読めるとみなす (並びの終わりまでだけを見ると、
/// 同じ入力の後ろに英単語があるときは、いつも読めないことになっていた)。見るのは 40 字先まで
fn japanese_until_english(lower: &str, j: usize, suffixes: &[bool]) -> bool {
    if suffixes[j] { return true; }
    let n = lower.len();
    ((j + 1)..n.min(j + 40)).any(|p| lower.is_char_boundary(p) && native_romaji_readable(&lower[j..p], false)
        && ((p + 3)..=n.min(p + 30)).any(|q| lower.is_char_boundary(q) && is_lexicon_word(&lower[p..q])))
}

/// 名前のすぐ後ろに付く付属語のローマ字の打ち方: CAP_BOUNDARY と、足りない物を主辞書の品詞から機械で足した表 (noun_tails.txt。だった・なら・くらい …)
fn noun_tails() -> &'static [&'static str] {
    static TABLE: std::sync::OnceLock<Vec<&'static str>> = std::sync::OnceLock::new();
    TABLE.get_or_init(|| CAP_BOUNDARY.iter().copied().chain(include_str!("noun_tails.txt").lines().filter(|l| !l.starts_with('#')).collect::<Vec<_>>()).collect())
}

fn cap_boundary(s: &str) -> bool {
    CAP_BOUNDARY.iter().any(|b| s.starts_with(b))
}

/// 2026-10-13: 区切りの計算で英語にする 2 文字の語。ローマ字として読めないものだけが効く (o+r の r が読めない文字として残るより安く)
const TWO_LETTER_DP: &[&str] = &["or", "at", "if", "of", "up", "us", "id", "ok", "by", "my", "it", "is", "as", "am"];

/// 2026-11-27: 区切りの計算で英字にする略語の長さの上限 (これ以下の分野の略語は、表記を日本語にすき間なくつながるときだけ大文字にする)
const SHORT_ABBREVIATION_MAX: usize = 3;

/// 2026-11-27: 分野を選ばなくても英字にする 2〜3 字の略語 (技術の文でよく打つもの)。ローマ字として読めるもの (ui・qa) は区切りの計算では効かない
const SHORT_ABBREVIATIONS: &[&str] = &["os", "ux", "ui", "eq", "ip", "db", "pc", "pr", "qa", "tv", "vr", "ec", "iq", "adb", "ssh", "ftp", "dns", "vpn", "npm"];

/// 2026-11-27: 区切りの計算で英字にしてよい略語か (コードの表・よく打つ分野の略語の表の 3 字まで・表記直しの表の 2〜3 字の全部大文字の語)
fn short_abbreviation(w: &str) -> bool {
    static SET: OnceLock<HashSet<String>> = OnceLock::new();
    (2..=SHORT_ABBREVIATION_MAX).contains(&w.len()) && (SET.get_or_init(|| {
        SHORT_ABBREVIATIONS.iter().map(|w| w.to_string())
            .chain(domain_abbreviations().iter().filter(|(lower, _)| lower.len() <= SHORT_ABBREVIATION_MAX).map(|(lower, _)| lower.clone()))
            .collect()
    }).contains(w) || caps_abbreviation(w) || test_short_abbreviation(w))
}

#[cfg(test)]
thread_local! {
    /// 試験だけで足す 2〜3 字の略語 (本物の分野の略語の表は、分野を選んだときだけ読むため)。試験の糸ごと
    static TEST_SHORT_ABBREVIATIONS: std::cell::RefCell<Vec<&'static str>> = const { std::cell::RefCell::new(Vec::new()) };
}

#[cfg(test)]
fn test_short_abbreviation(w: &str) -> bool {
    TEST_SHORT_ABBREVIATIONS.with(|list| list.borrow().iter().any(|x| *x == w))
}

#[cfg(not(test))]
fn test_short_abbreviation(_: &str) -> bool {
    false
}

/// 英文の途中で英語として扱う 2 文字の語 (ふだんは短すぎて英語と判定しない)
const TWO_LETTER_WORDS: &[&str] = &[
    "am", "an", "as", "at", "be", "by", "do", "go", "he", "if", "in", "is", "it", "me", "my", "no", "of", "ok", "on", "or", "so",
    "to", "up", "us", "we",
];

thread_local! {
    /// 2026-10-13: 今区切っている英字の連続が入力の末尾か (英単語の頭 = 打っている途中の語、は末尾でだけ認める。Dde-ta の Dde を英字にしない)
    static RUN_AT_END: std::cell::Cell<bool> = const { std::cell::Cell::new(true) };
}

thread_local! {
    /// 2026-12-29: 今区切っている英字の連続のすぐ後ろが - (ー) か。英字の連続は - で切れるので、中からは見えない
    static RUN_BEFORE_HYPHEN: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
}

thread_local! {
    /// 2026-10-13: 今区切っている英字の連続のすぐ後ろが数字か (Qwen3.6 の Qwen は読める続きでも 1 語に。USB-Cke- の - の前ではしない)
    static RUN_BEFORE_DIGIT: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
}

thread_local! {
    /// Space を押した時点の区切りか (末尾の n 1 つの扱いだけが変わる)
    static FINISHING: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
    /// かなとして読める所を英語の句にしない区切りか (kana_first)
    static KANA_FIRST: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
}

/// 2026-12-23: f の間の打ち終えの区切りでは、ふつうの区切りで全部がかなとして読める所 (末尾の n・打ちかけの子音 1 字を含む) を、英語の句にしない。
/// 手が止まったときと Enter の確定に使う (そこまでかなで見えていた日本語を、英語に替えない)。どちらにも読める並びを英語の句にするのは Space
pub fn kana_first<T>(f: impl FnOnce() -> T) -> T {
    let before = KANA_FIRST.replace(true);
    let out = f();
    KANA_FIRST.set(before);
    out
}

/// ん を nn と打つ人か (設定の kunrei_nn、音ごとの推定で n 1 つに加点がある人)
fn nn_typist(style: Style) -> bool {
    style.kunrei_nn || (style.adaptive.is_some() && style.penalty("n") > 0)
}

/// lower[i..j] が n で終わる英単語で、すぐ後ろが n + 母音 (mainni = main + に) のとき、nn と打つ人には英語と読むか。
/// ローマ字としては ま・い・nn・い とも読めるので、まいんい が日本語の語にならないときだけ (english_n_split.txt)
fn n_split_english(lower: &str, i: usize, j: usize, style: Style) -> bool {
    let b = lower.as_bytes();
    if !nn_typist(style) || j + 1 >= b.len() || b[j] != b'n' || !is_vowel(b[j + 1]) {
        return false;
    }
    let w = &lower[i..j];
    words().n_split.get(w).is_some_and(|v| v.as_bytes().contains(&b[j + 1])) && !n_straddles_japanese_head(lower, i, j)
}

/// 2026-11-23: ん をまたぐ読みが日本語の語の頭としてよく出るときは、n_split を当てない (日本語の Wikipedia の語の頭の 3 音の回数、japanese_heads.txt)。
/// 英単語の最後の音 + ん + 後ろの母音 (titan + に の た・ん・い = 単位、taken + に の け・ん・い = 権威) は、英単語の頭から読んだ読み (ちたんい) とは別に
/// 英単語の途中から始まる日本語の語になりうる。english_n_split.txt は英単語の頭から読んだ読みだけを JMdict で確かめているので、ここで見る
/// (訓令式＋nn で 町単位で = matitannide が、ま + titan + に + で になっていた。titan は英語以外の言語の表の語)。
/// 線 (N_SPLIT_HEAD_FLOOR) は 200・500・1,000 を比べ、日本語の文 (Wikipedia の節 4 万) で直る数が同じで、英単語 + に・の の組で英字でなくなる語が最も少ない 1,000
/// (main + に の い・ん・い 121 は英語のまま)
const N_SPLIT_HEAD_FLOOR: u32 = 1000;

fn n_split_head_floor() -> u32 {
    static FLOOR: OnceLock<u32> = OnceLock::new();
    *FLOOR.get_or_init(|| test_env("AZK_N_SPLIT_HEAD").and_then(|s| s.trim().parse().ok()).unwrap_or(N_SPLIT_HEAD_FLOOR))
}

/// lower[i..j] (n で終わる英単語) の最後の音 (n の前の 1 音) から 3 音 (その音・ん・後ろの音) が、日本語の語の頭として線より多く出るか
fn n_straddles_japanese_head(lower: &str, i: usize, j: usize) -> bool {
    let floor = n_split_head_floor();
    if floor == 0 || j < i + 2 { return false; }
    let end = j - 1;
    let table = romaji_kana_table();
    let Some(start) = (end.saturating_sub(4).max(i)..end).find(|&k| lower.get(k..end).is_some_and(|key| table.contains_key(key))) else { return false };
    let morae = kana_morae(lower, start, 3);
    morae.len() == 3 && morae[1] == "ん" && japanese_head_count(&morae.concat()) > floor
}

/// 末尾の n 1 つを ん と読むときの加点 (1/100 単位)。nn と打つ人だけ。英単語 (加点 100) より高くする
fn finishing_n_penalty(style: Style) -> i64 {
    if style.kunrei_nn {
        200
    } else if nn_typist(style) {
        200 + style.penalty("n")
    } else {
        0
    }
}

/// Space を押した時点の区切り (末尾の n 1 つを、nn と打つ人には英語のしるしとして見る)。
/// 2026-11-08 (仕事 12): 空白なしで打った英語の句 (seeyoutomorrow) は、英語の語ごとの英字の区切りにする (english_phrases)
pub fn segment_finishing(raw: &str) -> Vec<Token> {
    segment_finishing_with_spaces(raw).0
}

/// 打ち終えたときの区切りと、英語の句の語の切れ目 (打った列のバイトの位置。変換サーバーへ入れるとき、ここに半角の空白を入れる)
pub fn segment_finishing_with_spaces(raw: &str) -> (Vec<Token>, Vec<usize>) {
    let (tokens, spaces, _) = finishing_phrases(raw);
    (tokens, spaces)
}

/// 打った列に、空白なしで打った英語の句があるか (空白を入れない、Backspace で戻した句も)
pub fn has_finishing_phrase(raw: &str) -> bool {
    finishing_phrases(raw).2.is_some()
}

/// segment_finishing_with_spaces と、最後の句の最後の語の始まり (空白を入れない句も)
fn finishing_phrases(raw: &str) -> (Vec<Token>, Vec<usize>, Option<usize>) {
    LEADING_REPAIRED.set(false);
    let found = phrases_in_finishing(raw);
    if found.2.is_some() || !LEADING_REPAIRED.get() { return found; }
    // 先頭の英単語の境目を見直した列は、見直す前の区切りなら英語の句になるかも見る (英単語 2 つ + 助詞の 2 つ目をかなに読むと、句に見えなくなる)
    let before = without_leading_repair(|| phrases_in_finishing(raw));
    if before.2.is_some() { before } else { found }
}

fn phrases_in_finishing(raw: &str) -> (Vec<Token>, Vec<usize>, Option<usize>) {
    FINISHING.set(true);
    let tokens = segment(raw);
    FINISHING.set(false);
    let tokens = keep_trailing_stray(raw, tokens);
    // 2026-11-11: 製品名 (aftereffects → After Effects) があれば、それを使う (英語の句の分けはしない)
    let (tokens, spaces, matched, _) = product_phrases(raw, tokens);
    if matched {
        let last = spaces.last().copied();
        return (tokens, spaces, last);
    }
    english_phrases(raw, tokens)
}

/// 2026-11-19: 打ち終えたときの区切りで当てた製品名の (打った綴り, 表記) (aftereffects, After Effects)。確定の直後の Backspace で戻す形と、
/// この IME の間は当てない綴りに使う (undo_for_spaces)
pub fn finishing_products(raw: &str) -> Vec<(String, String)> {
    FINISHING.set(true);
    let tokens = segment(raw);
    FINISHING.set(false);
    product_phrases(raw, keep_trailing_stray(raw, tokens)).3
}

/// 2026-11-19 (まとめ役の rc-next 234b9b9 の見直しの 3): 空白を入れて確定した直後の Backspace で戻す形と、この IME の間は当てない並び。
/// 英語の句は、空白を抜いた形と、空白を含む英字の並び (phrase_runs)。製品名 (products が空でない) は、表記を打った綴り (小文字) に戻し
/// (After Effects → aftereffects。前は空白を抜くだけで AfterEffects に戻していた)、当てた綴りそのもの (aftereffects・windows11) を覚える
/// (前は空白の前後の英字の並びを覚えていて、aftereffectsde・windows のように当てる綴りと違い、次も当たっていた)
pub fn undo_for_spaces(text: &str, raw: &str, spaces: &[usize], products: &[(String, String)]) -> (String, Vec<String>) {
    if products.is_empty() {
        return (text.replace(' ', ""), phrase_runs(raw, spaces));
    }
    let mut plain = text.replace(' ', "");
    let mut runs: Vec<String> = vec![];
    for (piece, form) in products {
        let joined = form.replace(' ', "");
        if let Some(at) = plain.find(&joined) {
            plain.replace_range(at..at + joined.len(), piece);
        }
        if !runs.contains(piece) { runs.push(piece.clone()); }
    }
    (plain, runs)
}

/// 2026-11-11: 打っている途中の区切り (segment) に、製品名の表の表記を当てたもの (打ち終える前にも After Effects と見せ、Enter でもその表記で確定する)
pub fn segment_with_products(raw: &str) -> (Vec<Token>, Vec<usize>) {
    let (tokens, spaces, _, _) = product_phrases(raw, segment(raw));
    (tokens, spaces)
}

/// 2026-11-11 (After Effects などが入らない件・まとめ役 09:42): ソフト・アプリ・サービスの製品名の表 (english_products.txt。
/// tools/core_products) の、空白を含む表記 (After Effects・DaVinci Resolve・Windows 11)。打つ綴り (小文字の英数字だけ: aftereffects) → 表記。
/// 表記は英数字の語を空白 1 つで並べたものだけ (記号の入る表記は字数が変わるので入れない)。1 語の表記は表記直しの表 (canonical_case) で扱う
fn parse_product_table(text: &str) -> HashMap<String, String> {
    text.lines().map(str::trim)
        .filter(|l| !l.starts_with('#') && l.contains(' ') && !l.contains("  ") && l.bytes().all(|b| b.is_ascii_alphanumeric() || b == b' ')
            && l.as_bytes()[0].is_ascii_alphabetic())
        .map(|l| (l.replace(' ', "").to_ascii_lowercase(), l.to_string()))
        .filter(|(key, _)| key.len() <= PRODUCT_MAX_LETTERS)
        .collect()
}

/// 製品名の打つ綴りの字数の上限
const PRODUCT_MAX_LETTERS: usize = 40;

thread_local! {
    /// 試験で使う製品名の表 (set_test_products)
    static TEST_PRODUCTS: std::cell::RefCell<Option<HashMap<String, String>>> = const { std::cell::RefCell::new(None) };
}

#[cfg(test)]
pub fn set_test_products(forms: &[&str]) {
    TEST_PRODUCTS.with(|t| *t.borrow_mut() = Some(parse_product_table(&forms.join("\n"))));
}

fn product_form(spelling: &str) -> Option<String> {
    if cfg!(test) {
        if let Some(found) = TEST_PRODUCTS.with(|t| t.borrow().as_ref().map(|table| table.get(spelling).cloned())) { return found; }
    }
    static TABLE: OnceLock<HashMap<String, String>> = OnceLock::new();
    TABLE.get_or_init(|| {
        let dir = test_env("AZK_WORDS_DIR").map(std::path::PathBuf::from).or_else(dll_dir);
        parse_product_table(&dir.and_then(|d| std::fs::read_to_string(d.join("english_products.txt")).ok()).unwrap_or_default())
    }).get(spelling).cloned()
}

/// 打った列のうち、製品名の表の打つ綴りと同じ所を、表記の語ごとの英字の区切りにする (語は表記の大文字小文字。打った字と大文字小文字だけ違い、字数は同じ)。
/// 見るのは、英数字の並びの頭か、かな (ローマ字) の語のすぐ後ろから始まり、区切りの境目で終わる所 (後ろは並びの終わり・英数字でない字・かなの語)。
/// いちばん長い綴りを採る。小文字と数字だけで打った所だけ (大文字を交ぜて打った綴りはそのまま)。表記直しの設定 (english_case_fix) がオフなら何もしない。
/// 確定の直後の Backspace で空白なしに戻した並びは、この IME の間は当てない (英語の句と同じ DECLINED_PHRASES)。
/// 返すもの: 区切り・空白を入れる所 (打った列のバイトの位置)・当てたか・当てた (打った綴り, 表記) (2026-11-19)
fn product_phrases(raw: &str, tokens: Vec<Token>) -> (Vec<Token>, Vec<usize>, bool, Vec<(String, String)>) {
    if !case_fix_enabled() || !raw.is_ascii() || tokens.is_empty() {
        return (tokens, vec![], false, vec![]);
    }
    let mut starts = Vec::with_capacity(tokens.len() + 1);
    let mut at = 0;
    for t in &tokens {
        starts.push(at);
        at += t.raw.len();
    }
    starts.push(at);
    if at != raw.len() {
        return (tokens, vec![], false, vec![]);
    }
    let bytes = raw.as_bytes();
    let (mut out, mut spaces, mut copied, mut k) = (Vec::with_capacity(tokens.len()), vec![], 0, 0);
    let mut pieces: Vec<(String, String)> = vec![];
    while k < tokens.len() {
        let p = starts[k];
        let word_start = p == 0 || !bytes[p - 1].is_ascii_alphanumeric() || tokens[k - 1].kind == TokenKind::Romaji;
        let mut found = None;
        if word_start && bytes[p].is_ascii_lowercase() {
            for e in (k + 1..=tokens.len()).rev() {
                let end = starts[e];
                let piece = &raw[p..end];
                if piece.len() > PRODUCT_MAX_LETTERS || !piece.bytes().all(|b| b.is_ascii_lowercase() || b.is_ascii_digit()) { continue; }
                if !(end == raw.len() || !bytes[end].is_ascii_alphanumeric() || tokens[e].kind == TokenKind::Romaji) { continue; }
                if DECLINED_PHRASES.with(|d| d.borrow().contains(piece)) { continue; }
                if let Some(form) = product_form(piece) {
                    found = Some((e, form));
                    break;
                }
            }
        }
        match found {
            Some((e, form)) => {
                pieces.push((raw[p..starts[e]].to_string(), form.to_string()));
                out.extend(tokens[copied..k].iter().cloned());
                let words: Vec<&str> = form.split(' ').collect();
                let mut q = p;
                for (n, w) in words.iter().enumerate() {
                    out.push(Token { raw: w.to_string(), kind: TokenKind::English });
                    q += w.len();
                    if n + 1 < words.len() { spaces.push(q); }
                }
                copied = e;
                k = e;
            }
            None => k += 1,
        }
    }
    if copied == 0 {
        return (tokens, vec![], false, vec![]);
    }
    out.extend(tokens[copied..].iter().cloned());
    (out, spaces, true, pieces)
}

/// 2026-11-08 (仕事 12): 空白なしで打った英語の句を分けるのは、小文字だけの英字の並び (英字以外の字で区切った 1 続き) がこの字数以上のとき
const PHRASE_MIN_LETTERS: usize = 6;
/// 切り方の点の幅 (-ln P の 1000 倍)。2 番目の切り方・並び全体を 1 語とみた点より、これだけよいときだけ分ける
const PHRASE_MARGIN: i64 = 2000;
/// めったに出ない語 (-ln P(w) の 1000 倍がこれより大きい。表の 4 字以上の英単語は除く) を含む切り方は採らない
const PHRASE_RARE_WORD: u32 = 13000;
/// 今の区切りで表の英単語になっている語のうち、中で切らない (まとめる) 語の字数。つないだ綴りが表 (社名の表を除く) にあればまとめる字数も同じ
const PHRASE_KEEP_LETTERS: usize = 7;
/// 続く語が表にこの数以上ある語 (the・to・is) の後ろでは、表に無い並びも採る。表に残したのは、語だけの点と順が替わる組だけなので、
/// そういう語の後ろに無い組は、見たことが無いしるしにならない
const PHRASE_OPEN_NEXT: usize = 500;
/// 日本語として読んだ値段 (embedded::japanese_cost。-ln P の 1000 倍に直す) より、これだけ安い句だけを分ける
const PHRASE_OVER_JAPANESE: i64 = 3000;
/// ' を省いて打った形 (dont) を句の語とみるのは、元の語 (don't) の点がこの値以下のとき
const PHRASE_BARE_WORD: u32 = 10000;

/// 2026-11-08 (仕事 12): 設定 input.english_phrase_spaces (初期値オン)。試験のビルドではいつもオン (次の語の表を読ませた試しのときだけ効く)
pub(crate) fn phrase_spaces_enabled() -> bool {
    static ENABLED: OnceLock<bool> = OnceLock::new();
    *ENABLED.get_or_init(|| crate::engine::fixed_test_setting("english") || shared::AppConfig::read_or_default().input.english_phrase_spaces)
}

thread_local! {
    /// 2026-11-08 (仕事 12): 空白を入れた直後の Backspace で空白なしに戻した並び (小文字)。この IME の間は、同じ並びに空白を入れない
    static DECLINED_PHRASES: std::cell::RefCell<HashSet<String>> = std::cell::RefCell::new(HashSet::new());
}

/// 空白を入れた英語の句を、確定の直後の Backspace で空白なしに戻した (composition.rs の UndoAutocorrect)
pub fn decline_phrase(run: &str) {
    DECLINED_PHRASES.with(|d| { d.borrow_mut().insert(run.to_ascii_lowercase()); });
}

/// 2026-12-25: 英語の句の並びの字か。英字と、英字に挟まれた ' (can't の ')
fn phrase_letter(bytes: &[u8], at: usize) -> bool {
    let letter = |at: usize| bytes.get(at).is_some_and(u8::is_ascii_alphabetic);
    letter(at) || (bytes.get(at) == Some(&b'\'') && at > 0 && letter(at - 1) && letter(at + 1))
}

/// at から続く、英語の句の並びの終わり
fn phrase_end(bytes: &[u8], at: usize) -> usize {
    (at..bytes.len()).find(|&k| !phrase_letter(bytes, k)).unwrap_or(bytes.len())
}

/// 英語の句として見る長さの、小文字と ' だけの並びか
fn phrase_run(run: &str) -> bool {
    run.len() >= PHRASE_MIN_LETTERS && run.bytes().all(|c| c.is_ascii_lowercase() || c == b'\'')
}

/// 2026-11-08 (仕事 12): 空白を入れた所 (segment_finishing_with_spaces の 2 つめ) を含む英字の並び (小文字。英字に挟まれた ' も含む)
pub fn phrase_runs(raw: &str, spaces: &[usize]) -> Vec<String> {
    let bytes = raw.as_bytes();
    let mut runs: Vec<String> = vec![];
    for &at in spaces {
        let mut i = at.min(bytes.len());
        while i > 0 && phrase_letter(bytes, i - 1) { i -= 1; }
        let run = raw[i..phrase_end(bytes, i)].to_ascii_lowercase();
        if !runs.contains(&run) { runs.push(run); }
    }
    runs
}

/// 英語の句を切るのに使う、英語の次の語の表 (next_en.hwn) の引き方。試験では小さな表に差し替える
trait PhraseTable {
    fn find(&self, word: &str) -> Option<usize>;
    fn uni(&self, id: usize) -> u32;
    fn mult(&self, id: usize) -> u32;
    fn successors(&self, id: usize) -> HashMap<usize, u32>;
}

impl PhraseTable for super::next_word::Table {
    fn find(&self, word: &str) -> Option<usize> { self.spell_find(word) }
    fn uni(&self, id: usize) -> u32 { self.spell_uni(id) }
    fn mult(&self, id: usize) -> u32 { self.spell_mult(id) }
    fn successors(&self, id: usize) -> HashMap<usize, u32> { self.spell_successors(id) }
}

/// 2026-12-25: 句の切り方が引く英語の表。次の語の表の ' 入りの語を、' を省いた形でも引ける (dont で don't の番号)。
/// 次の語の表に dont を足さないのは、つづりの指摘 (dont → don't) と次の語の候補も同じ表を引くため
struct EnglishPhrases { table: &'static super::next_word::Table, bare: HashMap<String, usize> }

impl PhraseTable for EnglishPhrases {
    fn find(&self, word: &str) -> Option<usize> { self.table.spell_find(word).or_else(|| self.bare.get(word).copied()) }
    fn uni(&self, id: usize) -> u32 { self.table.spell_uni(id) }
    fn mult(&self, id: usize) -> u32 { self.table.spell_mult(id) }
    fn successors(&self, id: usize) -> HashMap<usize, u32> { self.table.spell_successors(id) }
}

/// 英語の句の表 (初めて使うときに作る。英語の次の語の表が無ければ None)
fn english_phrase_table() -> Option<&'static EnglishPhrases> {
    static TABLE: OnceLock<Option<EnglishPhrases>> = OnceLock::new();
    TABLE.get_or_init(|| {
        let table = super::next_word::spell_tables().iter().find(|t| t.spell_language() == "en")?;
        let bare = bare_words(table.spell_words(), &|id| table.spell_uni(id), &|id| table.spell_word(id), &|w: &str| table.spell_find(w).is_some() || self::words().set.contains(w) || self::words().latin.contains(w));
        Some(EnglishPhrases { table, bare })
    }).as_ref()
}

/// 表の語 (数・番号ごとの点と語) から、' を省いた形でも引ける ' 入りの語。語は 1 つも名指ししない: ' が 1 つの英字の語で、点が PHRASE_BARE_WORD 以下、
/// ' を外した綴りがほかの語 (taken) でないもの。can't・I'll・we're は、外すと別の語 (cant・ill・were) なので入らない。同じ綴りになる語が 2 つあれば、よく出る方
fn bare_words(count: usize, uni: &dyn Fn(usize) -> u32, word: &dyn Fn(usize) -> String, taken: &dyn Fn(&str) -> bool) -> HashMap<String, usize> {
    let mut found: HashMap<String, (u32, usize)> = HashMap::new();
    for (id, uni) in (0..count).map(|id| (id, uni(id))).filter(|&(_, uni)| uni <= PHRASE_BARE_WORD) {
        let word = word(id);
        let bare = word.replace('\'', "");
        if bare.len() + 1 != word.len() || !bare.bytes().all(|c| c.is_ascii_lowercase()) || taken(&bare) { continue; }
        let best = found.entry(bare).or_insert((uni, id));
        *best = (*best).min((uni, id));
    }
    found.into_iter().map(|(bare, (_, id))| (bare, id)).collect()
}

#[cfg(test)]
thread_local! {
    /// 試験で使う小さな次の語の表 (set_test_phrases)
    static TEST_PHRASES: std::cell::RefCell<Option<std::rc::Rc<TestPhrases>>> = const { std::cell::RefCell::new(None) };
}

/// 2026-12-23: 試験で、英語の句の表を小さなものに差し替える (このスレッドだけ)。句は空白で区切った語の並びで渡す
#[cfg(test)]
pub(crate) struct TestPhrases { words: Vec<String>, pairs: std::collections::HashSet<(usize, usize)> }

#[cfg(test)]
impl PhraseTable for TestPhrases {
    fn find(&self, word: &str) -> Option<usize> { self.words.iter().position(|w| w == word) }
    fn uni(&self, _id: usize) -> u32 { 1000 }
    fn mult(&self, _id: usize) -> u32 { 1000 }
    fn successors(&self, id: usize) -> HashMap<usize, u32> { self.pairs.iter().filter(|(a, _)| *a == id).map(|&(_, b)| (b, 100)).collect() }
}

/// 試験が終わったら、差し替えた表を外す
#[cfg(test)]
pub(crate) struct TestPhrasesGuard;

#[cfg(test)]
impl Drop for TestPhrasesGuard {
    fn drop(&mut self) { TEST_PHRASES.with(|t| *t.borrow_mut() = None); }
}

#[cfg(test)]
pub(crate) fn set_test_phrases(phrases: &[&str]) -> TestPhrasesGuard {
    let mut table = TestPhrases { words: vec![], pairs: Default::default() };
    for phrase in phrases {
        let ids: Vec<usize> = phrase.split(' ').map(|word| table.find(word).unwrap_or_else(|| { table.words.push(word.into()); table.words.len() - 1 })).collect();
        table.pairs.extend(ids.windows(2).map(|p| (p[0], p[1])));
    }
    TEST_PHRASES.with(|t| *t.borrow_mut() = Some(std::rc::Rc::new(table)));
    TestPhrasesGuard
}

/// 打ち終えたときの区切りのうち、空白なしで打った英語の句の並びを英語の語ごとの英字の区切りにし、語の切れ目を返す。
/// 見るのは、英字以外の字で区切った小文字だけの英字の並び (6 字以上。大文字を含む並びは今も英字の判定に入る) で、区切りがその並びの端で切れているもの。
/// 2026-12-25: 英字に挟まれた ' も並びに入れて先に見る (' で切ると、後ろの語が半端な字で始まり、句にならない)。' は次の語の表の ' 入りの語 (can't)
/// の中にだけ置ける。句にならなければ、' で切った並びごとに見る
fn english_phrases(raw: &str, tokens: Vec<Token>) -> (Vec<Token>, Vec<usize>, Option<usize>) {
    if !phrase_spaces_enabled() || !raw.is_ascii() || raw.len() < PHRASE_MIN_LETTERS {
        return (tokens, vec![], None);
    }
    #[cfg(test)]
    let test_table = TEST_PHRASES.with(|t| t.borrow().clone());
    #[cfg(test)]
    let test_table = test_table.as_deref().map(|t| t as &dyn PhraseTable);
    #[cfg(not(test))]
    let test_table: Option<&dyn PhraseTable> = None;
    let Some(table) = test_table.or_else(|| english_phrase_table().map(|t| t as &dyn PhraseTable))
        else { return (tokens, vec![], None) };
    let mut starts = Vec::with_capacity(tokens.len() + 1);
    let mut at = 0;
    for t in &tokens {
        starts.push(at);
        at += t.raw.len();
    }
    starts.push(at);
    if at != raw.len() {
        return (tokens, vec![], None);
    }
    let bytes = raw.as_bytes();
    let (mut out, mut spaces, mut copied, mut last) = (Vec::with_capacity(tokens.len()), vec![], 0, None);
    // i から j までの並びを英語の句として分ける。分けたら true
    let mut take = |i: usize, j: usize, declined: bool| -> bool {
        let run = &raw[i..j];
        let (Some(a), Some(b)) = (starts.iter().position(|&s| s == i), starts.iter().position(|&s| s == j)) else { return false };
        if !phrase_run(run) || a < copied || a >= b { return false; }
        let kana = |start: usize, end: usize| KANA_FIRST.get() && reads_as_kana(raw, start, end);
        let japanese = |run: &str| super::embedded::japanese_cost(&run.replace('\'', ""));
        if let Some(words) = phrase_words(run, &tokens[a..b], table, &is_word, &is_lexicon_word, Some(&japanese)).filter(|_| !kana(i, j)) {
            out.extend(tokens[copied..a].iter().cloned());
            let mut p = i;
            for (n, w) in words.iter().enumerate() {
                out.push(Token { raw: raw[p..p + w.len()].to_string(), kind: TokenKind::English });
                p += w.len();
                if n + 1 < words.len() {
                    last = Some(p);
                    if !declined { spaces.push(p); }
                }
            }
        } else if let Some((mixed, inner)) = phrase_mixed_enabled()
            .then(|| mixed_phrase(run, &tokens[a..b], table, &|w: &str| is_word(w) || words().context.contains(w), &is_lexicon_word, &finishing_tokens)).flatten()
            .filter(|(mixed, _)| {
                // 英字の語の始まりから終わりまで
                let length = |tokens: &[Token]| tokens.iter().map(|t| t.raw.len()).sum::<usize>();
                let english = |t: &Token| t.kind == TokenKind::English;
                let (first, end) = (mixed.iter().position(english).unwrap_or(0), mixed.iter().rposition(english).map_or(0, |k| k + 1));
                !kana(i + length(&mixed[..first]), i + length(&mixed[..end]))
            }) {
            // 2026-12-06: 日本語と同じ並びに混ざった英語の句 (ゆうべの + sunflower seeds・sunflower seeds + を) も、語の切れ目に空白を入れる
            out.extend(tokens[copied..a].iter().cloned());
            out.extend(mixed);
            last = inner.last().map(|p| i + p).or(last);
            if !declined { spaces.extend(inner.into_iter().map(|p| i + p)); }
        } else {
            return false;
        }
        copied = b;
        true
    };
    let (mut i, mut whole) = (0, 0..0);
    while i < bytes.len() {
        if !bytes[i].is_ascii_alphabetic() {
            i += 1;
            continue;
        }
        if i >= whole.end { whole = i..phrase_end(bytes, i); }
        let letters = i + bytes[i..].iter().take_while(|c| c.is_ascii_alphabetic()).count();
        // Backspace で空白なしに戻した句も、語ごとの英字の区切りにする (空白は入れない。2026-12-23: 前は句として見ず、次に打つと崩れた形に戻っていた)
        let declined = DECLINED_PHRASES.with(|d| d.borrow().contains(raw[whole.clone()].to_ascii_lowercase().as_str()));
        i = if i == whole.start && letters < whole.end && take(i, whole.end, declined) { whole.end } else { take(i, letters, declined); letters };
    }
    if last.is_none() {
        return (tokens, vec![], None);
    }
    out.extend(tokens[copied..].iter().cloned());
    (out, spaces, last)
}

/// 2026-12-23: 打った列の start から end までが、打っている途中のふつうの区切りで英字の語を含まず、全部かなとして読めるか。
/// 区切りは、その人が使わない綴り (訓令式の人の jo) を 1 字ずつに割ることがあるので、続けた字で読む。
/// 末尾の打ちかけ (次の母音を待つ子音。ねぎま + s) は、打った列の終わりにあるものだけ、読めるほうに数える
fn reads_as_kana(raw: &str, start: usize, end: usize) -> bool {
    let (mut at, mut from, mut to) = (0, None, start);
    for t in segment(raw) {
        let next = at + t.raw.len();
        if next > start && at < end {
            if t.kind != TokenKind::Romaji { return false; }
            from.get_or_insert(at);
            to = next;
        }
        at = next;
    }
    from.is_some_and(|from| native_romaji_readable(&raw[from..to], to == raw.len()))
}

/// 2026-12-23: 手が止まったときに英字で見せた英語の句。打った列の頭から、最後の句の最後の語までの区切り。
/// 打っている途中の区切り (segment) は句の表を見ないので、続きを打つと句の語がかなに崩れる。見せた所はこの区切りのまま持つ (segment_shown)
#[derive(Clone, Debug, PartialEq)]
pub struct ShownPhrase {
    tokens: Vec<Token>,
    /// ふつうの区切りでも読める列 (ho|wa|re|[you]) を、日本語より安いので句にした。続きを打っても、ふつうの区切りに戻さない
    over_reading: bool,
    /// 2026-12-30: 句でなく、列の終わりの 1 語 (resting_word)
    single: bool,
}

/// 打った列に、空白なしで打った英語の句があれば、手が止まったときに見せる形 (語の間に空白は入れない)。
/// 製品名 (After Effects) は打っている途中から表記つきで見せているので除く。かなとして読める所も除く (kana_first)。
/// 2026-12-30: 句が無ければ、列の終わりの英単語 1 語 (resting_word)
pub fn shown_phrase(raw: &str) -> Option<ShownPhrase> {
    let (mut tokens, _, last) = kana_first(|| finishing_phrases(raw));
    let Some(last) = last else { return resting_word(raw, tokens) };
    if tokens.iter().map(|t| t.raw.len()).sum::<usize>() != raw.len() || !finishing_products(raw).is_empty() { return None; }
    let mut at = 0;
    let end = tokens.iter().position(|t| { at += t.raw.len(); at > last })?;
    let english = |tokens: &[Token]| tokens.iter().flat_map(|t| vec![t.kind == TokenKind::English; t.raw.len()]).collect::<Vec<bool>>();
    let plain = keep_trailing_stray(raw, finishing_tokens(raw));
    let over_reading = !phrase_broken(&plain, &|w: &str| is_word(w) || words().context.contains(w)) && english(&plain) != english(&tokens);
    tokens.truncate(end + 1);
    Some(ShownPhrase { tokens, over_reading, single: false })
}

/// 2026-12-30: 手が止まったときに英字で見せる 1 語の、字数ごとの線。点は英語の次の語の表 (next_en.hwn) の 1 語の点
/// (-ln P × 1000。小さいほどよく使う)。7 字からは最後の線
const RESTING_SCORES: [(usize, u32); 3] = [(5, 10000), (6, 11000), (7, 12000)];
/// 2026-12-30: 点が無くても、英単語・製品名の表にあれば英字で見せる字数
const RESTING_LISTED: usize = 8;

/// 2026-12-30: 列の終わりの小文字の並びが、手が止まったときに英字で見せる 1 語になりうる形か (表は引かない)。
/// 母音で終わる並びは、そこまでが全部かなの 1 音ずつとして読めることが多いので見ない。5 字は入力の頭から打ったときだけ
fn may_rest_as_word(raw: &str) -> bool {
    let run = raw.bytes().rev().take_while(|c| c.is_ascii_lowercase()).count();
    let shortest = RESTING_SCORES[0].0;
    (run > shortest || (run == shortest && raw.len() == run)) && raw.bytes().last().is_some_and(|c| !is_vowel(c))
        && test_env("AZK_RESTING_WORD").as_deref() != Some("0")
}

/// 2026-12-30: 手が止まったときに英字で見せてよい 1 語か。どの決まりに当たるかを順に返す。whole: 入力がその 1 語だけか。
/// ① よく使う英単語 (字数ごとの線。5 字は whole のときだけ) ② 8 字以上で、英単語・製品名の表の語
/// ③ whole で 7 字以上、読みの頭の 3 音が日本語の語の頭に無い (表に無い名前)
fn resting_word_signs(word: &str, whole: bool, score: impl Fn(&str) -> Option<u32>, listed: impl Fn(&str) -> bool, heads: impl Fn(&str) -> u32) -> [bool; 3] {
    let line = RESTING_SCORES.iter().rev().find(|(letters, _)| word.len() >= *letters).map(|(_, line)| *line);
    let common = (whole || word.len() > RESTING_SCORES[0].0) && line.is_some_and(|line| score(word).is_some_and(|score| score <= line));
    let longest = RESTING_SCORES[RESTING_SCORES.len() - 1].0;
    let unheard = || {
        let morae = kana_morae(word, 0, 3);
        morae.len() == 3 && heads(&morae.concat()) == 0
    };
    [common, word.len() >= RESTING_LISTED && listed(word), whole && word.len() >= longest && unheard()]
}

fn rests_as_english(word: &str, whole: bool) -> bool {
    !learned_kana(word) && (resting_signs(word, whole).contains(&true) || test_env("AZK_RESTING_WORD").as_deref() == Some("all"))
}

/// resting_word_signs を、IME 本体の表で
fn resting_signs(word: &str, whole: bool) -> [bool; 3] {
    let english = super::next_word::spell_tables().iter().find(|t| t.spell_language() == "en");
    resting_word_signs(word, whole, |w| english.and_then(|t| t.spell_find(w).map(|id| t.spell_uni(id))), |w| words().set.contains(w), japanese_head_count)
}

/// 2026-12-30: 手が止まったときに英字で見せる、列の終わりの英単語 1 語 (document・tomorrow)。打っている途中の区切りは、最後の 1 字を次の母音を待つ
/// 打ちかけと見るので、母音で終わらない英単語がかなに割れ、同じ打鍵が Space なら英字、Enter なら見えているかな、に分かれていた。
/// 打ち終えの区切り (finishing) をいつもそのまま見せると、日本語を音の途中まで打って手が止まるだけで語尾が英字に替わる (日本語の文の打鍵の
/// 9%) ので、日本語の途中と見分けられる語だけにする (rests_as_english)。その語より前の区切りが打っている途中と違う列は、今のまま。
/// 続きを打ってかなに読めたら、ふつうの区切りに戻る (held_phrase)
fn resting_word(raw: &str, finishing: Vec<Token>) -> Option<ShownPhrase> {
    if !may_rest_as_word(raw) { return None; }
    let word = &finishing.last().filter(|t| t.kind == TokenKind::English)?.raw;
    if !raw.ends_with(word.as_str()) || !word.bytes().all(|c| c.is_ascii_lowercase()) { return None; }
    let start = raw.len() - word.len();
    if !rests_as_english(word, start == 0) { return None; }
    let english = |tokens: &[Token]| tokens.iter().flat_map(|t| vec![t.kind == TokenKind::English; t.raw.len()]).collect::<Vec<bool>>();
    let (typing, finished) = (english(&segment(raw)), english(&finishing));
    if typing.len() != raw.len() || finished.len() != raw.len() || typing[..start] != finished[..start] || !typing[start..].contains(&false) { return None; }
    if !finishing_products(raw).is_empty() { return None; }
    Some(ShownPhrase { tokens: finishing, over_reading: false, single: true })
}

/// 打った列に、英語の句になりうる長さの小文字の英字の並びがあるか (手が止まったときに句を見る時計を仕掛けるか。表は引かない)
pub fn may_have_phrase(raw: &str) -> bool {
    may_rest_as_word(raw) || phrase_spaces_enabled() && raw.is_ascii() && (raw.split(|c: char| !c.is_ascii_alphabetic()).any(phrase_run)
        || raw.split(|c: char| !(c.is_ascii_alphabetic() || c == '\'')).any(phrase_run))
}

/// 打っている途中の区切り。手が止まったときに見せた英語の句 (shown) があれば、その語は英字のまま、その後ろだけを区切る
pub fn segment_shown(raw: &str, shown: Option<&ShownPhrase>) -> Vec<Token> {
    shown.and_then(|shown| held_phrase(raw, shown)).unwrap_or_else(|| segment(raw))
}

/// segment_shown の、変換サーバーへ入れる形 (見せている句が無ければ segment_with_products と同じ)
pub fn segment_shown_with_products(raw: &str, shown: Option<&ShownPhrase>) -> (Vec<Token>, Vec<usize>) {
    match shown.and_then(|shown| held_phrase(raw, shown)) {
        Some(tokens) => (tokens, vec![]),
        None => segment_with_products(raw),
    }
}

/// 2027-01-01: 手が止まったときに英字で見せた 1 語が、ふつうの区切りとは違う所を見せているか (Esc で、見せる前の読みに戻す)。
/// 続きを打って同じ区切りになった列・英語の句は含まない
pub fn word_hides_reading(raw: &str, shown: Option<&ShownPhrase>) -> bool {
    shown.is_some_and(|shown| shown.single && held_phrase(raw, shown).is_some_and(|held| held != segment(raw)))
}

fn held_phrase(raw: &str, shown: &ShownPhrase) -> Option<Vec<Token>> {
    // 消して短くなったら、後ろの語から外す。英字の語で終わらなくなったら持たない
    let mut held = shown.tokens.clone();
    let mut end: usize = held.iter().map(|t| t.raw.len()).sum();
    while !held.is_empty() && !(end <= raw.len() && raw.is_char_boundary(end) && held.iter().flat_map(|t| t.raw.bytes()).eq(raw[..end].bytes())) {
        end -= held.pop()?.raw.len();
    }
    let last = held.last().filter(|t| t.kind == TokenKind::English)?.raw.clone();
    // 続きを打って、見せた句とふつうの区切りの食い違う所が、読めるかなと知っている語だけになったら (update + not → update のて。句にした崩れが
    // 消えた)、ふつうの区切りに戻す
    let known = |w: &str| is_word(w) || words().context.contains(w);
    let plain = segment(raw);
    let (mut at, mut spans) = (0, HashSet::new());
    for t in &held { spans.insert((at, t.raw.len(), t.kind == TokenKind::English)); at += t.raw.len(); }
    // 1 語のときは、区切りの上で 2 つに分かれていても 1 つの音として読める字 (d|hi = でぃ) を、読めない字に数えない。句は今までどおり
    let sound = |from: usize| shown.single && (2..=4).any(|len| raw.get(from..from + len).is_some_and(|unit| romaji_kana_table().contains_key(unit)));
    let mut at = 0;
    let torn = plain.iter().enumerate().any(|(k, t)| {
        let (from, english) = (at, t.kind == TokenKind::English);
        at += t.raw.len();
        from < end && !spans.contains(&(from, t.raw.len(), english))
            && if english { !known(&t.raw.to_ascii_lowercase()) } else { k + 1 < plain.len() && stray_consonant(&plain, k) && !sound(from) }
    });
    let rest = &raw[end..];
    if rest.is_empty() { return Some(held); }
    if !torn && !shown.over_reading { return None; }
    // 末尾の子音 1 字は打ちかけなので、崩れに数えない
    let broken = |tokens: &[Token]| {
        let pending = tokens.last().is_some_and(|t| t.kind == TokenKind::Romaji && t.raw.len() == 1);
        phrase_broken(&tokens[..tokens.len() - usize::from(pending)], &known)
    };
    let mut tail = segment(rest);
    // 句の最後の語が打ちかけだった (see + ds・log + in): 続きと合わせたふつうの区切りが、その語より長い英字の語で始まるなら、それを使う
    if rest.as_bytes()[0].is_ascii_lowercase() {
        let joined = segment(&raw[end - last.len()..]);
        if joined.first().is_some_and(|t| t.kind == TokenKind::English && t.raw.len() > last.len()) && !broken(&joined) {
            held.pop();
            tail = joined;
        }
    }
    held.extend(tail);
    Some(held)
}

/// 2026-12-06: 日本語に混ざった英語の句の分け (mixed_phrase)。開発用の切り替え AZK_PHRASE_MIXED=0 で前と同じ (試験のビルドだけ)
fn phrase_mixed_enabled() -> bool {
    test_env("AZK_PHRASE_MIXED").as_deref() != Some("0")
}

/// 打ち終えの区切り (english_phrases の前と同じ。mixed_phrase で前後の日本語と英語の句を区切り直すとき)
fn finishing_tokens(text: &str) -> Vec<Token> {
    let finishing = FINISHING.get();
    FINISHING.set(true);
    let tokens = segment(text);
    FINISHING.set(finishing);
    tokens
}

/// 英語の句のすぐ後ろに来る日本語の頭 (助詞・助動詞・する)。手 B で、句の後ろを日本語とみる切れ目
const MIXED_AFTER: &[&str] = &["wo", "ga", "no", "ni", "de", "to", "wa", "ha", "mo", "he", "ya", "kara", "made", "yori", "tte", "desu", "da",
    "suru", "sita", "shita", "site", "shite", "simasu", "shimasu"];
/// 英語の句のすぐ前の日本語の終わり (助詞)。手 B で、句の前を日本語とみる切れ目
const MIXED_BEFORE: &[&str] = &["no", "wa", "ha", "ga", "wo", "ni", "de", "to", "mo", "he", "ya"];

/// 手 A で、前後の日本語とみた所が英単語の並び (to・a・to be) とも読めるなら見ない、その所の字数の上限 (長い日本語のローマ字は
/// たまたま英単語に切れる (wok + atta) ので見ない)
const MIXED_ENGLISH_TAIL: usize = 4;

/// 手 B で区切り直した句の語の字数の下限 (日本語の ん・に の n を英語の in に取る形 (record + in + が) を採らない)
const MIXED_MIN_WORD: usize = 3;

/// text (空でない) の全部が、英語の次の語の表の語 (2 字以上と a・i) の並びとして読めるか。手 A で、前後の日本語とみた所が
/// 英語の句の続き (to・to be・a) かもしれないときは見ないため
fn all_table_words(text: &str, table: &dyn PhraseTable) -> bool {
    if text.is_empty() { return false; }
    let n = text.len();
    let mut ok = vec![false; n + 1];
    ok[0] = true;
    for i in 0..n {
        if !ok[i] { continue; }
        for j in i + 1..=(i + 20).min(n) {
            let w = &text[i..j];
            if (w.len() >= 2 || w == "a" || w == "i") && table.find(w).is_some() { ok[j] = true; }
        }
    }
    ok[n]
}

/// 今の区切りが崩れているか (表に無い英字の語か、読めない子音 1 字。英字の語のすぐ前の子音 1 字 (abou|t|[the]) も)
fn phrase_broken(toks: &[Token], known: &dyn Fn(&str) -> bool) -> bool {
    toks.iter().enumerate().any(|(j, t)| match t.kind {
        TokenKind::English => !known(&t.raw.to_ascii_lowercase()),
        TokenKind::Romaji => stray_consonant(toks, j) || (t.raw.len() == 1 && t.raw.bytes().all(|c| c.is_ascii_lowercase() && !is_vowel(c) && c != b'n')
            && toks.get(j + 1).is_some_and(|next| next.kind == TokenKind::English)),
    })
}

/// 2026-12-06 (作者 13:32・まとめ役 13:37): 日本語と同じ並びに混ざった、空白なしの英語の句を分ける (打ち終えの区切りだけ)。
/// 並び全体が英語の句でない (かなと英字が混ざる) ときに english_phrases から呼ぶ。返すのは並びの区切りと、並びの中の空白の位置。
/// - 手 A (今の区切りが崩れていない: yu|u|be|no|[sunflower]|[seeds]・[sunflowerseeds]|wo): 続いた英字の語のまとまりが並びに 1 つだけで、
///   前の日本語が助詞で終わり (MIXED_BEFORE)、後ろの日本語が助詞・助動詞で始まる (MIXED_AFTER) とき、そのまとまりだけを 1 つの並びとみて
///   phrase_words で分ける (表の 1 語は割らない・つないだ綴りが表の語ならまとめる、は同じ)。英語の句の a・to などが かな に読まれた並び
///   (a|[few]|[years]・[all]|[items]|to|[all]) は、前後が助詞でないか英字のまとまりが 2 つあるので見ない
/// - 手 B (崩れている: ra|i|n|[bowtrout]|wo|…): 並びを [日本語][英語の句][日本語] に切る所を探す。前の日本語は助詞で終わる
///   (MIXED_BEFORE)、後ろの日本語は助詞・助動詞で始まる (MIXED_AFTER) ローマ字として読める所で、句はそれだけを区切り直して
///   phrase_words が 2 語以上に分ける所。前後の日本語の区切りに英字の語があれば採らない。当たる切り方が 1 つだけのときだけ。
///   句の所には、今の区切りで表に無い英字の語 (崩れの元) があること (打ちかけの日本語の末尾の崩れで、日本語を英語の句にしない)。
///   句の語はどれも 3 字以上 (MIXED_MIN_WORD)。手 A は、前か後ろの日本語とみた所が 4 字以下で丸ごと英単語で読める (to・a) なら見ない。
///   known は、判定の表の語と文脈用の表の語 (online・backup のように今の区切りで英字にした語を崩れに数えない)
fn mixed_phrase(run: &str, toks: &[Token], table: &dyn PhraseTable, known: &dyn Fn(&str) -> bool, lexicon: &dyn Fn(&str) -> bool,
                segment_fn: &dyn Fn(&str) -> Vec<Token>) -> Option<(Vec<Token>, Vec<usize>)> {
    if !toks.iter().any(|t| t.kind == TokenKind::Romaji) {
        return None;
    }
    let english = |raw: &str| Token { raw: raw.to_string(), kind: TokenKind::English };
    if !phrase_broken(toks, known) {
        // 手 A: 英字のまとまりが 1 つだけ、前は助詞で終わり後ろは助詞・助動詞で始まる日本語のとき
        let groups = toks.iter().enumerate().filter(|(k, t)| t.kind == TokenKind::English && (*k == 0 || toks[k - 1].kind != TokenKind::English)).count();
        let first = toks.iter().position(|t| t.kind == TokenKind::English)?;
        let last = toks.iter().rposition(|t| t.kind == TokenKind::English)?;
        let before: String = toks[..first].iter().map(|t| t.raw.as_str()).collect();
        let after: String = toks[last + 1..].iter().map(|t| t.raw.as_str()).collect();
        if groups != 1 || !(before.is_empty() || MIXED_BEFORE.iter().any(|p| before.ends_with(p)))
            || !(after.is_empty() || MIXED_AFTER.iter().any(|p| after.starts_with(p)))
            || (before.len() <= MIXED_ENGLISH_TAIL && all_table_words(&before, table))
            || (after.len() <= MIXED_ENGLISH_TAIL && all_table_words(&after, table)) {
            return None;
        }
        let (mut out, mut spaces, mut at, mut k, mut any) = (vec![], vec![], 0, 0, false);
        while k < toks.len() {
            if toks[k].kind != TokenKind::English {
                out.push(toks[k].clone());
                at += toks[k].raw.len();
                k += 1;
                continue;
            }
            let mut e = k;
            while e < toks.len() && toks[e].kind == TokenKind::English { e += 1; }
            let sub: String = toks[k..e].iter().map(|t| t.raw.as_str()).collect();
            match phrase_run(&sub).then(|| phrase_words(&sub, &toks[k..e], table, known, lexicon, None)).flatten() {
                Some(words) => {
                    let mut p = 0;
                    for (n, w) in words.iter().enumerate() {
                        out.push(english(&sub[p..p + w.len()]));
                        p += w.len();
                        if n + 1 < words.len() { spaces.push(at + p); }
                    }
                    any = true;
                }
                None => out.extend(toks[k..e].iter().cloned()),
            }
            at += sub.len();
            k = e;
        }
        return any.then_some((out, spaces));
    }
    // 手 B
    let n = run.len();
    let romaji_only = |text: &str| text.is_empty() || (native_romaji_readable(text, false) && segment_fn(text).iter().all(|t| t.kind == TokenKind::Romaji));
    let starts: Vec<usize> = std::iter::once(0)
        .chain((2..n).filter(|&s| MIXED_BEFORE.iter().any(|p| run[..s].ends_with(p)))).collect();
    let ends: Vec<usize> = (1..n).filter(|&e| MIXED_AFTER.iter().any(|p| run[e..].starts_with(p)))
        .chain(std::iter::once(n)).collect();
    // 今の区切りで表に無い英字の語の範囲 (崩れの元)。句の所はそのどれかを含む
    let mut unknown = vec![];
    let mut at = 0;
    for t in toks {
        if t.kind == TokenKind::English && !known(&t.raw.to_ascii_lowercase()) { unknown.push((at, at + t.raw.len())); }
        at += t.raw.len();
    }
    let mut found: Vec<(usize, usize, Vec<String>)> = vec![];
    for &s in &starts {
        for &e in &ends {
            if e <= s || (s == 0 && e == n) || !phrase_run(&run[s..e]) || !unknown.iter().any(|&(a, b)| s <= a && b <= e) { continue; }
            if !romaji_only(&run[..s]) || !romaji_only(&run[e..]) { continue; }
            let phrase = &run[s..e];
            if let Some(words) = phrase_words(phrase, &segment_fn(phrase), table, known, lexicon, None).filter(|w| w.iter().all(|w| w.len() >= MIXED_MIN_WORD)) {
                found.push((s, e, words));
                if found.len() > 1 { return None; }
            }
        }
    }
    let (s, e, words) = found.pop()?;
    let mut out: Vec<Token> = if s > 0 { segment_fn(&run[..s]) } else { vec![] };
    let mut spaces = vec![];
    let mut p = s;
    for (k, w) in words.iter().enumerate() {
        out.push(english(&run[p..p + w.len()]));
        p += w.len();
        if k + 1 < words.len() { spaces.push(p); }
    }
    if e < n { out.extend(segment_fn(&run[e..])); }
    Some((out, spaces))
}

/// 1 つの並びを英語の句として分けた語 (2 語以上)。分けないなら None。決め方は t12/eval12.py と同じ (dev 2,984 句で決め、test 3,021 句で
/// 正しく分けた 848・違う分け方 12・日本語のローマ字の文 (ヘボン式・訓令式・一般の文 3,675・仕事 20 の打鍵) を英語にした 0):
/// 1. 今の区切りが全部表の英単語 ([level][seven]) なら、その切れ目のまま (どの 2 語の並びも表に出ているときだけ)
/// 2. ほかは、次の語の表で点 (-ln P(頭の語) - ln P(語|前の語)) のいちばん小さい切り方を探す。表に無い 2 語の並びを含む切り方・
///    2 番目の切り方や並び全体を 1 語とみた点との差が小さい切り方は採らない
/// 3. 並びの全体を見るとき (japanese がある) は、続く語の多い語の後ろの、表に無い並びも採る (PHRASE_OPEN_NEXT)。2 の切り方は、日本語として
///    読むより PHRASE_OVER_JAPANESE 以上安いときだけ採る。日本語に混ざった句の一部を見るとき (mixed_phrase) は、今の区切りが崩れて
///    いなくて、かなと英字が混ざる (so|no|[bag] = その bag) なら分けない
/// 4. 割らない: 今の区切りで 7 字以上の表の英単語の中は切らない。つないだ綴りが表 (社名の表は除く) の 7 字以上の語か、
///    つないだ 1 語の点が 2 語に切った点以下 (weekend・keyboard・cannot) ならまとめる
/// 5. めったに出ない語を含めば分けない
fn phrase_words(run: &str, toks: &[Token], table: &dyn PhraseTable, known: &dyn Fn(&str) -> bool, lexicon: &dyn Fn(&str) -> bool,
                japanese: Option<&dyn Fn(&str) -> Option<f64>>) -> Option<Vec<String>> {
    // 崩れ: 表に無い英字の語か、読めない子音 1 字 (英字の語のすぐ前の子音 1 字 (abou|t|[the]) も。っ になる重ねはローマ字の前だけ)
    let broken = phrase_broken(toks, known);
    let mixed = !broken && toks.iter().any(|t| t.kind == TokenKind::Romaji);
    if mixed && japanese.is_none() { return None; }
    let mut successors: HashMap<usize, HashMap<usize, u32>> = HashMap::new();
    // 2 語の並びの点と、点が無いことを、見たことの無い並びのしるしとみるか
    let mut look = |a: usize, b: usize| {
        let next = successors.entry(a).or_insert_with(|| table.successors(a));
        (next.get(&b).copied(), japanese.is_none() || next.len() < PHRASE_OPEN_NEXT)
    };
    if !broken && !mixed {
        let words: Vec<String> = toks.iter().map(|t| t.raw.to_ascii_lowercase()).collect();
        let ids: Vec<usize> = words.iter().map(|w| table.find(w)).collect::<Option<_>>()?;
        if ids.windows(2).any(|p| look(p[0], p[1]) == (None, true)) {
            return None;
        }
        return merged_phrase(words, &HashSet::new(), table, &mut |a, b| look(a, b).0, known, lexicon);
    }
    // 動的計画法: beams[i] = 頭から i バイトまでの切り方の上位 2 つ (点, 語の終わりの位置, 語の番号, 表に無い並びの数)
    #[derive(Clone)]
    struct Path { cost: i64, ends: Vec<usize>, ids: Vec<usize>, unseen: u32 }
    let n = run.len();
    let mut beams: Vec<Vec<Path>> = vec![vec![]; n + 1];
    beams[0].push(Path { cost: 0, ends: vec![], ids: vec![], unseen: 0 });
    for i in 0..n {
        if beams[i].is_empty() {
            continue;
        }
        let from = beams[i].clone();
        for j in i + 1..=(i + 20).min(n) {
            let w = &run[i..j];
            if w.len() < 2 && w != "a" && w != "i" {
                continue;
            }
            let Some(id) = table.find(w) else { continue };
            for p in &from {
                let (step, unseen) = match p.ids.last() {
                    None => (table.uni(id), 0),
                    Some(&prev) => match look(prev, id) {
                        (Some(score), _) => (score, 0),
                        (None, unlikely) => (table.uni(id) + table.mult(prev), u32::from(unlikely)),
                    },
                };
                let mut next = p.clone();
                next.cost += step as i64;
                next.ends.push(j);
                next.ids.push(id);
                next.unseen += unseen;
                beams[j].push(next);
            }
            beams[j].sort_by_key(|p| p.cost);
            beams[j].truncate(2);
        }
    }
    let best = beams[n].first()?;
    if best.unseen > 0 || beams[n].get(1).is_some_and(|second| second.cost - best.cost < PHRASE_MARGIN) {
        return None;
    }
    if let Some(whole) = table.find(run).filter(|_| n >= 2) {
        if table.uni(whole) as i64 - best.cost < PHRASE_MARGIN {
            return None;
        }
    }
    if let Some(japanese) = japanese {
        // 表が無ければ、崩れている並びだけを分ける
        if japanese(run).map_or(mixed, |cost| (cost * 1000.0) as i64 - best.cost < PHRASE_OVER_JAPANESE) {
            return None;
        }
    }
    // 今の区切りで 7 字以上の表の英単語になっている語の中の位置
    let mut forbidden = HashSet::new();
    let mut at = 0;
    for t in toks {
        if t.kind == TokenKind::English && t.raw.len() >= PHRASE_KEEP_LETTERS && known(&t.raw.to_ascii_lowercase()) {
            forbidden.extend(at + 1..at + t.raw.len());
        }
        at += t.raw.len();
    }
    let mut start = 0;
    let words = best.ends.iter().map(|&end| { let w = run[start..end].to_string(); start = end; w }).collect();
    merged_phrase(words, &forbidden, table, &mut |a, b| look(a, b).0, known, lexicon)
}

/// 隣り合う 2 語をまとめる所 (割らない語) をまとめ、2 語以上残って、めったに出ない語を含まなければその語
fn merged_phrase(mut words: Vec<String>, forbidden: &HashSet<usize>, table: &dyn PhraseTable, pair: &mut dyn FnMut(usize, usize) -> Option<u32>,
                 known: &dyn Fn(&str) -> bool, lexicon: &dyn Fn(&str) -> bool) -> Option<Vec<String>> {
    let mut changed = true;
    while changed && words.len() >= 2 {
        changed = false;
        let mut at = 0;
        for i in 0..words.len() - 1 {
            at += words[i].len();
            let joined = format!("{}{}", words[i], words[i + 1]);
            let one = table.find(&joined).map(|id| table.uni(id) as i64);
            let two = match (table.find(&words[i]), table.find(&words[i + 1])) {
                (Some(a), Some(b)) => Some(table.uni(a) as i64 + pair(a, b).unwrap_or_else(|| table.uni(b) + table.mult(a)) as i64),
                _ => None,
            };
            if forbidden.contains(&at) || (joined.len() >= PHRASE_KEEP_LETTERS && lexicon(&joined))
                || matches!((one, two), (Some(one), Some(two)) if one <= two) {
                words[i] = joined;
                words.remove(i + 1);
                changed = true;
                break;
            }
        }
    }
    if words.len() < 2 {
        return None;
    }
    let rare = |w: &String| !(known(w) && w.len() >= 4) && table.find(w).map_or(u32::MAX, |id| table.uni(id)) > PHRASE_RARE_WORD;
    if words.iter().any(rare) {
        return None;
    }
    Some(words)
}

/// 2026-10-30: 打っている途中は末尾の子音 1 字が打ちかけ (たべ + t) だった入力で、打ち終えたときの区切りが、その子音といっしょに
/// 前のかなを英字の語へ取り込んだら、打っている途中の区切りに戻す (末尾は読めない子音 1 字のまま。母音の抜けなら変換するときの直しが拾う)。
/// 例文の測りで、文の終わりの母音を落とした入力の 66% (244 件中 161 件) が、Space の区切り直しでこうなっていた。戻すのは次の 2 つ:
/// ① 打っている途中に表の英単語 (4 字以上) だった所から、後ろのかなまで 1 語に伸ばした (stock + kiretetay・pi + ckupsitekurerutotasukar)
/// ② 取り込んだ語の末尾の子音より前がローマ字として読め (bet・rut・kar)、語の切れ目 (並びの頭・英単語・助詞の直後) から始まらず、
///    4 字以上の表の語でもない (ta + [bet]・si + te + ku + re + [rut]・ta + su + [kar])。
/// 子音の重なる名前 (boxcryptor・traefik)・助詞の後ろの短い名前 (これは + nec)・today・my は今までどおり英字
fn keep_trailing_stray(raw: &str, finishing: Vec<Token>) -> Vec<Token> {
    let Some(last) = finishing.last().filter(|t| t.kind == TokenKind::English && t.raw.len() >= 2) else { return finishing };
    if !raw.ends_with(last.raw.as_str()) || !raw.is_ascii() {
        return finishing;
    }
    let typing = segment(raw);
    let stray = typing.last().is_some_and(|t| t.kind == TokenKind::Romaji && t.raw.len() == 1
        && t.raw.as_bytes()[0].is_ascii_lowercase() && !is_vowel(t.raw.as_bytes()[0]) && t.raw != "n");
    if !stray {
        return finishing;
    }
    // 打っている途中の区切りで、取り込んだ所 (末尾の子音より前) に、かなの音・表の英単語があったか
    let start = raw.len() - last.raw.len();
    let (mut at, mut absorbed_kana, mut known_english, mut merged) = (0, false, false, false);
    for token in &typing[..typing.len() - 1] {
        let end = at + token.raw.len();
        if end > start {
            match token.kind {
                // 社名の表だけの語 (hetz) と 3 字以下の語 (hat) は数えない (korehatraefik の [hat] のように、打っている途中の区切りが外れていることがある)
                TokenKind::English => {
                    let w = token.raw.to_ascii_lowercase();
                    known_english |= w.len() >= 4 && (is_lexicon_word(&w)
                        || (anchor_level() >= 1 && words().context.contains(&w) && !learned_kana(&w)
                            && table_romaji_head(&w, true).0 < w.len()));
                }
                TokenKind::Romaji if token.raw.bytes().any(is_vowel) => {
                    absorbed_kana = true;
                    merged |= known_english;
                }
                TokenKind::Romaji => {}
            }
        }
        at = end;
    }
    if !absorbed_kana {
        return finishing;
    }
    let word = last.raw.to_ascii_lowercase();
    let left_boundary = finishing.len() == 1 || finishing.get(finishing.len().wrapping_sub(2)).is_some_and(|before| {
        before.kind == TokenKind::English || SHORT_TERM_BOUNDARY.contains(&before.raw.to_ascii_lowercase().as_str())
    });
    let known = is_word(&word) || words().context.contains(&word);
    if known && (word.len() >= 4 || left_boundary) {
        return finishing;
    }
    if merged {
        return typing;
    }
    if !native_romaji_readable(&word[..word.len() - 1], false) || left_boundary {
        return finishing;
    }
    typing
}

thread_local! {
    // Bounded context evidence, not a probability. Explicit choices outweigh automatic detection.
    static SENTENCE: std::cell::Cell<i8> = const { std::cell::Cell::new(0) };
}

pub fn set_english_sentence(on: bool) {
    SENTENCE.set(if on { 2 } else { 0 });
}

pub fn in_english_sentence() -> bool {
    SENTENCE.get() >= 2
}

pub fn note_sentence_commit(latin: bool, explicit: bool, spaced: bool) {
    let previous = SENTENCE.get();
    let next = if !latin {
        -4
    } else if explicit {
        (previous.max(0) + 4).min(6)
    } else if spaced {
        (previous.max(0) + 2).min(6)
    } else if previous >= 2 {
        (previous + 1).min(6)
    } else {
        0
    };
    SENTENCE.set(next);
}

fn sentence_lexeme_score(word: &str, pending: bool) -> i8 {
    let lower = word.to_ascii_lowercase();
    let known = |w: &str| !learned_kana(w)
        && (is_word(w) || words().context.contains(w) || TWO_LETTER_WORDS.contains(&w) || matches!(w, "i" | "a"));
    if learned_kana(&lower) { return -8; }
    if known(&lower) {
        return if native_romaji_readable(&lower, false) { 1 } else { 2 };
    }
    if let Some((stem, suffix)) = lower.split_once('\'') {
        let base = if suffix == "t" { stem.strip_suffix('n').unwrap_or(stem) } else { stem };
        let suffixes = ["m", "s", "re", "ve", "ll", "d", "t"];
        if (known(stem) || known(base)) && (suffixes.contains(&suffix)
            || (pending && suffixes.iter().any(|s| s.starts_with(suffix)))) { return 2; }
    }
    if lower.contains('-') && lower.split('-').all(|part| known(part)) { return 2; }
    // A Japanese long-vowel mark is not evidence for an unknown English compound.
    if lower.contains('-') && lower.split('-').filter(|part| !part.is_empty())
        .all(|part| sentence_romaji_readable(part, pending)) { return -8; }
    if pending && (is_word_prefix(&lower) || context_word_prefix(&lower)) { return 0; }
    // 2026-12-04 (a/anchor、案 C の 2 の (i)): 表の英単語 + 助詞 + 読める かな の錨があれば日本語 (英文の途中でも、を・動詞を英字にしない)
    if anchor_level() >= 1 && japanese_anchor_in(&lower, pending) { return -8; }
    if !sentence_romaji_readable(&lower, true) {
        let tokens = segment_plain(&lower, style());
        let mut roman = String::new();
        let japanese = |run: &str| run.len() >= 4 && sentence_romaji_readable(run, false);
        for token in tokens {
            if token.kind == TokenKind::Romaji {
                roman += &token.raw;
            } else {
                if japanese(&roman) { return -8; }
                roman.clear();
            }
        }
        // Strong English context may retain an unlisted word, but not a readable Japanese run.
        // 2026-12-03: 語の終わりまでのローマ字の並びは、打っている途中なら末尾の打ちかけ (…するk の k) も許して読む。
        // 英単語のすぐ後ろが助詞 (を・が・に…) で始まって終わりまで読めれば、4 字より短くても日本語 (shop + wo)。打っている途中の助詞の頭 (shop + w) も。
        // 前は末尾の子音を読めない字と数え、英文の途中 (強さ 4 以上) では子音を打つたびに並び全体が英字になり、母音を打つとかなに戻っていた
        let particle = PAIR_PARTICLES.iter().any(|p| roman.starts_with(p) || (pending && p.starts_with(roman.as_str()) && !roman.is_empty()));
        let tail_japanese = if anchor_drop_old() { japanese(&roman) } else { sentence_romaji_readable(&roman, pending) && (roman.len() >= 4 || particle) };
        if !tail_japanese && !japanese_particle_suffix(&roman) { return -1; }
    }
    -8
}

fn sentence_romaji_readable(word: &str, pending: bool) -> bool {
    if native_romaji_readable(word, pending) { return true; }
    let units = super::romaji_style::simulate(word);
    let mut suffix = String::new();
    for unit in units {
        if unit.kana.chars().all(|c| ('ぁ'..='ゖ').contains(&c)) && !unit.pending {
            if !suffix.is_empty() { return false; }
        } else if unit.pending && unit.kana.chars().all(|c| c.is_ascii_lowercase()) {
            suffix += &unit.kana;
        } else { return false; }
    }
    suffix.is_empty() || suffix == "n" || (pending
        && super::romaji_table::ROMAJI_TABLE.iter().any(|(keys, _)| keys.starts_with(&suffix)))
}

fn sentence_word(raw: &str, _style: Style) -> bool {
    if !in_english_sentence() || raw.is_empty()
        || !raw.chars().all(|c| c.is_ascii() && (!c.is_ascii_control() || c == ' ')) { return false; }
    let mut score = 2;
    let mut has_content = false;
    let bytes = raw.as_bytes();
    let mut end = 0;
    while end < bytes.len() {
        if !bytes[end].is_ascii_alphabetic() { end += 1; continue; }
        let start = end;
        end += 1;
        while end < bytes.len() && (bytes[end].is_ascii_alphabetic() || matches!(bytes[end], b'\'' | b'-')) { end += 1; }
        let word = raw[start..end].trim_end_matches('\'');
        let pending = end == raw.len() && word.len() == end - start && !FINISHING.get();
        score = score.min(sentence_lexeme_score(word, pending));
        has_content = true;
    }
    (has_content || raw.chars().any(|c| c.is_ascii_digit() || c.is_ascii_punctuation()))
        && SENTENCE.get() >= 2
        // Every lexical chunk must fit; punctuation never rescues a rejected Japanese word.
        && score + SENTENCE.get() >= 3
}

fn segment_with(raw: &str, style: Style) -> Vec<Token> {
    if let Some((start, end)) = literal_notation_span(raw, style) {
        // 2026-12-04 (a/anchor、案 C の 1): 手前は入力の終わりではない (ほかの決まりと同じ)
        let previous = if anchor_level() >= 1 { RUN_AT_END.replace(false) } else { RUN_AT_END.get() };
        let mut tokens = segment_with(&raw[..start], style);
        RUN_AT_END.set(previous);
        tokens.push(Token { raw: raw[start..end].into(), kind: TokenKind::English });
        let suffix = &raw[end..];
        let previous = SENTENCE.get();
        if japanese_particle_suffix(suffix) { SENTENCE.set(0); }
        tokens.extend(segment_with(suffix, style));
        SENTENCE.set(previous);
        return tokens;
    }
    if let Some((start, end)) = chemical_formula_span(raw) {
        let previous = RUN_AT_END.replace(false);
        let mut tokens = segment_with(&raw[..start], style);
        RUN_AT_END.set(previous);
        // 数字は今までどおりローマ字の側 (変換サーバーが元素記号と数字を見て下付きにする)、英字は記号ごとの並び
        let mut at = start;
        for (k, c) in raw[start..end].char_indices() {
            let boundary = start + k;
            if c.is_ascii_digit() {
                if at < boundary { tokens.push(Token { raw: raw[at..boundary].into(), kind: TokenKind::English }); }
                tokens.push(Token { raw: c.to_string(), kind: TokenKind::Romaji });
                at = boundary + 1;
            }
        }
        if at < end { tokens.push(Token { raw: raw[at..end].into(), kind: TokenKind::English }); }
        tokens.extend(segment_with(&raw[end..], style));
        return tokens;
    }
    if let Some((start, end, function)) = math_function_span(raw, style) {
        // 関数名の手前は入力の終わりではない (kan + sinx の n を打ちかけにしない)
        let previous = RUN_AT_END.replace(false);
        let mut tokens = segment_with(&raw[..start], style);
        RUN_AT_END.set(previous);
        tokens.extend(function);
        // 2026-12-02 (報告 19): 関数名 (＋変数) のすぐ後ろの / は、・ にせず半角の / (logu/v)。続きを別に区切ると手前の英字が見えず、・ になっていた
        let mut rest = end;
        if raw[end..].starts_with('/') && slash_auto() {
            tokens.push(Token { raw: "/".into(), kind: TokenKind::English });
            rest = end + 1;
        }
        tokens.extend(segment_with(&raw[rest..], style));
        return tokens;
    }
    // 2026-11-03 (仕事 10): 数式 (2e+1/t・3x+1=0・1/2) は英字・半角の記号のまま。関数名 (上) のあとで見る (sinx の x を変数とみて sin を しn にしない)
    if let Some((start, end)) = math_expression_span(raw) {
        let previous = RUN_AT_END.replace(false);
        let mut tokens = segment_with(&raw[..start], style);
        RUN_AT_END.set(previous);
        tokens.push(Token { raw: raw[start..end].into(), kind: TokenKind::English });
        tokens.extend(segment_with(&raw[end..], style));
        return tokens;
    }
    // 2026-11-04 (仕事 19 の 3a): 子音の字＋語を小文字で打った所 (jri-gu = Jリーグ・bkyuu = B級・xsenn = X線) は、字だけを英字に。
    // 数式 (上) のあとで見る (数学か物理をよく打つ人の式の中のかけ算は割らない)。字の形 (J・x) は変換するときに表から (initial_word_case)
    if let Some(at) = initial_word_span(raw) {
        let previous = RUN_AT_END.replace(false);
        let mut tokens = segment_with(&raw[..at], style);
        RUN_AT_END.set(previous);
        tokens.push(Token { raw: raw[at..at + 1].into(), kind: TokenKind::English });
        tokens.extend(segment_with(&raw[at + 1..], style));
        return tokens;
    }
    // 2026-12-02 (報告 20): を のすぐ後ろの n + 子音 (kakukouwondewaru = 各項を＋n＋で割る) は、ん ではなく英字の n (wo_letter_n_span)
    if let Some(at) = wo_letter_n_span(raw) {
        let previous = RUN_AT_END.replace(false);
        let mut tokens = segment_with(&raw[..at], style);
        RUN_AT_END.set(previous);
        tokens.push(Token { raw: raw[at..at + 1].into(), kind: TokenKind::English });
        tokens.extend(segment_with(&raw[at + 1..], style));
        return tokens;
    }
    // 2026-11-24: 助詞のすぐ後ろの、子音の字＋助詞 がまれな綴りになる所 (sonodwo = その＋d＋を) も、字だけを英字に (rare_letter_particle_span)
    if let Some(at) = rare_letter_particle_span(raw) {
        let previous = RUN_AT_END.replace(false);
        let mut tokens = segment_with(&raw[..at], style);
        RUN_AT_END.set(previous);
        tokens.push(Token { raw: raw[at..at + 1].into(), kind: TokenKind::English });
        tokens.extend(segment_with(&raw[at + 1..], style));
        return tokens;
    }
    if sentence_word(raw, style) {
        return vec![Token { raw: raw.to_string(), kind: TokenKind::English }];
    }
    // アクセント付きの文字を含む語 (España・café) はローマ字ではありえないので、語全体を英語にする
    if let Some(pos) = raw.find(is_accented_latin) {
        let is_word_char = |c: char| c.is_ascii_alphabetic() || is_accented_latin(c);
        let mut start = raw[..pos].rfind(|c: char| !is_word_char(c)).map_or(0, |i| i + raw[i..].chars().next().unwrap().len_utf8());
        let mut end = raw[pos..].find(|c: char| !is_word_char(c)).map_or(raw.len(), |i| pos + i);
        if !words().latin.is_empty() {
            let positions: Vec<usize> = raw[start..end].char_indices().map(|(i, _)| start + i).chain(std::iter::once(end)).collect();
            'word: for candidate in positions.iter().copied().filter(|&i| i <= pos && pos - i <= 60) {
                for word_end in positions.iter().rev().copied().filter(|&i| i > pos && i - candidate <= 60) {
                    if !words().latin.contains(&raw[candidate..word_end].to_lowercase()) { continue; }
                    let suffix = &raw[word_end..end];
                    if !suffix.is_empty() && !PARTICLES.iter().any(|particle| suffix.starts_with(particle)) { continue; }
                    let prefix = segment_plain(&raw[start..candidate], style);
                    if candidate == start || prefix.last().is_some_and(|t| t.kind == TokenKind::English || PARTICLES.contains(&t.raw.as_str())) {
                        start = candidate;
                        end = word_end;
                        break 'word;
                    }
                }
            }
        }
        let mut tokens = segment_with(&raw[..start], style);
        tokens.push(Token { raw: raw[start..end].to_string(), kind: TokenKind::English });
        tokens.extend(segment_with(&raw[end..], style));
        return tokens;
    }
    // 略語を先に切り出す (ピリオドを打った時点で英字にまとめる)
    ABBREVIATION_STYLE.set(Some(style));
    for (end, c) in raw.char_indices().rev() {
        if c != '.' {
            continue;
        }
        let end = end + 1;
        if let Some(start) = abbreviation_start(raw, end) {
            // 略語のすぐ後ろのピリオドも英字のまま (etc... = etc...、etc.。。 にしない)
            let end = end + raw[end..].bytes().take_while(|&b| b == b'.').count();
            let mut tokens = segment_plain(&raw[..start], style);
            tokens.push(Token { raw: raw[start..end].to_string(), kind: TokenKind::English });
            tokens.extend(segment_with(&raw[end..], style));
            return tokens;
        }
    }
    segment_plain(raw, style)
}

fn japanese_particle_suffix(raw: &str) -> bool {
    raw.len() >= 2 && sentence_romaji_readable(raw, false)
        && PARTICLES.iter().any(|particle| raw.starts_with(particle))
}

/// 2026-10-31: 1 字の元素記号 (ELEMENT_SYMBOLS は 2 字の記号だけ)
const SINGLE_ELEMENTS: &[&str] = &["H", "B", "C", "N", "O", "F", "P", "S", "K", "V", "Y", "I", "W", "U"];

thread_local! {
    /// 試験で chemical_formula_focus を切り替える (None なら設定を読む)
    static CHEM_FOCUS_FOR_TEST: std::cell::Cell<Option<bool>> = const { std::cell::Cell::new(None) };
}

/// 2026-10-31: 化学・生物・地学のどれかをよく打つ分野に選んだ人か (設定 input.domains_focus)。小文字で打った化学式を英字にする (chemical_formula_span)。
/// 試験のビルドでは AZK_CHEM_FORMULAS (0・1) で選ぶ
fn chemical_formula_focus() -> bool {
    if let Some(on) = CHEM_FOCUS_FOR_TEST.get() { return on; }
    static FOCUS: OnceLock<bool> = OnceLock::new();
    *FOCUS.get_or_init(|| match test_env("AZK_CHEM_FORMULAS") {
        Some(on) => on == "1",
        None => !crate::engine::fixed_test_setting("english") && shared::AppConfig::read_or_default().input.domains_focus.iter()
            .any(|d| matches!(d.as_str(), "chemistry" | "biology" | "earth")),
    })
}

/// 英小文字と数字の並びが、元素記号 (大文字小文字を問わない) と数の並びに分けられるか (co2 = C O 2・naoh = Na O H・h2so4)。数は記号のすぐ後ろだけ
fn formula_parts(lower: &str) -> bool {
    let b = lower.as_bytes();
    let mut ok = vec![false; b.len() + 1];
    ok[0] = true;
    for i in 0..b.len() {
        if !ok[i] { continue; }
        if b[i].is_ascii_digit() {
            if i > 0 { ok[i + 1] = true; }
            continue;
        }
        if SINGLE_ELEMENTS.iter().any(|e| e.eq_ignore_ascii_case(&lower[i..i + 1])) { ok[i + 1] = true; }
        if i + 2 <= b.len() && b[i + 1].is_ascii_lowercase() && ELEMENT_SYMBOLS.iter().any(|e| e.eq_ignore_ascii_case(&lower[i..i + 2])) { ok[i + 2] = true; }
    }
    ok[b.len()]
}

/// 2026-10-31: 化学・生物・地学を選んだ人の、小文字で打った化学式 (co2・h2o・h2so4・caco3・kmno4)。英字にする所を返す。
/// 前は c|o|2 = こ2、h|2|o = h2お になっていた。化学式とみるのは、元素記号と数の並びに分けられて、数を含み、頭の固まりがローマ字として読めない
/// (co2・h2o・h2so4・ch4・caco3・kmno4。c 行の音だけの固まりは日本語の綴りとみない) もの。数を含まない並び (naoh・nacl・hcl) は、略語 (gps = Ga P S・
/// cpu・usb・os) と見分けられないので当てない。頭が読める式 (fe2o3・na2co3・so2) も、日本語の語の途中 (yaku80km の ku80k) と見分けられないので当てない
/// もの。読める固まり 1 つと数 (no2 = の2・o2・so2・ba2) は日本語と見分けられないので当てない。英字の固まりは 5 字まで。
/// 手前は入力の頭か、助詞で終わる読める並び (taikichuuno + co2。語の途中の denkibunkai の nkib・taikichuu の ikic は当てない)。
/// 後ろはローマ字として読める並び (co2noudo・naohwo) か英字でない字で、子音で終わって後ろが母音か続く音節がある (unkai の unk・c + hu) なら
/// その字は次の音の頭。終わりの固まりが助詞 (hcl + ga) か、数のあとの 3 字以上の読める固まり (co2 + nou) なら入れない。
/// 当たる並びのうち長いもの (h2o・h2so4) を選ぶ
fn chemical_formula_span(raw: &str) -> Option<(usize, usize)> {
    if !chemical_formula_focus() || !raw.is_ascii() { return None; }
    let lower = raw.to_ascii_lowercase();
    let bytes = raw.as_bytes();
    // c 行の音だけでできた固まり (co・caco) は日本語の綴りとみない。c 行とほかの音が交ざる固まり (cono = この) は日本語
    let c_row_only = |g: &str| g.len() % 2 == 0 && g.as_bytes().chunks(2).all(|p| p[0] == b'c' && is_vowel(p[1]));
    let japanese_like = |letters: &str| native_romaji_readable(letters, false) && !c_row_only(letters);
    let alnum_end = |s: usize| s + bytes[s..].iter().take_while(|b| b.is_ascii_lowercase() || b.is_ascii_digit()).count();
    for s in 0..raw.len() {
        if !bytes[s].is_ascii_lowercase() || (s > 0 && bytes[s - 1].is_ascii_digit()) { continue; }
        let run_start = raw[..s].rfind(|c: char| !c.is_ascii_alphabetic()).map_or(0, |i| i + 1);
        // 手前は入力の頭 (英字でない字のあと) か、ローマ字として読み切れて助詞で終わる並び (taikichuuno + co2・sono + co2)
        let prefix = &lower[run_start..s];
        let after_particle = native_romaji_readable(prefix, false) && PAIR_PARTICLES.iter().any(|p| prefix.ends_with(p));
        if !prefix.is_empty() && !after_particle { continue; }
        let limit = alnum_end(s).min(s + 20);
        let valid = |e: usize| {
            let span = &lower[s..e];
            if !formula_parts(span) { return false; }
            let groups: Vec<&str> = span.split(|c: char| c.is_ascii_digit()).filter(|g| !g.is_empty()).collect();
            if groups.iter().any(|g| g.len() > 5) { return false; }
            // 数を含まない並び (naoh・hcl) は当てない: 測った文では略語 (gps = Ga P S・cpu・usb) ばかりで、それを崩した
            // 頭の固まりはローマ字として読めないもの (co・h・caco・kmno)。読める頭 (ku80k・ra11m・ikibo4k・fe2o3) は日本語の語の途中と見分けられない。
            // 数は 2 けたまで (80km・200m は数と単位)。数の前の固まりが助詞で終わる (phga7 = pH が 7) なら入れない (の は kmno4 のため除く)
            if !span.bytes().any(|b| b.is_ascii_digit()) || japanese_like(groups[0]) { return false; }
            if span.split(|c: char| !c.is_ascii_digit()).any(|d| d.len() > 2) { return false; }
            let mut pieces = span.split_inclusive(|c: char| c.is_ascii_digit()).filter(|p| p.len() > 1);
            if pieces.any(|p| ["ga", "wo", "ha", "de", "to", "mo", "ni", "he", "ya", "ka"].iter().any(|q| p.trim_end_matches(|c: char| c.is_ascii_digit()).ends_with(q))) { return false; }
            let last = span.as_bytes()[span.len() - 1];
            // 終わりの英字の固まりが助詞 (co2 + no・hcl + ga) か、数のあとの 2 字以上の読める固まり (co2 + nou・h2 + owo・sp2 + ko) なら入れない
            let tail = *groups.last().unwrap();
            if last.is_ascii_lowercase() && (PAIR_PARTICLES.iter().any(|p| tail.ends_with(p))
                || (!span.starts_with(tail) && tail.len() >= 2 && native_romaji_readable(tail, false))) { return false; }
            // 数の途中では切らない (heikacu180 の cu1)
            if e < raw.len() && bytes[e].is_ascii_digit() && last.is_ascii_digit() { return false; }
            // 後ろ: 入力の終わり・英字でない字・ローマ字として読める並び。子音で終わって後ろが母音か、終わりの字から音節が続く (c + hu = ちゅ) なら、
            // その字は次の音の頭
            if e == raw.len() || !bytes[e].is_ascii_alphabetic() { return true; }
            if last.is_ascii_lowercase() && !is_vowel(last) && (is_vowel(lower.as_bytes()[e])
                || SYLLABLES.iter().any(|syl| syl.len() >= 2 && lower[e - 1..].starts_with(syl))) { return false; }
            // 後ろはローマ字の音で始まればよい (h2so4 + to + naoh の naoh は読めなくても、式の切れ目は to の手前)
            let alpha = e + bytes[e..].iter().take_while(|b| b.is_ascii_alphabetic()).count();
            SYLLABLES.iter().any(|syl| lower[e..alpha].starts_with(syl)) || (!FINISHING.get() && alpha == raw.len() && is_syllable_prefix(&lower[e..alpha]))
        };
        if let Some(e) = ((s + 1)..=limit).rev().find(|&e| valid(e)) { return Some((s, e)); }
    }
    None
}

/// 2026-10-31: 数学の関数名。LaTeX の演算子の名前 (TeX Live の latex.ltx と amsmath の amsopn.sty が定義する \sin・\log・\lim など。
/// mod は \bmod・\pmod)。大文字で始まる \Pr と、2 語の \injlim・\projlim は除く。長い名前を先に試す (sinh を sin より先)
const MATH_FUNCTIONS: &[&str] = &[
    "arccos", "arcsin", "arctan", "liminf", "limsup", "cosh", "coth", "sinh", "tanh",
    "arg", "cos", "cot", "csc", "deg", "det", "dim", "exp", "gcd", "hom", "inf", "ker", "lim", "log", "max", "min", "mod",
    "sec", "sin", "sup", "tan", "lg", "ln",
];

/// 2026-10-31: 関数名 + 助詞 のあとに来る数学の語の読み (standalone_math_function)。数学の目印の語 (分野辞書の domain_math_signals.txt) と、
/// 関数名といっしょに使う語 (グラフ・値・公式・周期・定義・合成・倍角 など) の読み。読みは Mozc の辞書 (dictionary0*.txt) で確かめた。
/// 熟語は頭の語で当てる (かほう = 加法・加法定理、せきぶん = 積分・積分する)
const MATH_WORD_READINGS: &[&str] = &[
    "かんすう", "ほうていしき", "ふとうしき", "びぶん", "せきぶん", "どうかんすう", "ていせきぶん", "ふていせきぶん", "すうれつ", "ぜんかしき",
    "さんかくかんすう", "しすうかんすう", "たいすうかんすう", "ぎゃくかんすう", "ぐらふ", "あたい", "こうしき", "しゅうき", "ていぎ", "ごうせい",
    "ばいかく", "はんかく", "にじょう", "さんじょう", "さいだいち", "さいしょうち", "きょくだいち", "きょくしょうち", "きょくげん", "ぞうげん",
    "ていぎいき", "ちいき", "せっせん", "ぜんきんせん", "かほう", "ていり", "せいげんていり", "よげんていり", "こどほう", "しんぷく", "いそう",
    "ぎゃくすう", "ふごう", "はんい", "けいさん", "きんじ", "てんかい", "せいしつ",
];

/// 2026-10-31: 数学を選んだ人の、単独で打った関数名 (sin と cos・tan の加法定理・sin の値)。関数名のすぐ後ろが助詞 (の・を・が・は・と・で・や・も・へ) で、
/// - 助詞が と・や で、その後ろも関数名 (sintocos・sinyacostotan)
/// - 助詞の後ろが数学の語 (tannokahouteiri = tan の加法定理・sinnoatai = sin の値)
/// のとき。どちらも関数名の手前が入力の頭・英字でない字・助詞・数学の語 (kansuusinnoatai = 関数 sin の値) のときだけ
/// (tyuusinnoteigi = 中心の定義・botanto = ボタンと の しん・たん は当てない)
/// 助詞のすぐ後ろが u (sintou = 浸透・tantou = 担当) は、のばす音の語の途中とみて除く。ん を nn と打つ人でも、ときどき n 1 つで打つ
/// (中心と・神殿) ので、打ち方で決めつけない。英字にする所 (関数名だけ。と・や でつないだ関数名は、つないだ所までまとめて区切る) を返す
fn standalone_math_function(raw: &str, lower: &str, s: usize, e: usize) -> Option<(usize, Vec<Token>)> {
    const PARTICLES: &[&str] = &["no", "wo", "ga", "ha", "to", "de", "ya", "mo", "he"];
    let english = |a: usize, b: usize| Token { raw: raw[a..b].into(), kind: TokenKind::English };
    let particle = PARTICLES.iter().find(|p| lower[e..].starts_with(**p))?;
    let q = e + particle.len();
    // 助詞のすぐ後ろの u は、のばす音の語の途中 (sintou = 浸透・tantou = 担当・sinnou = 震央)
    if lower.as_bytes().get(q) == Some(&b'u') { return None; }
    // 関数名の手前: 入力の頭・英字でない字・助詞・数学の語 (botanto の tan = ボタン、tyuusinno の sin = 中心 は当てない)
    let kana = |text: &str| -> String { super::romaji_style::simulate(text).iter().filter(|u| !u.pending).map(|u| u.kana.as_str()).collect() };
    let run_start = lower[..s].rfind(|c: char| !c.is_ascii_alphabetic()).map_or(0, |i| i + lower[i..].chars().next().unwrap().len_utf8());
    let before = kana(&lower[run_start..s]);
    let left_fits = before.is_empty() || ["の", "を", "が", "は", "と", "で", "や", "も", "に", "へ"].iter().any(|p| before.ends_with(p))
        || MATH_WORD_READINGS.iter().any(|w| before.ends_with(w));
    if !left_fits { return None; }
    // と・や でつながる関数名 (後ろが入力の終わり・英字でない字・助詞・次の と・や)
    let mut tokens = vec![english(s, e)];
    let (mut at, mut chained) = (e, false);
    while let Some(link) = ["to", "ya"].iter().find(|p| lower[at..].starts_with(**p)) {
        let g = at + link.len();
        // 打っている途中の末尾の関数名 (botantodet の det = 出てくる の打ちかけ) は決めない
        let Some(next) = MATH_FUNCTIONS.iter().filter(|f| lower[g..].starts_with(**f)).find(|f| {
            let h = g + f.len();
            (h == raw.len() && FINISHING.get()) || (h < raw.len() && (!raw.as_bytes()[h].is_ascii_alphabetic() || PAIR_PARTICLES.iter().any(|p| lower[h..].starts_with(p))))
        }) else { break };
        tokens.push(Token { raw: raw[at..g].into(), kind: TokenKind::Romaji });
        tokens.push(english(g, g + next.len()));
        at = g + next.len();
        chained = true;
    }
    if chained { return Some((at, tokens)); }
    let after = kana(&lower[q..]);
    MATH_WORD_READINGS.iter().any(|w| after.starts_with(w)).then_some((e, tokens))
}

/// 2026-10-31: 関数名のすぐ後ろに打つギリシャ文字の読み (sinしーた = sinθ、cosあるふぁ)。ぱい (π) は しんぱい (心配) とぶつかるので入れない
const GREEK_READINGS: &[&str] = &["si-ta", "shi-ta", "arufa", "be-ta", "ganma", "deruta", "ramuda", "omega", "fai"];

thread_local! {
    /// 試験で math_function_level を切り替える (None なら設定を読む)
    static MATH_LEVEL_FOR_TEST: std::cell::Cell<Option<u8>> = const { std::cell::Cell::new(None) };
}

/// 2026-10-31: 数学の関数名を英字にする度合い (math_function_span)。数学か物理 (2026-11-01) をよく打つ分野に選んだ人 (設定 input.domains_focus) は 2、
/// ほかは 1 (^・(・数字 + 変数 の形だけ。日本語の組で区切りが 1 行も変わらない形なので、分野を選ばずに教科書の式を打つ人にも効かせる)。
/// 試験のビルドでは AZK_MATH_FUNCTIONS (0・1・2) で選ぶ
fn math_function_level() -> u8 {
    if let Some(level) = MATH_LEVEL_FOR_TEST.get() { return level; }
    static LEVEL: OnceLock<u8> = OnceLock::new();
    *LEVEL.get_or_init(|| match test_env("AZK_MATH_FUNCTIONS") {
        Some(level) => level.parse().unwrap_or(0),
        None if crate::engine::fixed_test_setting("english") => 1,
        // 2026-11-05 (仕事 28 の 6): 数学の式の直し (input.math_expressions)。書いていなければ、よく打つ分野に数学か物理があればオン (前と同じ)
        None => if shared::AppConfig::read_or_default().input.math_expressions_on() { 2 } else { 1 },
    })
}

/// 2026-11-01: よく打つ分野が数学か物理 (sinωt・cosθ の式が多い) なら 2、ほかは 1
fn math_function_level_for(domains_focus: &[String]) -> u8 {
    if domains_focus.iter().any(|d| d == "math" || d == "physics") { 2 } else { 1 }
}

/// 2026-10-31: 引数の形が続く数学の関数名 (sin2x・cos^2x・tan(x)・sinxno・detA)。英字にする所の (始まり, 終わり, 区切り) を返す。
/// - 1: 関数名のすぐ後ろが ^・(・{・_・ギリシャ文字 (θ)、または数字 + (^・(・ギリシャ文字・変数) のとき。数字 + 変数 は 関数名|数字|変数 と区切る
/// - 2: さらに、すぐ後ろが変数のとき (関数名と変数で 1 語)・ギリシャ文字の読み (sinsi-ta) のとき・数字 + ど (sin30do = sin30度) のとき
///
/// 変数は、大文字の並び・ギリシャ文字 1 字か、母音でない小文字 1 字で、その字から変換のローマ字の綴りが始まらず、後ろが英字でないか綴りの頭のもの。
/// ん + 子音 の日本語 (sinkansen の k・tanchou の c・sintsuu の t) は、その字から綴りが始まるので当たらない。n で終わる名前 (sin・tan・min) の
/// 後ろの n は変数にしない (sinn = しん)。打っている途中の末尾の小文字 (sink = しんか の打ちかけ) は、x のほかは決めない。
/// 打っている途中は、変数 x の後ろが綴りの打ちかけ (sinxn の n) でもよい (ほかの字は決めない: tansh = たんしゅ の打ちかけ)。
/// 関数名を含む英単語 (tanks・becoming・catalogs)、手前がローマ字として読み切れない並び (shin の hin)・n 1 字 (nmodp) は対象外
fn math_function_span(raw: &str, style: Style) -> Option<(usize, usize, Vec<Token>)> {
    let level = math_function_level();
    if level == 0 || !raw.bytes().any(|b| b.is_ascii_alphabetic()) { return None; }
    let lower = raw.to_ascii_lowercase();
    let bytes = raw.as_bytes();
    let greek = |c: char| !c.is_ascii() && c.is_alphabetic() && !japanese_char(c);
    // この位置から変換のローマ字表の綴り (か・っ・ゃ・→) が始まるか。同じ子音の重ねは促音
    let spelling_at = |p: usize| {
        let rest = &lower[p..];
        table_romaji_keys().0.iter().any(|keys| rest.starts_with(keys))
            || (rest.len() >= 2 && rest.as_bytes()[0] == rest.as_bytes()[1] && !is_vowel(rest.as_bytes()[0]))
    };
    let variable_end = |p: usize, after_n: bool| -> Option<usize> {
        let c = raw[p..].chars().next()?;
        if c.is_ascii_uppercase() { return Some(p + raw[p..].bytes().take_while(u8::is_ascii_uppercase).count()); }
        if greek(c) { return Some(p + c.len_utf8()); }
        // 2026-12-02 (報告 19): 母音 1 字も、すぐ後ろが式の記号 (/ + * = ^ < > 閉じ括弧・上付き・下付きの字) なら変数 (logu/v の u)。
        // ここで変数にならないと、/ を打った所で logu が ローマ字 (ぉぐ) に読まれ、/ も ・ になっていた。- は、かなの後ろでは長音が多いので入れない。
        // 後ろが式の記号でないとき (sina = しな・tanaka) は今までどおり
        if c.is_ascii_lowercase() && is_vowel(c as u8) {
            let expression_mark = |d: char| "/+*=^<>)]}".contains(d) || super::scripts::superscript_char(d) || "₀₁₂₃₄₅₆₇₈₉₊₋₌₍₎ₐₑₕᵢⱼₖₗₘₙₒₚᵣₛₜᵤᵥₓ".contains(d);
            return raw[p + 1..].chars().next().filter(|&d| expression_mark(d)).map(|_| p + 1);
        }
        if !c.is_ascii_lowercase() || (after_n && c == 'n') || spelling_at(p) { return None; }
        let q = p + 1;
        if q == raw.len() { return (FINISHING.get() || c == 'x').then_some(q); }
        (!bytes[q].is_ascii_alphabetic() || spelling_at(q) || (!FINISHING.get() && c == 'x' && table_romaji_keys().1.contains(&lower[q..]))).then_some(q)
    };
    let english = |a: usize, b: usize| Token { raw: raw[a..b].into(), kind: TokenKind::English };
    // かなの語 (度・しーた) が入力の終わり・英字でない字・助詞の前で終わるか
    let kana_word_at = |p: usize, words: &[&str]| words.iter().any(|w| {
        lower[p..].starts_with(w) && (p + w.len() == raw.len() || !bytes[p + w.len()].is_ascii_alphabetic()
            || PAIR_PARTICLES.iter().any(|particle| lower[p + w.len()..].starts_with(particle)))
    });
    for s in 0..raw.len() {
        if !raw.is_char_boundary(s) || !bytes[s].is_ascii_lowercase() { continue; }
        let run_start = raw[..s].rfind(|c: char| !c.is_ascii_alphabetic()).map_or(0, |i| i + raw[i..].chars().next().unwrap().len_utf8());
        let prefix = &lower[run_start..s];
        let lone_n = prefix.ends_with('n') && !prefix[..prefix.len() - 1].ends_with(|c: char| is_vowel(c as u8) || c == 'n');
        if !prefix.is_empty() && (lone_n || !native_romaji_readable(prefix, false)) { continue; }
        let run_end = s + raw[s..].bytes().take_while(u8::is_ascii_alphabetic).count();
        for name in MATH_FUNCTIONS.iter().filter(|name| raw[s..].starts_with(**name)) {
            let e = s + name.len();
            let found = match raw[e..].chars().next() {
                Some('^' | '(' | '{' | '_') => Some((e, vec![english(s, e)])),
                // 2026-11-01: ^ で上付きにした字 (sin²x・cos⁻¹x)。打った列に上付きの字がそのまま入る
                Some(c) if super::scripts::superscript_char(c) => Some((e, vec![english(s, e)])),
                Some(c) if greek(c) => Some((e, vec![english(s, e)])),
                Some(c) if c.is_ascii_digit() => {
                    let d = e + raw[e..].bytes().take_while(u8::is_ascii_digit).count();
                    if matches!(raw[d..].chars().next(), Some('^' | '(')) || (level >= 2 && kana_word_at(d, &["do"])) {
                        Some((e, vec![english(s, e)]))
                    } else {
                        variable_end(d, false).map(|v| {
                            let mut tokens = vec![english(s, e)];
                            tokens.extend(raw[e..d].chars().map(|c| Token { raw: c.to_string(), kind: TokenKind::Romaji }));
                            tokens.push(english(d, v));
                            (v, tokens)
                        })
                    }
                }
                Some(_) if level >= 2 && kana_word_at(e, GREEK_READINGS) => Some((e, vec![english(s, e)])),
                Some(_) if level >= 2 => variable_end(e, name.ends_with('n')).map(|v| (v, vec![english(s, v)]))
                    .or_else(|| standalone_math_function(raw, &lower, s, e)),
                _ => None,
            };
            let Some((end, tokens)) = found else { continue };
            // 今の区切りで、関数名を含んで前後に延びる表の英単語になっている所 (tanks・becoming・causing・catalogs・cosplay) は今までどおり
            let alpha_end = end.min(run_end);
            let mut at = run_start;
            let inside_word = segment_run(&raw[run_start..run_end], style).iter().any(|t| {
                let (a, b) = (at, at + t.raw.len());
                at = b;
                let w = &lower[a..b];
                t.kind == TokenKind::English && a < alpha_end && s < b && (a < s || b > alpha_end) && (is_word(w) || words().context.contains(w))
            });
            if inside_word { continue; }
            return Some((s, end, tokens));
        }
    }
    None
}

/// 2026-11-03 (仕事 10): 数学か物理をよく打つ分野に選んだ人 (math_function_level が 2) の、数式の並びの (始まり, 終わり)。
/// 数式は、数 (0-9。数字の間の . も)・1 字の変数・括弧を、演算子 (+ - * / = ^ < >) でつないだもので、演算子の両側に数か変数があるもの
/// (2e+1/t・x²+1/x・1/2・3x+1=0。演算子の無い 2en = 2円 は数式にしない)。数のすぐ後ろの変数はかけ算 (2e・3x)。上付き・下付きの字 (² ₙ) は前の数・変数の続き。
/// 式の中は英字・半角の記号のまま入れる (/ を ・、- を ー にしない)。式のあとのローマ字は今までどおり かな。
/// 変数の英字は、すぐ後ろが英字でないか、その字から変換のローマ字の綴りが始まらず、後ろの字から綴りが始まるもの (tkana の t。打っている途中は綴りの頭でもよい)。
/// x は、小さいかなの綴り (xa・xtu) の頭のときだけ綴りとみる (xnituite の x は変数)。母音の字は後ろが英字なら変数にしない (2en の e)。
/// 大文字は、すぐ後ろが小文字でなければ変数 (Ax+B)。頭の変数は、手前の英字がローマ字として読み切れ、その字まで入れると読めないときだけ
/// (kotaehax+1 の x。ka+1 の a は か の一部、nedann+500 の n は ん の一部)
/// 2026-11-04 (仕事 10b): 次の 3 つを足した。
/// - すぐ前が母音で 1 字で音になる母音 (kotaehaa=3 の 2 つめの a) が = + * ^ < > の前に来た所は、前が日本語でも変数 (かれ=3 の e のように子音と組む母音はかなのまま)
/// - 式の中と数のすぐ後ろの、ローマ字として読めない 2〜3 字の小文字の並び (ax・bx・abc) は変数のかけ算。後ろに続く字がローマ字として読み切れるならそこまで (axnoshiki の ax)
/// - 入力の終わりが、変数・数のすぐ後ろの = + * < > の所 (a=・2x+) は、右の数・変数を打つ前でも式 (- と / は ー と ・、^ は顔文字の ^^ のことが多いので含めない)
fn math_expression_span(raw: &str) -> Option<(usize, usize)> {
    if math_function_level() < 2 || !raw.bytes().any(|b| b"+-*/=^<>".contains(&b)) { return None; }
    let chars: Vec<(usize, char)> = raw.char_indices().collect();
    let n = chars.len();
    let lower = raw.to_ascii_lowercase();
    let at_end = |i: usize| i >= n;
    let byte = |i: usize| if i < n { chars[i].0 } else { raw.len() };
    let script_mark = |c: char| super::scripts::superscript_char(c) || "₀₁₂₃₄₅₆₇₈₉₊₋₌₍₎ₐₑₕᵢⱼₖₗₘₙₒₚᵣₛₜᵤᵥₓ".contains(c);
    let greek = |c: char| !c.is_ascii() && c.is_alphabetic() && !japanese_char(c) && !script_mark(c);
    // この字の位置から、変換のローマ字の綴りが始まるか (同じ子音の重ねは促音)。x は小さいかなの綴りだけ
    let spelling_at = |i: usize| -> bool {
        if at_end(i) || !chars[i].1.is_ascii_lowercase() { return false; }
        let rest = &lower[byte(i)..];
        if chars[i].1 == 'x' { return SMALL_KANA.iter().any(|k| k.starts_with('x') && rest.starts_with(k)); }
        table_romaji_keys().0.iter().any(|k| rest.starts_with(k))
            || (rest.len() >= 2 && rest.as_bytes()[0] == rest.as_bytes()[1] && !is_vowel(rest.as_bytes()[0]))
            || (RUN_AT_END.get() && !FINISHING.get() && table_romaji_keys().1.contains(rest))
    };
    // i の字が変数なら、その後ろ (上付き・下付きの字も含めて)
    let variable = |i: usize| -> Option<usize> {
        let c = chars.get(i)?.1;
        let next = chars.get(i + 1).map(|x| x.1);
        let ok = if greek(c) {
            true
        } else if c.is_ascii_uppercase() {
            !next.is_some_and(|d| d.is_ascii_lowercase())
        } else if c.is_ascii_lowercase() {
            match next {
                Some(d) if d.is_ascii_alphabetic() => !is_vowel(c as u8) && !spelling_at(i) && spelling_at(i + 1),
                _ => true,
            }
        } else {
            false
        };
        ok.then(|| (i + 1..=n).find(|&k| k == n || !script_mark(chars[k].1)).unwrap_or(n))
    };
    let number = |i: usize| -> Option<usize> {
        if !chars.get(i)?.1.is_ascii_digit() { return None; }
        let mut k = i;
        while k < n && (chars[k].1.is_ascii_digit() || (chars[k].1 == '.' && k + 1 < n && chars[k + 1].1.is_ascii_digit() && k > i)) { k += 1; }
        while k < n && script_mark(chars[k].1) { k += 1; }
        Some(k)
    };
    let operator = |c: char| "+-*/=^<>".contains(c);
    // - と / を除いた演算子 (かなの ー・・ にならないもの)
    let math_operator = |c: char| "+*=^<>".contains(c);
    let letter_run_end = |i: usize| (i..n).find(|&k| !chars[k].1.is_ascii_lowercase()).unwrap_or(n);
    // i から始まる、ローマ字として読めない 2〜3 字の小文字の並び (ax・bx・abc) を変数のかけ算とみたときの、その後ろ (上付き・下付きの字も含めて)。
    // 並びの全体が読める (oosaka・akaruku) ならかけ算にしない。後ろに字が続くなら、続く字がローマ字の綴りで始まって読み切れるとき (axnoshiki の ax)。
    // 綴りの頭の字 (xtu の x・mod の mo) からは始めない (母音は、次の字が綴りの頭でなければよい: ax)
    let product = |i: usize| -> Option<usize> {
        let j = letter_run_end(i);
        let pending = j == n && RUN_AT_END.get() && !FINISHING.get();
        if j - i < 2 || native_romaji_readable(&lower[byte(i)..byte(j)], pending) { return None; }
        if spelling_at(i) && !(is_vowel(chars[i].1 as u8) && !spelling_at(i + 1)) { return None; }
        let k = (2..=3).map(|len| i + len).filter(|&k| k <= j).find(|&k| !native_romaji_readable(&lower[byte(i)..byte(k)], false)
            && (k == j || (spelling_at(k) && native_romaji_readable(&lower[byte(k)..byte(j)], pending))))?;
        Some((k..=n).find(|&m| m == n || !script_mark(chars[m].1)).unwrap_or(n))
    };
    // 頭の変数の手前の英字がローマ字として読み切れ、その字までは読めないか (ねだんn+500 の n・きょうu+1 の u は ローマ字の続き)
    let start_ok = |i: usize| -> bool {
        if i == 0 || !chars[i - 1].1.is_ascii_alphabetic() { return true; }
        if chars[i].1.is_ascii_digit() || chars[i].1 == '(' { return true; }
        // すぐ前が母音で、1 字で音になる母音 (kotaehaa=3・kotaehaax+b の a) が演算子 (- / を除く) の前に来た変数・かけ算は、前が日本語でも
        let vowel = |c: char| c.is_ascii_lowercase() && is_vowel(c as u8);
        if vowel(chars[i].1) && vowel(chars[i - 1].1)
            && variable(i).or_else(|| product(i)).is_some_and(|k| chars.get(k).is_some_and(|c| math_operator(c.1))) { return true; }
        let run_start = (0..i).rev().take_while(|&k| chars[k].1.is_ascii_alphabetic()).last().unwrap_or(i);
        native_romaji_readable(&lower[byte(run_start)..byte(i)], false) && !native_romaji_readable(&lower[byte(run_start)..byte(i + 1)], false)
    };
    for s in 0..n {
        let c = chars[s].1;
        // 頭のかけ算 (ax+b) は、手前が英字でないか、綴りの頭でない字 (bx の b) か、すぐ前も母音の母音 (kotaehaax の 2 つめの a) から
        // (kotaehax の hax は は + x。ha を巻き込まない)
        let product_start = || s == 0 || !chars[s - 1].1.is_ascii_alphabetic() || !spelling_at(s)
            || (is_vowel(c.to_ascii_lowercase() as u8) && is_vowel(chars[s - 1].1.to_ascii_lowercase() as u8));
        if !(c.is_ascii_digit() || c == '(' || variable(s).is_some() || (product(s).is_some() && product_start())) || !start_ok(s) { continue; }
        // 数・変数の前に数字・英字が続く所からは始めない (12+3 の 2 から、ab+c の b から始めない)
        if s > 0 && chars[s - 1].1.is_ascii_digit() { continue; }
        let (mut i, mut depth, mut operators, mut end, mut used) = (s, 0usize, 0usize, None, 0usize);
        let mut expect_operand = true;
        while i < n {
            let c = chars[i].1;
            if expect_operand {
                if c == '(' { depth += 1; i += 1; continue; }
                // 演算子のあとの符号 (x=-1・2*(-3))
                if (c == '-' || c == '+') && operators > 0 && i + 1 < n
                    && (chars[i + 1].1.is_ascii_digit() || chars[i + 1].1 == '(' || variable(i + 1).is_some()) { i += 1; continue; }
                // 変数のかけ算 (ax) は、式の頭か演算子のあと
                let Some(mut k) = number(i).or_else(|| variable(i)).or_else(|| if i == s || operators > 0 { product(i) } else { None }) else { break };
                // 数のすぐ後ろの変数はかけ算 (2e・3x・2ax)
                if chars[i].1.is_ascii_digit() {
                    while let Some(v) = variable(k) { k = v; }
                    if let Some(v) = product(k) { k = v; }
                }
                i = k;
                expect_operand = false;
                end = Some(i);
                used = operators;
            } else if c == ')' && depth > 0 {
                depth -= 1;
                i += 1;
                end = Some(i);
            } else if c == '(' {
                // 括弧のかけ算 ((x+1)(x-1)・2(x+1))
                depth += 1;
                i += 1;
                expect_operand = true;
            } else if operator(c) {
                operators += 1;
                i += 1;
                expect_operand = true;
            } else {
                break;
            }
        }
        // 入力の終わりが演算子 (- / ^ を除く) の所 (a=・2x+)。右の数・変数はまだ (sugoi^ は顔文字の打ちかけ)
        if end.is_some() && expect_operand && i == n && operators > used && RUN_AT_END.get() && "=+*<>".contains(chars[n - 1].1) {
            return Some((byte(s), raw.len()));
        }
        if let Some(e) = end.filter(|_| used >= 1) {
            return Some((byte(s), byte(e)));
        }
    }
    None
}

/// 2026-11-04 (仕事 19 の 3a): 英字 1 字＋語 (Jリーグ・B級・X線) を小文字で打った綴りの表 (initial_words.txt。tools/initials/make_initial_words.py)。
/// (打つ綴り, 字の形, 合計, 多い形の割合) を綴りの順に。子音の字だけ。試験のビルドでは AZK_INITIAL_WORDS で別の表を読める (off で読まない)
fn initial_words() -> &'static Vec<(String, char, u32, f32)> {
    static TABLE: OnceLock<Vec<(String, char, u32, f32)>> = OnceLock::new();
    TABLE.get_or_init(|| {
        let path = match test_env("AZK_INITIAL_WORDS") {
            Some(off) if off == "off" => None,
            Some(path) => Some(std::path::PathBuf::from(path)),
            None => test_env("AZK_WORDS_DIR").map(std::path::PathBuf::from).or_else(dll_dir).map(|d| d.join("initial_words.txt")),
        };
        let text = path.and_then(|p| std::fs::read_to_string(p).ok()).unwrap_or_default();
        let mut table: Vec<(String, char, u32, f32)> = text.lines().filter(|l| !l.starts_with('#')).filter_map(|l| {
            let mut f = l.split('\t');
            let key = f.next()?.trim();
            let form = f.next()?.trim().chars().next()?;
            let (total, ratio) = (f.next()?.trim().parse().ok()?, f.next()?.trim().parse().ok()?);
            (key.len() >= 2 && key.bytes().all(|b| b.is_ascii_lowercase() || b == b'-') && form.is_ascii_alphabetic()).then(|| (key.to_string(), form, total, ratio))
        }).collect();
        table.sort_by(|a, b| a.0.cmp(&b.0));
        table
    })
}

/// 英字 1 字＋語の表の語を使う線 (合計の回数・多い形の割合)。試験のビルドでは AZK_INITIAL_MIN_COUNT・AZK_INITIAL_MIN_RATIO で替える。
/// 2026-11-04 の測り (Wikipedia の文の英字 1 字＋語を小文字にした組の dev 2,337 行) で 50 回・0.9 を選んだ: 直る 1,008・字の形が違う 2・区切りを違う形にする 0
/// (test 2,366 行で直る 995・0)。日本語の組 (誤判定の 3,660 行×2・一般の文 3,675×3・12 分野) で壊す行は、一番ゆるい線 (20 回・0) でも 0
fn initial_word_lines() -> (u32, f32) {
    static LINES: OnceLock<(u32, f32)> = OnceLock::new();
    *LINES.get_or_init(|| (test_env("AZK_INITIAL_MIN_COUNT").and_then(|v| v.parse().ok()).unwrap_or(50),
        test_env("AZK_INITIAL_MIN_RATIO").and_then(|v| v.parse().ok()).unwrap_or(0.9)))
}

thread_local! {
    /// 試験で英字 1 字＋語の表を差し替える (None なら表のファイルを読む)
    static INITIAL_WORDS_FOR_TEST: std::cell::RefCell<Option<Vec<(String, char, u32, f32)>>> = const { std::cell::RefCell::new(None) };
}

#[cfg(test)]
pub fn set_test_initial_words(list: &[(&str, char, u32, f32)]) {
    let mut table: Vec<(String, char, u32, f32)> = list.iter().map(|&(k, f, t, r)| (k.to_string(), f, t, r)).collect();
    table.sort_by(|a, b| a.0.cmp(&b.0));
    INITIAL_WORDS_FOR_TEST.with(|t| *t.borrow_mut() = Some(table));
}

fn with_initial_words<T>(f: impl FnOnce(&[(String, char, u32, f32)]) -> T) -> T {
    INITIAL_WORDS_FOR_TEST.with(|table| match table.borrow().as_ref() {
        Some(table) => f(table),
        None => f(initial_words()),
    })
}

/// raw の i から始まる、表の綴り (字＋語の部分) のうち一番長いものの (終わり, 字の形)。線より少ない語は見ない
fn initial_word_at(raw: &str, i: usize) -> Option<(usize, char)> {
    with_initial_words(|table| initial_word_in(table, raw, i))
}

fn initial_word_in(table: &[(String, char, u32, f32)], raw: &str, i: usize) -> Option<(usize, char)> {
    let (min_count, min_ratio) = initial_word_lines();
    let rest = raw.get(i..)?;
    let n = rest.bytes().take_while(|b| b.is_ascii_lowercase() || *b == b'-').count().min(24);
    (2..=n).rev().find_map(|len| {
        let found = table.binary_search_by(|e| e.0.as_str().cmp(&rest[..len])).ok()?;
        let (_, form, total, ratio) = &table[found];
        (*total >= min_count && *ratio >= min_ratio).then_some((i + len, *form))
    })
}

/// 2026-11-04 (仕事 19 の 3a): 子音の字＋語を小文字で打った所 (jri-gu・bkyuugurume・xsenn) の、字の位置 (バイト)。
/// 字のすぐ後ろが表の語の部分の綴りで、その後ろが並びの終わり・英字でない字・ローマ字として読み切れる並び (jri-gunosennshu の no…) のとき。
/// 次の所は見ない: 母音の字 (全部ローマ字として読める: imo-do・akyuu)、n (後ろの子音と ん になる)、数字のすぐ後ろ (10mizyou の m は単位の決まり)、
/// 英字のすぐ後ろ (前が大文字・読み切れない並び)、助詞でない かな のすぐ後ろ (yukkuristai は母音の抜け)、字が後ろとローマ字の音を作る所
/// (tsyatu の ts・同じ子音の重ねの っ)
fn initial_word_span(raw: &str) -> Option<usize> {
    if !initial_letter_words_enabled() || !raw.is_ascii() || with_initial_words(|table| table.is_empty()) { return None; }
    let bytes = raw.as_bytes();
    let n = bytes.len();
    let (keys, prefixes) = table_romaji_keys();
    for i in 0..n {
        let c = bytes[i];
        if !c.is_ascii_lowercase() || is_vowel(c) { continue; }
        // 同じ子音の重ねの 2 つ目 (menn の 2 つ目の n は ん、mattya の 2 つ目の t は っ の続き) からも始めない
        if i > 0 && (bytes[i - 1].is_ascii_digit() || bytes[i - 1].is_ascii_uppercase() || bytes[i - 1] == c) { continue; }
        // 前の小文字の並びは、ローマ字として読み切れて助詞で終わること (kotosiha + jri-gu)。英字の語のすぐ後ろ (koreheabsence の a + b)・
        // 助詞でない かな のすぐ後ろ (yukkuristai は し の母音の抜け) は見ない
        let run_start = (0..i).rev().take_while(|&k| bytes[k].is_ascii_lowercase()).last().unwrap_or(i);
        // (助詞の前までもローマ字として読み切れること。cache の he は助詞でない)
        const PARTICLES: &[&str] = &["ha", "ga", "no", "wo", "ni", "de", "to", "mo", "he", "ya"];
        let before = &raw[run_start..i];
        let after_particle = PARTICLES.iter().any(|p| before.strip_suffix(p).is_some_and(|head| head.is_empty() || native_romaji_readable(head, false)));
        if run_start < i && !after_particle { continue; }
        // 字が後ろとローマ字の音を作る所
        // (字と次の字が綴りかその頭: tsya の ts・sh・th。n は、後ろの子音と ん になる打ち方があるので見ない: Nゲージ は Shift で)
        if c == b'n' || (2..=4).any(|l| raw.get(i..i + l).is_some_and(|k| keys.contains(k) || prefixes.contains(k))) || bytes.get(i + 1) == Some(&c)
            || (c == b't' && raw[i + 1..].starts_with("ch")) { continue; }
        // 字から始まる並びが英単語の表の語 (korehegrace の grace・sonoskin の skin) なら見ない
        let letters_end = (i..n).find(|&k| !bytes[k].is_ascii_lowercase()).unwrap_or(n);
        if (i + 3..=letters_end).any(|k| is_word(&raw[i..k])) { continue; }
        let Some((end, _)) = initial_word_at(raw, i) else { continue };
        let rest_end = (end..n).find(|&k| !bytes[k].is_ascii_lowercase()).unwrap_or(n);
        if end < n && bytes[end].is_ascii_uppercase() { continue; }
        let pending = rest_end == n && RUN_AT_END.get() && !FINISHING.get();
        if rest_end > end && !native_romaji_readable(&raw[end..rest_end], pending) { continue; }
        return Some(i);
    }
    None
}

/// 2026-12-02 (報告 20): wo (を) のすぐ後ろの n + 子音 の、n の位置 (バイト)。を は助詞だけに使う字で、そのあとは新しい語が始まり、日本語の語は ん で
/// 始まらないので、ここの n は ん ではなく英字 (数式の変数の n)。で・と・の・が・は のあと (飛んで・飲んで・癌で・半で) は ん が読めるので見ない。
/// 次の所も見ない: を の手前の並びがローマ字として読み切れない (two の t)、n のあとが子音でない (n・y・母音・')、n のあとがローマ字として読み切れない、
/// を と n を含む所が英単語の表の語 (wonder・wonderful)
fn wo_letter_n_span(raw: &str) -> Option<usize> {
    wo_letter_n_span_with(raw, is_word)
}

/// wo_letter_n_span の中身。英単語の表を引く関数 (known) を受け取る (試験では表をはっきり決めて見る。英単語の表は試験の間で入れ替わるため)
fn wo_letter_n_span_with(raw: &str, known: impl Fn(&str) -> bool) -> Option<usize> {
    if !raw.is_ascii() { return None; }
    let bytes = raw.as_bytes();
    let n = bytes.len();
    for i in 2..n.saturating_sub(1) {
        if bytes[i] != b'n' || &raw[i - 2..i] != "wo" { continue; }
        let next = bytes[i + 1];
        if !next.is_ascii_lowercase() || is_vowel(next) || next == b'n' || next == b'y' { continue; }
        let run_start = (0..i).rev().take_while(|&k| bytes[k].is_ascii_lowercase()).last().unwrap_or(i);
        let head = &raw[run_start..i - 2];
        if !(head.is_empty() || native_romaji_readable(head, false)) { continue; }
        let letters_end = (i..n).find(|&k| !bytes[k].is_ascii_lowercase()).unwrap_or(n);
        if (run_start..=i - 2).any(|q| (i + 1..=letters_end).any(|r| r - q >= 4 && known(&raw[q..r]))) { continue; }
        let pending = letters_end == n && RUN_AT_END.get() && !FINISHING.get();
        if !native_romaji_readable(&raw[i + 1..letters_end], pending) { continue; }
        return Some(i);
    }
    None
}

/// 2026-11-24: 子音の字＋助詞 (を・は・へ) が、まれな綴り (dwo = どぉ・two・tha・the・whe など。RARE・UNCOMMON_SMALL_KANA) になる所の、字の位置 (バイト)。
/// 前の小文字の並びが、ローマ字として読み切れて助詞で終わるときだけ (sonodwo の so + no)。まれな綴りは表から消さず、ふだんの読み (字＋助詞) の側へ傾ける。
/// 次の所は見ない: 並びの頭 (dwo だけを打った・dwoerabu は どぉ のまま)、字から始まる並びが英単語の表の語 (sonotheme の theme・sonotwo の two)、
/// 助詞のあとがローマ字として読み切れない所
fn rare_letter_particle_span(raw: &str) -> Option<usize> {
    const PARTICLES: &[&str] = &["ha", "ga", "no", "wo", "ni", "de", "to", "mo", "he", "ya"];
    const TAILS: &[&str] = &["wo", "ha", "he"];
    if !raw.is_ascii() { return None; }
    let bytes = raw.as_bytes();
    let n = bytes.len();
    for i in 1..n {
        let c = bytes[i];
        if !c.is_ascii_lowercase() || is_vowel(c) || c == b'n' || !bytes[i - 1].is_ascii_lowercase() { continue; }
        let Some(tail) = TAILS.iter().find(|t| raw[i + 1..].starts_with(*t)) else { continue };
        let rare = &raw[i..i + 1 + tail.len()];
        if !(RARE.contains(&rare) || UNCOMMON_SMALL_KANA.contains(&rare)) { continue; }
        let run_start = (0..i).rev().take_while(|&k| bytes[k].is_ascii_lowercase()).last().unwrap_or(i);
        let before = &raw[run_start..i];
        if !PARTICLES.iter().any(|p| before.strip_suffix(p).is_some_and(|head| head.is_empty() || native_romaji_readable(head, false))) { continue; }
        let letters_end = (i..n).find(|&k| !bytes[k].is_ascii_lowercase()).unwrap_or(n);
        if (i + 2..=letters_end).any(|k| is_word(&raw[i..k])) { continue; }
        let end = i + 1 + tail.len();
        let pending = letters_end == n && RUN_AT_END.get() && !FINISHING.get();
        if letters_end > end && !native_romaji_readable(&raw[end..letters_end], pending) { continue; }
        return Some(i);
    }
    None
}

/// 2026-11-04 (仕事 19 の 3a): 英字 1 字の語 (letter) のすぐ後ろのローマ字 (after) が、表の語の部分の綴りで始まるときの字の形 (jri-gu の j → J・xziku の x → x)
pub fn initial_word_case(letter: &str, after: &str) -> Option<&'static str> {
    const FORMS: &str = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz";
    if !initial_letter_words_enabled() || letter.len() != 1 || !letter.bytes().all(|b| b.is_ascii_lowercase()) { return None; }
    let (_, form) = initial_word_at(&format!("{letter}{after}"), 0)?;
    let at = FORMS.find(form)?;
    Some(&FORMS[at..at + 1])
}

// Deliberate punctuation is stronger evidence than a readable lowercase syllable.
fn literal_notation_span(raw: &str, style: Style) -> Option<(usize, usize)> {
    // 2026-10-13: メールアドレス (tanaka@example.com・yamada.taro@example.co.jp)。@ の前後が英数字で、@ の後ろに . で区切った語がある
    // (打っている途中は . の前でもよい)。こうしないと たなか＠example。com になる
    if let Some(at) = raw.find('@') {
        let local_char = |c: char| c.is_ascii_alphanumeric() || "._%+-".contains(c);
        let start = raw[..at].rfind(|c: char| !local_char(c)).map_or(0, |i| i + 1);
        let domain_len = raw[at + 1..].find(|c: char| !(c.is_ascii_alphanumeric() || c == '.' || c == '-')).unwrap_or(raw.len() - at - 1);
        let domain = raw[at + 1..at + 1 + domain_len].trim_end_matches('.');
        let local = &raw[start..at];
        let tld_ok = domain.rsplit_once('.').is_some_and(|(head, tld)| !head.is_empty() && tld.len() >= 2 && tld.bytes().all(|b| b.is_ascii_alphabetic()));
        let typing = !FINISHING.get() && at + 1 + domain_len == raw.len() && !domain.is_empty();
        if !local.is_empty() && local.bytes().any(|b| b.is_ascii_alphabetic()) && (tld_ok || typing) {
            return Some((start, at + 1 + domain.len()));
        }
    }
    const HYPHENATED: &[&str] = &["lo-fi", "sci-fi", "hi-fi", "wi-fi", "e-mail"];
    let extensions = file_extensions();
    let boundary = |suffix: &str| suffix.is_empty() || suffix.starts_with(|c: char| !c.is_ascii_alphabetic())
        || PARTICLES.iter().any(|p| suffix.starts_with(p));
    let lower = raw.to_ascii_lowercase();
    for compound in HYPHENATED {
        for (start, _) in lower.match_indices(compound) {
            let end = start + compound.len();
            let component_start = start + compound.rfind('-').unwrap() + 1;
            let component_end = raw[component_start..].find(|c: char| !c.is_ascii_alphabetic())
                .map_or(raw.len(), |length| component_start + length);
            let component = &lower[component_start..component_end];
            if component_end > end && (is_word(component) || words().context.contains(component)) { continue; }
            let suffix = &raw[end..];
            if !suffix.is_empty() && !suffix.starts_with(|c: char| !c.is_ascii_alphabetic())
                && !japanese_particle_suffix(suffix) { continue; }
            let before = segment_plain(&raw[..start], style);
            if start == 0 || before.last().is_some_and(|t| !t.raw.chars().all(|c| c.is_ascii_alphabetic())
                || PARTICLES.contains(&t.raw.as_str())) { return Some((start, end)); }
        }
    }
    for (dot, ch) in raw.char_indices() {
        if ch != '.' || dot == 0 { continue; }
        let tail = &lower[dot + 1..];
        let extension = extensions.iter().filter(|ext| tail.starts_with(**ext) && boundary(&tail[ext.len()..]))
            .map(|ext| ext.len()).max()
            .or_else(|| (!FINISHING.get() && !tail.is_empty() && extensions.iter().any(|ext| ext.starts_with(tail))).then_some(tail.len()));
        let Some(length) = extension else { continue; };
        let run_start = raw[..dot].rfind(|c: char| !c.is_ascii_alphabetic()).map_or(0, |i| i + raw[i..].chars().next().unwrap().len_utf8());
        let stem = &raw[run_start..dot];
        // 2026-11-05 (仕事 22 の 1): 数字のすぐ後ろの拡張子 (IMG_0001.JPG・report2.pdf・01.mp3) も、. と拡張子を英字のまま (数字はそのまま)
        if period_auto() && stem.is_empty() && raw[..dot].ends_with(|c: char| c.is_ascii_digit()) { return Some((dot, dot + 1 + length)); }
        if stem.is_empty() { continue; }
        // 2026-12-04 (a/anchor、案 C の 1): 点の前の並びは入力の終わりではない (点が続く)。末尾を打ちかけとして読まない
        let previous = if anchor_level() >= 1 { RUN_AT_END.replace(false) } else { RUN_AT_END.get() };
        let tokens = segment_run(stem, style);
        RUN_AT_END.set(previous);
        let mut start = dot;
        for token in tokens.iter().rev() {
            if token.kind != TokenKind::English { break; }
            start -= token.raw.len();
        }
        if start == dot && is_word(&stem.to_ascii_lowercase()) && !learned_kana(&stem.to_ascii_lowercase()) {
            start = run_start;
        }
        // 語の途中の英単語 (ローマ字の語 + 助詞 + 英単語) を探すのは、前からの 23 個の拡張子のときだけ (2026-11-05 に足した mp3 で、
        // mounerune.mp3 = もうねるね。mp3 の rune を英単語とみて rune.mp3 にしていた)
        let old_extension = file_extensions_all()[..23].iter().any(|ext| ext.len() == length && tail.starts_with(*ext));
        if start == dot && (old_extension || !period_auto()) {
            for candidate in run_start..dot {
                let word = &lower[candidate..dot];
                if word.len() < 3 || !is_word(word) || learned_kana(word) { continue; }
                let before = segment_run(&raw[run_start..candidate], style);
                if before.last().is_some_and(|t| PARTICLES.contains(&t.raw.as_str())) {
                    start = candidate;
                    break;
                }
            }
        }
        if start < dot { return Some((start, dot + 1 + length)); }
    }
    // 2026-11-05 (仕事 22 の 2): かなのすぐ後ろの . に続く、小文字で打った拡張子 (siryou.pdfha)。拡張子だけを英字の語にし、. は 。 のまま。
    // 資料.pdf (名詞のあと) か 〜だよ。pdf (文の終わりのあと) かは、変換サーバーが変換するときに品詞で決める (slash_dot.swift)
    for (dot, ch) in raw.char_indices() {
        if !period_auto() { break; }
        if ch != '.' || dot == 0 || !raw[..dot].ends_with(|c: char| c.is_ascii_lowercase()) { continue; }
        if let Some(length) = dot_extension_at(&raw[dot + 1..]) { return Some((dot + 1, dot + 1 + length)); }
    }
    // Initials such as B.o.B are not Japanese sentence punctuation.
    let bytes = raw.as_bytes();
    for start in 0..bytes.len() {
        if !bytes[start].is_ascii_uppercase() { continue; }
        if start > 0 && bytes[start - 1].is_ascii_alphabetic() {
            let before = segment_plain(&raw[..start], style);
            if !before.last().is_some_and(|t| t.kind == TokenKind::Romaji && PARTICLES.contains(&t.raw.as_str())) { continue; }
        }
        let mut end = start + 1;
        let mut dots = 0;
        while end + 1 < bytes.len() && bytes[end] == b'.' && bytes[end + 1].is_ascii_alphabetic() {
            end += 2;
            dots += 1;
        }
        if dots >= 2 && boundary(&raw[end..]) { return Some((start, end)); }
    }
    None
}

/// 2026-11-05 (仕事 22 の 2): かなのすぐ後ろの . に続くと、資料.pdf か 〜だよ。pdf かを変換サーバーが決める拡張子 (小文字で打ったものだけ)。
/// 変換サーバーの dotExtensionForms (slash_dot.swift) と同じ並び。ローマ字として読み切れる綴り (go・ini・iso・java) は入れない
pub fn dot_extensions() -> &'static [&'static str] {
    &["pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "png", "jpg", "jpeg", "gif", "bmp", "svg", "webp", "heic", "tiff",
      "txt", "md", "csv", "zip", "exe", "mp3", "mp4", "wav", "mov", "html", "json"]
}

/// 打った列 tail の頭が、小文字で打った dot_extensions の拡張子で、その後ろが 打ち終わり・英字でも数字でもない字・助詞のとき、拡張子の長さ
fn dot_extension_at(tail: &str) -> Option<usize> {
    let after = |rest: &str| rest.is_empty() || rest.starts_with(|c: char| !c.is_ascii_alphanumeric())
        || (["ha", "ga", "wo", "ni", "de", "to", "mo", "no", "he", "ya", "kara", "made", "yori"].iter().any(|p| rest.starts_with(p))
            && native_romaji_readable(rest, !FINISHING.get()));
    dot_extensions().iter().filter(|ext| tail.starts_with(**ext) && after(&tail[ext.len()..])).map(|ext| ext.len()).max()
}

/// 2026-11-05 (仕事 22 の 2): 英字の語 word が、かなのすぐ後ろの . (前のローマ字の並び before の終わり) に続く、小文字で打った拡張子か。
/// そうなら表記直し (pdf → PDF) をせずに変換サーバーへ渡す (。 のままなら変換サーバーが表の形にする)
pub fn kana_dot_extension(before: &str, word: &str) -> bool {
    period_auto() && before.strip_suffix('.').is_some_and(|b| b.ends_with(|c: char| c.is_ascii_lowercase())) && dot_extensions().contains(&word)
}

/// 2026-11-05 (仕事 22): ファイルの拡張子 (小文字)。英字・数字のすぐ後ろの . に続くと、. と拡張子を英字のまま入れる (literal_notation_span)。
/// 前は dll・json・md・pdf … の 23 個。画像・文書・音・動画・圧縮の拡張子 (png・docx・mp3・zip) を足した
pub fn file_extensions() -> &'static [&'static str] {
    if !period_auto() { return &file_extensions_all()[..23]; }
    file_extensions_all()
}

fn file_extensions_all() -> &'static [&'static str] {
    &["dll", "exe", "config", "json", "jsonl", "js", "jsx", "ts", "tsx", "md", "txt", "py", "rs", "go", "toml", "yaml", "yml", "ini", "csv", "log",
      "pdf", "html", "css",
      "doc", "docx", "xls", "xlsx", "ppt", "pptx", "png", "jpg", "jpeg", "gif", "bmp", "svg", "webp", "heic", "tif", "tiff",
      "zip", "mp3", "mp4", "wav", "mov", "avi", "mkv", "m4a", "xml", "tex", "bat", "ps1", "sh", "cpp", "hpp", "java", "kt", "swift", "rb", "php",
      "htm", "apk", "iso", "tsv", "epub", "psd", "dmg", "msi"]
}

const QUANTITY_UNITS: &[&str] = &[
    "mol", "mmol", "umol", "nmol", "pmol", "M", "mM", "uM", "nM", "pM",
    "L", "l", "mL", "ml", "uL", "ul", "nL", "g", "mg", "kg", "ug", "ng", "pg",
    "m", "mm", "cm", "um", "nm", "km", "s", "ms", "min", "h",
    "Hz", "kHz", "MHz", "GHz", "V", "mV", "A", "mA", "W", "mW",
    "J", "kJ", "Pa", "kPa", "MPa", "K", "N", "Da", "kDa", "bp", "kbp", "Mbp",
];

/// 2026-11-01: よく打つ分野 (設定 input.domains_focus) の英字の略語 (分野辞書の %APPDATA%\HaniWord\domain\domain_<名前>_abbrev.txt。
/// mRNA・NSAIDs・DBMS など。小文字で打つとローマ字として読める略語と、英字の判定の表にもうある語は、表を作るときに除いてある)。
/// (小文字, 表記) の組。文脈用の表 (語の切れ目に収まるときだけ英字。3 字以上) と表記直しの表に足す。利用者専用の表と同じく、
/// 読んでよい場所 (data_dir) からだけ読む。
/// 試験のビルドでは AZK_DOMAINS_FOCUS (, 区切り) で分野を選ぶ
fn domain_abbreviations() -> &'static Vec<(String, String)> {
    static LIST: OnceLock<Vec<(String, String)>> = OnceLock::new();
    LIST.get_or_init(|| {
        let Some(dir) = data_dir() else { return vec![] };
        let focus: Vec<String> = match test_env("AZK_DOMAINS_FOCUS") {
            Some(names) => names.split(',').filter(|name| !name.is_empty()).map(str::to_string).collect(),
            None if crate::engine::fixed_test_setting("english") => vec![],
            None => shared::AppConfig::read_or_default().input.domains_focus,
        };
        let mut out = vec![];
        for name in focus {
            // 名前の決まり (英小文字・数字・_、32 字まで) に合わないものはパスに使わない
            if name.is_empty() || name.len() > 32 || !name.bytes().all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'_') { continue; }
            let path = dir.join("domain").join(format!("domain_{name}_abbrev.txt"));
            if std::fs::metadata(&path).map_or(true, |meta| !meta.is_file() || meta.len() > 256 << 10) { continue; }
            if let Ok(text) = std::fs::read_to_string(&path) { out.extend(parse_abbreviations(&text)); }
        }
        crate::debug_log::write(&format!("auto_english: {} domain abbreviations", out.len()));
        out
    })
}

/// 2026-11-01: よく打つ分野の略語の表にしか無い語 (英字の判定の表にも文脈用の表にも無い語) の表記 (小文字 → 表記)。load_words が入れる
static DOMAIN_ONLY: OnceLock<HashMap<String, String>> = OnceLock::new();

fn domain_abbreviation_form(lower: &str) -> Option<&'static str> {
    DOMAIN_ONLY.get().and_then(|forms| forms.get(lower)).map(String::as_str)
}

/// 略語の表の 1 行 1 語 (表記そのまま。# は説明)。英字だけの 2〜30 字の語 (数字を含む HbA1c・IPv4 は英字の並びに収まらないので使わない)
fn parse_abbreviations(text: &str) -> Vec<(String, String)> {
    text.lines().map(|line| line.trim_start_matches('\u{feff}').trim())
        .filter(|w| (2..=30).contains(&w.len()) && !w.starts_with('#') && w.bytes().all(|b| b.is_ascii_alphabetic()))
        .map(|w| (w.to_ascii_lowercase(), w.to_string())).collect()
}

/// 2026-10-31: 2 字以上でローマ字として読めない単位・記号 (kg・km・mL・Hz・hPa・mmHg・pH) を判定の語に入れる。かなのすぐ後ろ (sonnnakgdesu) で
/// 前の音を巻き込んで表に無い語 (nakg) にしていた。読める単位 (pa = ぱ・min = みん・da = だ) は入れない
fn add_unit_words(set: &mut HashSet<String>) {
    for unit in QUANTITY_UNITS.iter().chain(LETTER_UNITS) {
        let lower = unit.to_ascii_lowercase();
        if lower.len() >= 2 && unit_word_shape(&lower) { set.insert(lower); }
    }
}

/// かなの並びの中で単位として読んでよい形か。ローマ字として読めず、母音で始まらず・終わらず (kda = く + だ の母音の抜け・mpa は compare の中)、
/// n で始まらず (ng・nl・nm は ん + 子音)、音節の打ちかけでない (gy = ぎゃ の打ちかけ)
fn unit_word_shape(lower: &str) -> bool {
    let b = lower.as_bytes();
    !native_romaji_readable(lower, false) && !is_vowel(b[0]) && !is_vowel(b[b.len() - 1]) && b[0] != b'n' && !is_syllable_prefix(lower)
}

/// 2026-10-31: QUANTITY_UNITS に無い単位・記号 (分野ごとの英字の並びの洗い出しで、和文の中で崩れていたもの)
const LETTER_UNITS: &[&str] = &[
    "hPa", "mmHg", "kcal", "ppm", "ppb", "atm", "bpm", "dB", "eV", "keV", "MeV", "GeV", "Bq", "Gy", "Sv", "lx",
    "bps", "kbps", "Mbps", "Gbps", "KB", "MB", "GB", "TB", "pH",
    // 2026-12-05 (単位の表記): 数字のすぐ後ろで単位の形にする表 (UNIT_CASE_FORMS) にあって、ここに無かった単位
    "PB", "THz", "Tbps", "mAh", "Wh", "kWh", "kW",
];

/// 2026-12-05: 数字のすぐ後ろに小文字で打った単位を、決まった大文字小文字の形にする表 (数える前に決めた。probe の unit_case_1205.md)。
/// 1 字の単位 (m・g・w・v・a)・大文字小文字で意味の替わる単位 (mW と MW・ビットの Mb)・略語の表と重なる dB・形の替わらない単位 (kbps・fps) は入れない
const UNIT_CASE_FORMS: &[&str] = &["KB", "MB", "GB", "TB", "PB", "Hz", "kHz", "MHz", "GHz", "THz", "Mbps", "Gbps", "Tbps", "mAh", "Wh", "kWh", "kW"];

/// 数字のすぐ後ろに小文字だけで打った英字の語 w が単位の表 (UNIT_CASE_FORMS) にあれば、その形
pub fn unit_case_after_number(w: &str) -> Option<&'static str> {
    if w.is_empty() || !w.bytes().all(|b| b.is_ascii_lowercase()) { return None; }
    UNIT_CASE_FORMS.iter().copied().find(|u| u.eq_ignore_ascii_case(w))
}

/// 2026-10-31: 数字のあとの 2 字以上の単位 (大文字小文字を問わない) の長さ。単位そのものはローマ字として読めず (pa = ぱ・min = みん は除く)、
/// 後ろが無いか、ローマ字として読める並び (5kgizyou = 5kg以上・100kmueni・60hzmataha) のもの。前は 5|k|gi|じょう・[hzmata] になっていた。
/// 1 字短い単位 (打ったとおりの字で比べる。kg の k は K = ケルビン ではない) + 残りでも読めるとき (10mmade = 10m + まで) は決めない
fn unit_before_kana(run: &str) -> Option<usize> {
    let lower = run.to_ascii_lowercase();
    let unit = |u: &str| QUANTITY_UNITS.iter().chain(LETTER_UNITS).any(|x| *x == u);
    // 打った字は小文字だけか、表の表記どおり (2Gbai の Gb は GB にしない)
    QUANTITY_UNITS.iter().chain(LETTER_UNITS)
        .filter(|u| u.len() <= run.len() && (&run[..u.len()] == **u || (run[..u.len()].bytes().all(|b| b.is_ascii_lowercase()) && run[..u.len()].eq_ignore_ascii_case(u))))
        .map(|u| u.to_ascii_lowercase())
        .filter(|u| u.len() >= 2 && !native_romaji_readable(u, false) && !micro_unit_as_kana(run, u.len()))
        .filter(|u| {
            let rest = &lower[u.len()..];
            // 単位のあとによく来る語 (以上・以下・以内・上・内) が続くなら長いほう (30bpmika = 30bpm 以下。bp + みか にしない)
            let after_unit = ["izyou", "ijou", "ika", "inai", "ue", "uti", "uchi"].iter().any(|w| rest.starts_with(w));
            (rest.is_empty() || native_romaji_readable(rest, !FINISHING.get()))
                && (after_unit || !(unit(&run[..u.len() - 1]) && native_romaji_readable(&lower[u.len() - 1..], !FINISHING.get())))
        })
        .map(|u| u.len()).max()
}

/// 2026-12-05: 数字のすぐ後ろの、μ を u で打つ単位 (ug・um・ul・umol など、小文字で打った u で始まる単位) を、かなとして読む所か。
/// 並び全体がかなとして読めて (907u = 907う・4ugai = 4うがい)、単位のすぐ後ろが助詞 (35ugno) でも単位の後ろによく来る語 (35ugizyou) でもないとき。
/// 並びが入力の終わりで打っている途中なら打ちかけ込みで読む (907u は 907う)。単位そのもので終わる並び (35ug・64um) は打っている途中も単位
/// (かなにすると、打ち終えで末尾の子音を戻す決まり (keep_trailing_stray) が 35うg に戻していた)。
/// 前は u が単位の頭なので、打っている途中は u のまま、ug のあとが読める並びなら ug を単位にしていた (4ugai → 4ug + あい)
fn micro_unit_as_kana(run: &str, unit_len: usize) -> bool {
    let rest = &run[unit_len.min(run.len())..];
    if rest.is_empty() && QUANTITY_UNITS.iter().chain(LETTER_UNITS).any(|u| *u == run) { return false; }
    run.starts_with('u') && run[..unit_len.min(run.len())].bytes().all(|b| b.is_ascii_lowercase())
        && !["ha", "ga", "wo", "no", "ni", "de", "to", "mo", "he", "ya"].iter().any(|p| rest.starts_with(p))
        && !["izyou", "ijou", "ika", "inai", "ue", "uti", "uchi"].iter().any(|w| rest.starts_with(w))
        && native_romaji_readable(&run.to_ascii_lowercase(), RUN_AT_END.get() && !FINISHING.get())
}

/// 2026-12-28: 1 字の単位と後ろの助詞の頭が、合わせて 1 つの音節になる所か (s + ha = しゃ・h + ya = ひゃ)。数字の後ろのその音は助数詞の頭
/// (社・車・百・脈) なので、単位にしない。前は 6sha が 6s + は、6syano が 6s + やの になっていた。合わせても 1 音にならない組 (m + ha・g + ha) は単位のまま
fn unit_joins_particle(run: &str, unit_len: usize) -> bool {
    unit_len == 1 && run.len() >= 3 && run.is_char_boundary(3) && run[..3].bytes().all(|b| b.is_ascii_lowercase())
        && SHORT_TERM_BOUNDARY.contains(&&run[1..3]) && SYLLABLES.contains(&&run[..3])
}

fn quantity_before(tokens: &[Token]) -> bool {
    if let [.., unit, slash] = tokens {
        if slash.kind == TokenKind::English && slash.raw == "/" && QUANTITY_UNITS.contains(&unit.raw.as_str()) {
            return true;
        }
    }
    tokens.iter().rev().find(|t| !t.raw.chars().all(|c| c == ' ' || c == '\t'))
        .is_some_and(|t| t.raw.chars().last().is_some_and(|c| c.is_ascii_digit() || ('\u{ff10}'..='\u{ff19}').contains(&c)))
}

/// 2026-10-20: 英字の語 (GPT・Pixel・iPhone・GPT-) のすぐ後ろが数字で終わっているか (GPT4o の o の手前)
fn latin_before_digits(tokens: &[Token]) -> bool {
    let mut k = tokens.len();
    while k > 0 && !tokens[k - 1].raw.is_empty() && tokens[k - 1].raw.chars().all(|c| c.is_ascii_digit()) { k -= 1; }
    k < tokens.len() && k > 0 && tokens[k - 1].kind == TokenKind::English
        && tokens[k - 1].raw.chars().last().is_some_and(|c| c.is_ascii_alphabetic() || c == '-')
}

fn segment_quantity_run(run: &str, style: Style, after_number: bool, after_long_vowel: bool, after_latin_number: bool) -> Vec<Token> {
    // 2026-10-20: 英字の語 + 数字 のすぐ後ろの小文字 1 字 (GPT4o・Pixel8a・iPhone16e) は型番の一部として英字。
    // 入力の終わり (Space・Enter を押した時点)・記号や空白の前か、後ろが を・で のときだけ (母音 1 字 + を・で で始まる日本語の語はまず無い)。
    // ほかの助詞の前 (o + to = 音、a + no = あの) は日本語の語の頭と見分けられないので、迷ったら日本語
    if after_latin_number && run.as_bytes()[0].is_ascii_lowercase() {
        let rest = &run[1..];
        let at_end = rest.is_empty() && (FINISHING.get() || !RUN_AT_END.get());
        let before_particle = (rest.starts_with("wo") || rest.starts_with("de")) && native_romaji_readable(rest, !FINISHING.get());
        if at_end || before_particle {
            let mut tokens = vec![Token { raw: run[..1].into(), kind: TokenKind::English }];
            if !rest.is_empty() { tokens.extend(segment_run(rest, style)); }
            return tokens;
        }
    }
    if after_long_vowel && run.bytes().all(|c| c.is_ascii_lowercase())
        && !is_word(run) && !words().context.contains(run)
        && native_romaji_readable(run, !FINISHING.get()) {
        return super::romaji_style::simulate(run).into_iter()
            .map(|unit| Token { raw: unit.keys, kind: TokenKind::Romaji }).collect();
    }
    if after_number {
        let length = QUANTITY_UNITS.iter().filter(|unit| run.starts_with(**unit) && !micro_unit_as_kana(run, unit.len()) && !unit_joins_particle(run, unit.len()))
            .filter(|unit| {
                let rest = &run[unit.len()..];
                rest.is_empty() || ["ha", "ga", "wo", "no", "ni", "de", "to", "mo", "he", "ya"].iter().any(|p| rest.starts_with(p))
                    || (!FINISHING.get() && (is_syllable_prefix(rest) || rest == "n"))
            })
            .map(|unit| unit.len()).max()
            .or_else(|| unit_before_kana(run));
        if let Some(length) = length {
            let mut tokens = vec![Token { raw: run[..length].into(), kind: TokenKind::English }];
            if length < run.len() { tokens.extend(segment_run(&run[length..], style)); }
            return tokens;
        }
        if !FINISHING.get() && QUANTITY_UNITS.iter().any(|unit| unit.starts_with(run)) && !micro_unit_as_kana(run, run.len()) {
            return vec![Token { raw: run.into(), kind: TokenKind::English }];
        }
        return after_number_run(|| segment_run(run, style));
    }
    segment_run(run, style)
}

fn segment_plain(raw: &str, style: Style) -> Vec<Token> {
    let mut tokens = vec![];
    let mut run = String::new();
    // 英字の連続ごとの (始まりの token, 終わりの token)。空白で区切った英単語の並びを見るため
    let mut runs: Vec<(usize, usize)> = vec![];
    let all: Vec<char> = raw.chars().collect();
    for (k, &c) in all.iter().enumerate() {
        // 数字にはさまれた . , は小数点・桁区切り (2.0, 1,000)。英字のまま入れる。
        // , は後ろがちょうど 3 桁のときだけ (iOS と同じ。1,00 は 1、00)。打っている途中 (末尾が 3 桁未満) は , のまま
        let group = all[k + 1..].iter().take_while(|n| n.is_ascii_digit()).count();
        let comma_ok = c != ',' || group == 3 || (group < 3 && k + 1 + group == all.len());
        if number_punctuation() && (c == '.' || c == ',') && comma_ok && run.is_empty() && k > 0 && all[k - 1].is_ascii_digit() && group > 0 {
            tokens.push(Token { raw: c.to_string(), kind: TokenKind::English });
            continue;
        }
        if c.is_ascii_alphabetic() {
            run.push(c);
        } else {
            // 2026-11-06 (まとめ役 09:57): z 1 字 (前が英字でない) のすぐ後ろの . , / - [ ] は、Mozc と同じ z ＋記号の近道 (… ‥ ・ 〜 『 』)。
            // z も記号もローマ字の側に入れて、変換サーバーのローマ字の表で字にする (/ と . の打ち分け・英字の後ろのハイフンの決まりにかけない)
            // ローマ字のすぐ後ろ (korez. = これ…) も同じ。並び全体が英単語の表の語 (jazz・quiz・fizz) のときと、z の前がローマ字として読めないときは今までどおり
            let z_shortcut = ".,/-[]".contains(c) && run.ends_with('z')
                && (run == "z" || (!is_word(&run.to_ascii_lowercase()) && native_romaji_readable(&run[..run.len() - 1], false)));
            if z_shortcut {
                let head = &run[..run.len() - 1];
                if !head.is_empty() {
                    let after_long_vowel = tokens.last().is_some_and(|t: &Token| t.kind == TokenKind::Romaji && t.raw == "-");
                    let first = tokens.len();
                    tokens.extend(segment_plain_run_after_slash(head, style, &tokens, after_long_vowel));
                    runs.push((first, tokens.len()));
                }
                tokens.push(Token { raw: "z".into(), kind: TokenKind::Romaji });
                tokens.push(Token { raw: c.to_string(), kind: TokenKind::Romaji });
                run.clear();
                continue;
            }
            if !run.is_empty() {
                let after_long_vowel = tokens.last().is_some_and(|t: &Token| t.kind == TokenKind::Romaji && t.raw == "-");
                let previous = RUN_AT_END.replace(false);
                let previous_digit = RUN_BEFORE_DIGIT.replace(c.is_ascii_digit());
                let previous_hyphen = RUN_BEFORE_HYPHEN.replace(c == '-');
                let first = tokens.len();
                tokens.extend(segment_plain_run_after_slash(&run, style, &tokens, after_long_vowel));
                runs.push((first, tokens.len()));
                RUN_AT_END.set(previous);
                RUN_BEFORE_DIGIT.set(previous_digit);
                RUN_BEFORE_HYPHEN.set(previous_hyphen);
                run.clear();
            }
            // 英単語のすぐ後ろの - は長音 (ー) ではなくハイフン (e-mail)
            let after_english = tokens.last().is_some_and(|t| t.kind == TokenKind::English);
            let unit_slash = c == '/' && tokens.last().is_some_and(|t| t.kind == TokenKind::English && QUANTITY_UNITS.contains(&t.raw.as_str()));
            // 2026-11-05 (仕事 22 の 1、まとめ役 12:28): 数字のすぐ後ろと、小文字の英字の語のすぐ後ろの / は、・ にせず半角の / (1/2・11/5・and/or・
            // github/main・w/o)。打った時点で左の字で決める。Wikipedia 日本語版で / が 9 割を越える形だけ (小文字の語 0.928・小文字 1 字 0.920)。
            // 略語 (CT・DVD 0.532)・頭だけ大文字 (Youtube 0.758)・混ざる語 (iPhone 0.639)・大文字 1 字 (ジョン・F・ケネディ 0.278) と、
            // 名前の中 (前が ・: フォン・der) は ・ のまま (tools/slash_dot/scan_latin_pairs.py)。略語どうしの決まった組 (TCP/IP) と、
            // 数字にはさまれた / で後ろの語が ・ の形のもの (1・2年生) は、変換するときに変換サーバーが決め直す (slash_dot.swift)
            let lower_word = after_english && tokens.last().is_some_and(|t| !t.raw.is_empty() && t.raw.bytes().all(|b| b.is_ascii_lowercase()))
                && !(tokens.len() >= 2 && tokens[tokens.len() - 2].kind == TokenKind::Romaji && tokens[tokens.len() - 2].raw == "/");
            let latin_slash = c == '/' && slash_auto() && ((k > 0 && all[k - 1].is_ascii_digit()) || lower_word);
            // 2026-11-05 (仕事 28 の 1): いつも半角の / か . にする設定なら、かなの入力中もいつも英字の側 (半角)
            let always_latin = always_latin_mark(c);
            // 2026-11-26: 数字のすぐ後ろの - と + は半角のまま (数字の間の . , と同じ設定 input.number_punctuation)。長音 (ー)・全角にすると、変換サーバーが
            // イオンの電荷 (SO42- = SO₄²⁻・Fe3+ = Fe³⁺) と見分けられず、後ろにかなを続けると SO42ー に崩れていた。範囲 (3-5時)・型番 (A4-サイズ) も長音にしない。
            // 化学式かどうかは変換サーバー (notation の chemicalIon) が決める
            let after_digit_sign = (c == '-' || c == '+') && number_punctuation() && run.is_empty() && k > 0 && all[k - 1].is_ascii_digit();
            // 2026-11-26: 英字の側に読めた、小文字の短い語で母音で終わるもの (a・nee・sou) のすぐ後ろの - は、後ろが英単語でなければ長音 (あー + 数字・えー + と)。
            // 英単語のすぐ後ろのハイフン (e-mail・Cl-) は今までどおり。後ろに英字が続き、その頭が表の英単語 (3 字以上) なら英単語のハイフン
            let long_vowel = c == '-' && after_english && tokens.last().is_some_and(|t| {
                let w = t.raw.as_str();
                (1..=3).contains(&w.len()) && w.bytes().all(|b| b.is_ascii_lowercase()) && native_romaji_readable(w, false) && is_vowel(w.as_bytes()[w.len() - 1])
            }) && {
                let rest: String = all[k + 1..].iter().take_while(|n| n.is_ascii_alphabetic()).collect::<String>().to_ascii_lowercase();
                !(3..=rest.len()).any(|e| is_word(&rest[..e]))
            };
            // 長音にするときは、前の語もかなの側に戻す (a + ー = あー。英字の a のままだと aー になる)
            if long_vowel {
                if let Some(last) = tokens.last_mut() { last.kind = TokenKind::Romaji; }
            }
            let kind = if (c == '-' && after_english && !long_vowel) || after_digit_sign || unit_slash || latin_slash || always_latin { TokenKind::English } else { TokenKind::Romaji };
            tokens.push(Token { raw: c.to_string(), kind });
        }
    }
    if !run.is_empty() {
        let after_long_vowel = tokens.last().is_some_and(|t| t.kind == TokenKind::Romaji && t.raw == "-");
        let first = tokens.len();
        tokens.extend(segment_plain_run_after_slash(&run, style, &tokens, after_long_vowel));
        runs.push((first, tokens.len()));
    }
    join_hyphen_compounds(english_phrase_runs(numeronym_runs(tokens, &runs), &runs))
}

/// 2026-11-27: ハイフンでつないだ英語の語 (ad-blocker・bio-break・pt-query-digest)。ハイフンの片側が、英字に読めた 4 字以上のローマ字として読めない語なら、
/// 反対側の英字の並び (5 字まで。表の英単語か文脈用の表の語か、ローマ字として読めないもの) も 1 つの英字の語にし、ハイフンも英字にする。
/// 前は短い側がかなに読まれ、ハイフンが長音になっていた (あd + ー + blocker)。読める語どうし (ra-men・bi-ru) はつながない (英字の語が無いので)
fn join_hyphen_compounds(mut tokens: Vec<Token>) -> Vec<Token> {
    let letters = |t: &Token| !t.raw.is_empty() && t.raw.bytes().all(|b| b.is_ascii_alphabetic());
    // 英字の並び (かなの区切りも含めた、英字だけの字句の続き) の範囲
    let mut runs: Vec<(usize, usize)> = vec![];
    let mut i = 0;
    while i < tokens.len() {
        if letters(&tokens[i]) {
            let start = i;
            while i < tokens.len() && letters(&tokens[i]) { i += 1; }
            runs.push((start, i));
        } else {
            i += 1;
        }
    }
    let anchor = |range: (usize, usize), tokens: &[Token]| range.1 - range.0 == 1 && {
        let t = &tokens[range.0];
        t.kind == TokenKind::English && t.raw.len() >= 4 && !native_romaji_readable(&t.raw.to_ascii_lowercase(), false)
    };
    let short_side = |range: (usize, usize), tokens: &[Token]| {
        let w: String = tokens[range.0..range.1].iter().map(|t| t.raw.as_str()).collect::<String>().to_ascii_lowercase();
        w.len() <= 5 && !learned_kana(&w) && (is_word(&w) || words().context.contains(&w) || !native_romaji_readable(&w, false))
    };
    let mut join = vec![false; runs.len()];
    let mut hyphens = vec![];
    for k in 0..runs.len().saturating_sub(1) {
        let (left, right) = (runs[k], runs[k + 1]);
        if right.0 != left.1 + 1 || tokens[left.1].raw != "-" { continue; }
        if (anchor(right, &tokens) && short_side(left, &tokens)) || (anchor(left, &tokens) && short_side(right, &tokens)) {
            join[k] = true;
            join[k + 1] = true;
            hyphens.push(left.1);
        }
    }
    if hyphens.is_empty() {
        return tokens;
    }
    for &h in &hyphens {
        tokens[h].kind = TokenKind::English;
    }
    // 後ろの並びから 1 つの英字の語にまとめる (前の並びの位置がずれないように)
    for (k, &(start, end)) in runs.iter().enumerate().rev() {
        if !join[k] { continue; }
        let raw: String = tokens[start..end].iter().map(|t| t.raw.as_str()).collect();
        tokens.splice(start..end, [Token { raw, kind: TokenKind::English }]);
    }
    tokens
}

/// 2026-11-05 (仕事 22 の 1): 小文字の英字の語のすぐ後ろの半角の / (and/or・src/main・input/output) に続く並びは、全体が英単語の表の語なら英字の語に
fn segment_plain_run_after_slash(run: &str, style: Style, before: &[Token], after_long_vowel: bool) -> Vec<Token> {
    let latin_slash = matches!(before, [.., word, slash] if slash.kind == TokenKind::English && slash.raw == "/"
        && word.kind == TokenKind::English && word.raw.bytes().all(|b| b.is_ascii_lowercase()));
    let lower = run.to_ascii_lowercase();
    if slash_auto() && latin_slash && (is_word(&lower) || TWO_LETTER_WORDS.contains(&lower.as_str())) && !learned_kana(&lower) {
        return vec![Token { raw: run.to_string(), kind: TokenKind::English }];
    }
    segment_plain_run(run, style, before, after_long_vowel)
}

/// segment_plain の英字の並び 1 つ (前に記号・空白・数字があるか、入力の頭)。
/// 2026-10-31: 並びの頭の zh・zj・zk・zl は矢印 (← ↓ ↑ →) の綴りのまま、後ろを打ち進めても英字の語に入れない
/// (前は zhkousin が [zh] + こうしん になり、打った時点で見えていた ← が zh に戻っていた)。並びが表の英単語で始まるとき (zlib) は今までどおり。
/// 英字・読めない字のあと (xzk) は今までどおり。かなのあと (korezh) は segment_run_raw が矢印の綴りとして読む
fn segment_plain_run(run: &str, style: Style, before: &[Token], after_long_vowel: bool) -> Vec<Token> {
    let lower = run.to_ascii_lowercase();
    let arrow = run.len() > 2 && matches!(&run.as_bytes()[..2], b"zh" | b"zj" | b"zk" | b"zl")
        && !(3..=lower.len().min(30)).any(|end| is_word(&lower[..end]) || words().context.contains(&lower[..end]));
    if arrow {
        let mut tokens: Vec<Token> = run[..2].chars().map(|c| Token { raw: c.to_string(), kind: TokenKind::Romaji }).collect();
        tokens.extend(segment_quantity_run(&run[2..], style, false, false, false));
        return tokens;
    }
    segment_quantity_run(run, style, quantity_before(before), after_long_vowel, latin_before_digits(before))
}

/// 2026-10-13: 数字をはさんだ短い小文字の英字 (i18n・l10n・k8s・h2o・b2b・p2p) は全体を英字に。両側が 1〜2 字で、
/// どちらかがローマ字で読めない字か、数字が 2 桁以上のときだけ (dai1kai = 第1回 は両側が読めて長いので対象外)。トークンの数は変えない
fn numeronym_runs(mut tokens: Vec<Token>, runs: &[(usize, usize)]) -> Vec<Token> {
    for pair in runs.windows(2) {
        let (left, right) = (pair[0], pair[1]);
        let between = &tokens[left.1..right.0];
        if between.is_empty() || !between.iter().all(|t| t.raw.chars().all(|c| c.is_ascii_digit())) { continue; }
        let text = |(a, b): (usize, usize), tokens: &[Token]| tokens[a..b].iter().map(|t| t.raw.as_str()).collect::<String>();
        let (l, r) = (text(left, &tokens), text(right, &tokens));
        // 大文字を含むもの (H2O・H2SO4・CuSO4 のような化学式) は対象外。変換サーバーが元素記号と数字を見て下付きにする
        if l.bytes().chain(r.bytes()).any(|b| b.is_ascii_uppercase()) { continue; }
        let digits: usize = between.iter().map(|t| t.raw.len()).sum();
        if l.len() > 2 || r.len() > 2 { continue; }
        // 後ろがかな 1 字に読める 2 文字 (x86 + no、m3 + ka) は助詞なので巻き込まない
        if r.len() == 2 && native_romaji_readable(&r, false) { continue; }
        if !(digits >= 2 || !native_romaji_readable(&l, false) || !native_romaji_readable(&r, false)) { continue; }
        for t in tokens[left.0..right.1].iter_mut() { t.kind = TokenKind::English; }
    }
    tokens
}

/// 2026-10-13: 空白 1 つで区切った英単語の並び (thank you・this is a pen・open the file)。2 語以上がどれも英単語で、
/// うち 1 語がもう英字なら、並び全体を英字にする (you・a・the を よう・あ にしない)。日本語の語 (github no settei の settei) が
/// 混ざる並びはそこで切れるので、の は日本語のまま。英語の文を崩しやすい型
fn english_phrase_runs(tokens: Vec<Token>, runs: &[(usize, usize)]) -> Vec<Token> {
    if runs.len() < 2 {
        return tokens;
    }
    let text = |&(a, b): &(usize, usize)| tokens[a..b].iter().map(|t| t.raw.as_str()).collect::<String>();
    let known = |w: &str| {
        let l = w.to_ascii_lowercase();
        (words().set.contains(&l) || words().context.contains(&l) || TWO_LETTER_WORDS.contains(&l.as_str()) || l == "a" || l == "i")
            && !learned_kana(&l)
    };
    // もう英字になっている語か、ローマ字として読み切れない英単語 (tomorrow) を、英語の並びの手がかりにする
    let english = |&(a, b): &(usize, usize)| tokens[a..b].iter().all(|t| t.kind == TokenKind::English)
        || !native_romaji_readable(&text(&(a, b)).to_ascii_lowercase(), false);
    // 固有名詞 (大文字を含む語・表記直しの表にある語) のすぐ後ろの助詞は日本語 (GitHub no repo の no、Google to Apple の to)。
    // 英語として不自然な並び (github no)
    let proper = |w: &str| (w.len() > 1 && w.chars().any(|c| c.is_ascii_uppercase())) || canonical_case(&w.to_ascii_lowercase()).is_some();
    let spaced = |left: &(usize, usize), right: &(usize, usize)| right.0 == left.1 + 1 && tokens[left.1].raw == " ";
    let mut convert = vec![false; runs.len()];
    let mut i = 0;
    while i < runs.len() {
        if !known(&text(&runs[i])) { i += 1; continue; }
        // 固有名詞の直後の助詞は、次の並びの頭にもしない (Google to Apple の to)
        if i > 0 && spaced(&runs[i - 1], &runs[i]) && PARTICLES.contains(&text(&runs[i]).to_ascii_lowercase().as_str())
            && proper(&text(&runs[i - 1])) { i += 1; continue; }
        let mut j = i + 1;
        while j < runs.len() && spaced(&runs[j - 1], &runs[j]) && known(&text(&runs[j]))
            && !(PARTICLES.contains(&text(&runs[j]).to_ascii_lowercase().as_str()) && proper(&text(&runs[j - 1]))) { j += 1; }
        let next = j;
        // 並びの端の助詞が、空白をはさんで日本語の語に続くなら日本語 (github no settei の no、settei no github の no)
        let particle = |k: usize| PARTICLES.contains(&text(&runs[k]).to_ascii_lowercase().as_str());
        let mut start = i;
        let mut end = j;
        while end - start >= 2 && particle(end - 1) && end < runs.len() && spaced(&runs[end - 1], &runs[end]) && !known(&text(&runs[end])) { end -= 1; }
        while end - start >= 2 && particle(start) && start > 0 && spaced(&runs[start - 1], &runs[start]) && !known(&text(&runs[start - 1])) { start += 1; }
        if end - start >= 2 && runs[start..end].iter().any(english) {
            for k in start..end { convert[k] = true; }
        }
        i = next;
    }
    if !convert.iter().any(|c| *c) {
        return tokens;
    }
    let mut out = Vec::with_capacity(tokens.len());
    let mut at = 0;
    for (k, range) in runs.iter().enumerate() {
        if !convert[k] { continue; }
        out.extend(tokens[at..range.0].iter().cloned());
        out.push(Token { raw: text(range), kind: TokenKind::English });
        at = range.1;
    }
    out.extend(tokens[at..].iter().cloned());
    out
}

pub fn has_english(tokens: &[Token]) -> bool {
    tokens.iter().any(|t| t.kind == TokenKind::English)
}

/// 連続する同じ種類をまとめる (サーバーへ入れるとき用)
pub fn runs(tokens: &[Token]) -> Vec<(String, TokenKind)> {
    let mut out: Vec<(String, TokenKind)> = vec![];
    for t in tokens {
        match out.last_mut() {
            Some((text, kind)) if *kind == t.kind && t.kind == TokenKind::Romaji => text.push_str(&t.raw),
            _ => out.push((t.raw.clone(), t.kind.clone())),
        }
    }
    out
}

/// 2026-12-25: ん の区切りの ' (numan'ano = ぬまんあの) の、打った列の中の位置 (バイト)。n 1 つのすぐ後ろの ' で、次が母音・y・n のとき
/// (' が無いと、な行・にゃ・ん の打ち方と読まれる所) だけを区切りとみる。前に閉じていない ' があれば、引用符を閉じる ' とみて残す。
/// 英字の語の ' (can't・rock'n'roll) と、中国語・韓国語の範囲の ' は数えない
pub fn n_separators(runs: &[(String, TokenKind)]) -> Vec<usize> {
    let (mut found, mut quoted, mut at) = (vec![], false, 0);
    for (text, kind) in runs {
        if *kind == TokenKind::Romaji && text.contains('\'') {
            let units = super::romaji_style::simulate(text);
            let mut start = 0;
            for (i, unit) in units.iter().enumerate() {
                let end = start + unit.keys.len();
                if unit.keys == "'" {
                    let after_n = i.checked_sub(1).is_some_and(|before| units[before].kana == "ん" && units[before].keys == "n");
                    if after_n && !quoted && text[end..].starts_with(['a', 'i', 'u', 'e', 'o', 'y', 'n']) { found.push(at + start); } else { quoted = !quoted; }
                }
                start = end;
            }
        }
        at += text.len();
    }
    found
}

/// かなにする並び: 連続する同じ種類をまとめ、ん の区切りの ' を n に替える (numan'ano は numan・n・ano の並び)。字の数は打った列と同じ。区切りがあったかも返す
pub fn kana_runs(tokens: &[Token]) -> (Vec<(String, TokenKind)>, bool) {
    let mut runs = runs(tokens);
    let separators = n_separators(&runs);
    let mut at = 0;
    for (text, _) in &mut runs {
        let end = at + text.len();
        for &separator in separators.iter().filter(|&&s| (at..end).contains(&s)) { text.replace_range(separator - at..=separator - at, "n"); }
        at = end;
    }
    (runs, !separators.is_empty())
}

/// 打ち終えた区切り (segment_finishing) を、打った列が同じあいだ使い回す (2027-01-02。変換した時の綴りの直しが、同じ列を 3 回区切り直していた)。
/// 打った列が替わったら区切り直すので、前の列の区切りは返らない
#[derive(Default)]
pub struct FinishedRun {
    typed: String,
    tokens: Vec<Token>,
}

impl FinishedRun {
    pub fn tokens(&mut self, typed: &str) -> &[Token] {
        if self.typed != typed {
            self.tokens = segment_finishing(typed);
            self.typed = typed.to_string();
        }
        &self.tokens
    }
}

/// 2026-10-28 (試験中): ローマ字の母音の抜け (souiuktodesu の k = そういうことです) を直す候補。tokens は打った列の区切り (打ち終えたなら segment_finishing)。
/// 打った文字の列に母音を補う位置 (バイト) と母音の組を返す。どれを選ぶか (選ばないか) は変換サーバーの採点 (ScoreReadings) で決める (composition.rs の repair_typos。測りは vowel_repair_probe)。
/// 直すのはローマ字として読めない子音 1 字 (so|u|i|u|k|to の k) だけ。英字にした語 (英単語の表の kid・表に無い語の規則の語) は、
/// 打ったとおりが英単語や名前のことがあるので直さない (英語の自動判別とぶつけない。10-28 の決定)。打っている途中の末尾の子音は打ちかけなので直さない。
/// 前後はかな (読めるローマ字) か並びの端のときだけ (読めない字の並び dmm・npm は名前や略語とみて直さない)。補う所が 3 か所以上ある入力も直さない
pub fn vowel_repairs(tokens: &[Token], finishing: bool) -> Vec<(usize, char)> {
    let stray = |j: usize| stray_consonant(tokens, j);
    let kana = |j: usize| tokens[j].kind == TokenKind::Romaji && !stray(j);
    let mut out: Vec<(usize, char)> = vec![];
    let mut at = 0;
    for (k, t) in tokens.iter().enumerate() {
        let last = k + 1 == tokens.len();
        if stray(k) && (k == 0 || kana(k - 1)) && (last || kana(k + 1)) && (finishing || !last) {
            for v in ['a', 'i', 'u', 'e', 'o'] {
                if native_romaji_readable(&format!("{}{v}", t.raw), false) { out.push((at + 1, v)); }
            }
        }
        // かなのあとの矢印の綴り (zh・zj・zk) の 2 字目が後ろとつないで音として読めるとき (ka + zk + u = kaz[o]ku) は、z のあとの母音の抜けの候補も
        // 今までどおり出す (矢印の綴りを 1 つの区切りにする前は、z が読めない子音 1 字で候補が出ていた。選ぶかは変換サーバーの採点)。l は かな の頭にしない
        let arrow_then_kana = t.kind == TokenKind::Romaji && is_arrow_spelling(t.raw.as_bytes()) && !t.raw.ends_with('l') && k > 0 && kana(k - 1)
            && tokens.get(k + 1).is_some_and(|next| next.kind == TokenKind::Romaji && is_syllable(&format!("{}{}", &t.raw[1..], next.raw)));
        if arrow_then_kana {
            out.extend(['a', 'i', 'u', 'e', 'o'].into_iter().map(|v| (at + 1, v)));
        }
        at += t.raw.len();
    }
    let mut spots: Vec<usize> = out.iter().map(|&(p, _)| p).collect();
    spots.dedup();
    if spots.len() > 2 { vec![] } else { out }
}

/// 読めない子音 1 字のローマ字 (っ になる重ね kk・tch の t は読める)
fn stray_consonant(tokens: &[Token], j: usize) -> bool {
    let consonant = |c: u8| c.is_ascii_lowercase() && !is_vowel(c) && c != b'n';
    let (b, next) = (tokens[j].raw.as_bytes(), tokens.get(j + 1).map_or("", |t| t.raw.as_str()));
    tokens[j].kind == TokenKind::Romaji && b.len() == 1 && consonant(b[0])
        && next.as_bytes().first() != Some(&b[0]) && !(b[0] == b't' && next.starts_with("ch"))
}

/// 2026-11-04 (仕事 20、試験の切り替え AZK_VOWEL_IN_ENGLISH=0 で切る): 英字の区切りの中の母音の抜けも直す候補にするか
pub fn vowel_in_english_enabled() -> bool {
    static ENABLED: OnceLock<bool> = OnceLock::new();
    *ENABLED.get_or_init(|| test_env("AZK_VOWEL_IN_ENGLISH").as_deref() != Some("0"))
}

/// 2026-11-04 (仕事 20): 英字の区切りの中の母音の抜けを直すのに要る、読みだけの AI の点数の差 (試験では AZK_VOWEL_IN_ENGLISH_MARGIN で替える)。
/// 2026-11-05 の測り (例文の打鍵、母音を 1 つ抜いた dev 1,972 件と正しく打った dev 1,972 件) で 10 を選んだ: 打鍵が正しく直る 462 (前の形 222)・
/// 違う形に直す 6・正しく打った行を変える 0 (差 8 で 577・6・2、6 で 701・8・4)。test 2,016 件で 414 (前の形 189)・5・4 (4 は前の形と同じ)
pub fn english_repair_margin() -> f32 {
    static MARGIN: OnceLock<f32> = OnceLock::new();
    *MARGIN.get_or_init(|| test_env("AZK_VOWEL_IN_ENGLISH_MARGIN").and_then(|v| v.parse().ok()).unwrap_or(10.0))
}

/// 英字の区切りの中の候補を作る時間の上限 (1 回の Space で)
pub const ENGLISH_REPAIR_LIMIT: std::time::Duration = std::time::Duration::from_millis(500);

/// 英字の区切りの中の候補を作るとき、その前後のローマ字を何音まで区切り直すか (片側)。2027-01-02: 前は隣の英字・記号までの全部で、切れ目の無い長い文では
/// 候補 1 つごとに文の全体を区切り直していた
const ENGLISH_REPAIR_NEAR: usize = 8;

/// 英字の区切り k を直すときに区切り直す範囲 (区切りの番号。後ろは含まない)。前後の小文字のローマ字を ENGLISH_REPAIR_NEAR 音ずつまで。隣の英字の区切り・記号・数字は越えない
fn english_repair_range(tokens: &[Token], k: usize) -> (usize, usize) {
    let kana = |t: &&Token| t.kind == TokenKind::Romaji && t.raw.bytes().all(|b| b.is_ascii_lowercase());
    let before = tokens[..k].iter().rev().take(ENGLISH_REPAIR_NEAR).take_while(kana).count();
    let after = tokens[k + 1..].iter().take(ENGLISH_REPAIR_NEAR).take_while(kana).count();
    (k - before, k + 1 + after)
}

/// 2026-11-04 (仕事 20): 母音の抜けで、抜けた所の子音が隣の英字とつながって英字の区切りになった所 (watsh + iha = わたしは・
/// lobbym + dottara = lobby もどったら・thumbnailchottotenukikam = thumbnail ちょっと手抜きかも)。vowel_repairs は読めない子音 1 字の
/// ローマ字しか見ず、10-30 の例文の測りでは母音の抜けの 66% がこの形で直らなかった (英語の判定と母音の直しが、読めない子音の並びという同じ手がかりを取り合う)。
/// 小文字だけで英単語の表のどれにも無い英字の区切りごとに、中の子音のすぐ後ろ (次が子音か区切りの終わり) に母音を 1 字足して打ち終えたときの区切りをやり直し、
/// その区切りの字が全部読めるローマ字か表の英単語になる足し方のうち、表に無い英字の字数がいちばん少ないもの (同じ数なら全部) を 1 組にする。
/// 区切り直すのは前後のローマ字 8 音ずつまでで (english_repair_range)、回数は 1 回の Space で 120 回まで (超えたら、そこまでの組だけ)。
/// 2027-01-02: 時間にも上限 (limit) を置く。間に英単語の無い長い列では 1 回の区切り直しが長く、80 字で合わせて 6.8 秒かかることがあった。超えたら None (この入力の母音は直さない)
/// (組の中は (打った列の中の位置 (バイト。母音を入れる所), 母音))。2 字以上足さないと読めない並び (kbctl・npm) は組にならない。
/// 大文字を含む区切り (Shift を押した) と表の語 (英単語・社名・表記直しの表・覚えた語) は英語のまま。足すと表の英単語が区切りから消える足し方も採らない。
/// どれを選ぶか (選ばないか) は変換サーバーの採点で決める (composition.rs の repair_typos。差は english_repair_margin)。tokens は typed を打ち終えた区切り
pub fn vowel_repairs_in_english(typed: &str, tokens: &[Token], limit: std::time::Duration) -> Option<Vec<Vec<(usize, char)>>> {
    let started = std::time::Instant::now();
    let lower = |w: &str| !w.is_empty() && w.bytes().all(|b| b.is_ascii_lowercase());
    let known = known_repair_word;
    // 表に無い小文字の英字と、読めない子音 1 字のローマ字の字数 (足したあと、子音がローマ字の側に 1 字で残る足し方 (tnki → t + niki) を数えるため)
    let unknown = |tokens: &[Token]| tokens.iter().enumerate()
        .filter(|&(j, t)| (t.kind == TokenKind::English && lower(&t.raw) && !known(&t.raw)) || stray_consonant(tokens, j)).map(|(_, t)| t.raw.len()).sum::<usize>();
    let english = |tokens: &[Token]| {
        let mut words: Vec<String> = tokens.iter().filter(|t| t.kind == TokenKind::English && known(&t.raw)).map(|t| t.raw.to_ascii_lowercase()).collect();
        words.sort_unstable();
        words
    };
    let mut starts = Vec::with_capacity(tokens.len() + 1);
    let mut at = 0;
    for t in tokens {
        starts.push(at);
        at += t.raw.len();
    }
    starts.push(at);
    let mut groups = vec![];
    // 区切り直す回数の上限 (長い英字の区切りで Space が遅くならないように)
    let mut tries = 0;
    'tokens: for (k, t) in tokens.iter().enumerate() {
        if t.kind != TokenKind::English || t.raw.len() < 2 || !lower(&t.raw) || known(&t.raw) { continue; }
        // 括弧・かぎ括弧・引用符で挟まれた英字の並び (「crista」・[cristae]) は、ことさらに打った英字の語とみて直さない
        let bytes = typed.as_bytes();
        let run_lo = (0..starts[k]).rev().take_while(|&j| bytes[j].is_ascii_alphabetic()).last().unwrap_or(starts[k]);
        let run_hi = (starts[k]..bytes.len()).find(|&j| !bytes[j].is_ascii_alphabetic()).unwrap_or(bytes.len());
        let quoted = |open: &str, close: &str| typed[..run_lo].ends_with(open) && typed[run_hi..].starts_with(close);
        if [("「", "」"), ("『", "』"), ("[", "]"), ("(", ")"), ("（", "）"), ("\"", "\""), ("'", "'")].iter().any(|(o, c)| quoted(o, c)) { continue; }
        // 区切り直すのは、この区切りと、すぐ前後のローマ字だけ (行の全体を何十回も区切り直すと長い文で遅い)
        let (lo, hi) = english_repair_range(tokens, k);
        let window = &typed[starts[lo]..starts[hi]];
        let base = segment_finishing(window);
        let (before, kept) = (unknown(&base), english(&base));
        let offset = starts[k] - starts[lo];
        let raw = t.raw.as_bytes();
        let (mut fewest, mut group) = (before, vec![]);
        for p in 1..=raw.len() {
            // 子音のすぐ後ろで、次が子音か区切りの終わり (母音の前には足さない)
            if is_vowel(raw[p - 1]) || (p < raw.len() && is_vowel(raw[p])) { continue; }
            for v in ['a', 'i', 'u', 'e', 'o'] {
                tries += 1;
                if tries > 120 { break 'tokens; }
                if started.elapsed() > limit { return None; }
                let mut candidate = window.to_string();
                candidate.insert(offset + p, v);
                let after = segment_finishing(&candidate);
                let left = unknown(&after);
                let mut now = english(&after);
                if left + t.raw.len() > before || left > fewest || kept.iter().any(|w| match now.iter().position(|x| x == w) { Some(i) => { now.remove(i); false } None => true }) { continue; }
                if left < fewest { (fewest, group) = (left, vec![]); }
                group.push((starts[k] + p, v));
            }
        }
        if !group.is_empty() { groups.push(group); }
    }
    Some(groups)
}

/// 2026-10-30: 母音を 1 つ多く打った所の候補 (motsuu = もつう の 2 つめの u)。打ち終えたときの区切りで、母音 1 字だけのローマ字の音のうち、
/// すぐ前がローマ字の音で母音で終わるもの (英字の語の中・直後と、並びの頭は除く)。打った列の中の位置 (バイト。その母音)。
/// どれを抜くか (抜かないか) は変換サーバーの採点で決める (composition.rs の repair_typos)
pub fn excess_vowel_spots(tokens: &[Token]) -> Vec<usize> {
    let mut out = vec![];
    let mut at = 0;
    for (k, token) in tokens.iter().enumerate() {
        let vowel = token.kind == TokenKind::Romaji && token.raw.len() == 1 && is_vowel(token.raw.as_bytes()[0]);
        let after_kana = k > 0 && tokens[k - 1].kind == TokenKind::Romaji
            && tokens[k - 1].raw.bytes().all(|b| b.is_ascii_lowercase()) && tokens[k - 1].raw.bytes().last().is_some_and(is_vowel);
        if vowel && after_kana {
            out.push(at);
        }
        at += token.raw.len();
    }
    out
}

#[cfg(test)]
thread_local! {
    pub(crate) static TYPO_REPAIR_FOR_TESTS: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
}

/// 2026-10-28: 母音の抜けを直すか (設定 input.typo_repair、試験中・初期値オフ)
pub fn typo_repair_enabled() -> bool {
    #[cfg(test)]
    if TYPO_REPAIR_FOR_TESTS.get() { return true; }
    static ENABLED: OnceLock<bool> = OnceLock::new();
    *ENABLED.get_or_init(|| !crate::engine::fixed_test_setting("english") && shared::AppConfig::read_or_default().input.typo_repair)
}

/// 2026-10-28: 直した所の綴り (補った母音の前の子音と、その前後 2 字ずつ。souiuktodesu の k なら iukto)。
/// Shift+BackSpace で打ったとおりに戻したら、この綴りは次から直さない (ATOK の「区切り直して変換すると学習して次から直さない」と同じ考え)。
/// at は vowel_repairs の位置 (子音の直後)
pub fn typo_repair_key(typed: &str, at: usize) -> String {
    let (start, end) = (at.saturating_sub(3), (at + 2).min(typed.len()));
    typed.get(start..end).unwrap_or(typed).to_ascii_lowercase()
}

/// 直さない綴りの置き場 (%APPDATA%\HaniWord\typo_repair_ng.txt に 1 行 1 つ。打った文章は残さず、綴りだけ)
fn typo_repair_ng_path() -> Option<std::path::PathBuf> {
    if cfg!(test) { return None; }
    Some(data_dir()?.join("typo_repair_ng.txt"))
}

pub fn typo_repair_declined(key: &str) -> bool {
    typo_repair_ng_path().and_then(|p| std::fs::read_to_string(p).ok()).is_some_and(|text| text.lines().any(|l| l.trim() == key))
}

/// Shift+BackSpace で戻した直しの綴りを覚える (同じ綴りは 1 回だけ。5,000 行を超えたら古い半分を捨てる)
pub fn decline_typo_repair(keys: &[String]) {
    let Some(path) = typo_repair_ng_path() else { return };
    let text = std::fs::read_to_string(&path).unwrap_or_default();
    let mut lines: Vec<&str> = text.lines().map(str::trim).filter(|l| !l.is_empty()).collect();
    for key in keys {
        if !key.is_empty() && key.bytes().all(|b| b.is_ascii_lowercase()) && !lines.contains(&key.as_str()) { lines.push(key); }
    }
    if lines.len() > 5_000 { lines.drain(..lines.len() - 2_500); }
    if let Some(dir) = path.parent() { let _ = std::fs::create_dir_all(dir); }
    let _ = std::fs::write(&path, lines.join("\n") + "\n");
}

/// 2026-10-28: 子音の超過 (matttya の ttt = 抹茶)。母音か ん の後ろの同じ子音の 3 つ重ねで、後ろが母音・y・h のとき、
/// 1 つ多い子音の位置 (バイト) を返す。区切り (segment_run_raw) は 3 つ重ねを促音の打ち間違いとして読むので、英単語を取っていない
pub fn sokuon_repairs(typed: &str) -> Vec<usize> {
    let b = typed.as_bytes();
    let lower = typed.to_ascii_lowercase();
    (2..b.len().saturating_sub(2)).filter(|&i| {
        let c = b[i];
        c.is_ascii_lowercase() && !is_vowel(c) && c != b'n' && c != b'w' && b[i - 1] == c && b[i + 1] == c
            && (is_vowel(b[i - 2]) || b[i - 2] == b'n') && (is_vowel(b[i + 2]) || b[i + 2] == b'y' || b[i + 2] == b'h')
            && !english_then_sokuon(&lower, i - 1)
    }).collect()
}

/// 2026-10-29: 子音の 3 つ重ねのうち、英単語 + 促音 (chat + って・git + った・shop + っぽい) の形。1 つめの子音 (first) で終わる表の英単語があり、
/// 3 つめの子音のあとが、英単語の後ろによく来る って・った・っと・っぽ のとき。打ち間違い (matttya = 抹茶) とみないで、英単語の読めない字のしるしとして残す
/// (chattteiu が ちゃっってい・7909d52 では ちゃって になっていた)
fn english_then_sokuon(lower: &str, first: usize) -> bool {
    let b = lower.as_bytes();
    let after = (b.get(first + 2).copied(), b.get(first + 3).copied());
    let common = matches!(after, (Some(b't'), Some(b'e' | b'a' | b'o')) | (Some(b'p'), Some(b'o')));
    // 英単語は 3 字以上で、並びの頭か母音・ん の後ろから始まるもの (yattteru の at・itttann の it のような語の途中・2 字の語は数えない)
    common && (first.saturating_sub(15)..first.saturating_sub(1)).any(|k| (k == 0 || is_vowel(b[k - 1]) || b[k - 1] == b'n')
        && is_lexicon_word(&lower[k..first + 1]))
}

/// 2026-11-27: 並びの終わりまで届く 5 字以上の英単語 (lexicon で引く) が、並びの頭か音の切れ目 (母音・n のすぐ後ろ) から始まるか
/// (草の w の決まりを、window・shadow のような …ow で終わる英単語に使わないため)
fn long_word_reaches_end(lower: &str, lexicon: impl Fn(&str) -> bool) -> bool {
    let b = lower.as_bytes();
    let n = b.len();
    n >= 5 && (0..=n - 5).any(|s| (s == 0 || is_vowel(b[s - 1]) || b[s - 1] == b'n') && lexicon(&lower[s..]))
}

/// 語の表は、試験の全体で最初の 1 回だけ決まる。並べて流すとどの試験が最初になるかは決まらないので、短い一覧か共通の一覧のほかは渡さない
#[cfg(test)]
pub fn set_test_words(list: &[&str]) {
    let mut set: HashSet<String> = list.iter().map(|s| s.to_string()).collect();
    add_unit_words(&mut set);
    let mut sorted: Vec<String> = set.iter().cloned().collect();
    sorted.sort();
    let priority = set.iter().filter(|w| w.len() >= 5 && *w != "sushi").cloned().collect();
    // anki は利用者専用の語 (english_terms_personal.txt) として扱う (訓令式の規則の例外にしない)
    let personal = ["anki".to_string()].into_iter().collect();
    // ken + n + 母音 は、ん をまたぐ け・ん・い (権威) が日本語の語の頭としてよく出るので、表にあっても英語と読まない例 (n_straddles_japanese_head)
    let n_split = [("main".to_string(), "aiueo".to_string()), ("ken".to_string(), "aiueo".to_string())].into_iter().collect();
    // bot・nat と botha (短い語 + 助詞とも読める長い語) は文脈用の表にしか無い語として扱う (context_only_word)
    // guangzhou は文脈用の表、tengxun は社名の表にしか無い固有名詞、jingling は英単語として扱う (english_over_pinyin)
    let context: HashSet<String> = ["bot", "botha", "nat", "guangzhou"].into_iter().map(str::to_string).collect();
    let context_sorted = context.iter().cloned().collect();
    // ableton は社名・製品名の表にしか無い語として扱う (判定の語には入れ、語の頭の表 sorted には入れない。本物の表の読み込みと同じ)
    let brands: HashSet<String> = ["ableton", "tengxun"].into_iter().map(str::to_string).collect();
    let mut set = set;
    set.insert("jingling".to_string());
    // bask と basket は、後ろの子音を っ と読む区切り (bask + えっ) と、長いほうの語の区切りを見比べる例。fresh + tea は英単語 2 つの句の例。
    // tomorrow は、最後の 1 字の前までがかなに読める英単語の例 (resting_word)
    set.extend(["bask", "basket", "fresh", "tea", "tomorrow"].map(str::to_string));
    set.extend(brands.iter().cloned());
    // release・commit・delete・save はサ変の形のすぐ前なら英字にまとめる語として扱う (english_suru_words.txt。判定の語の表には入れない)
    let suru: HashSet<String> = ["release", "commit", "delete", "save"].into_iter().map(str::to_string).collect();
    // piece と dome は境目の語 (english_boundary_words.txt)、dome は数字の後ろで助数詞として読める語として扱う
    let (boundary, counters) = parse_boundary_words("# 見出し\npiece\ndome\t助数詞\n");
    let _ = WORDS.set(Words { set, sorted, priority, short_priority: HashSet::new(), boundary, counters, edge_priority: HashSet::new(), personal, n_split, latin: HashSet::new(), context, context_sorted, table_only: brands.clone(), brands, suru });
}

#[cfg(test)]
mod tests {
    use super::*;

    /// 2026-11-27: 草の w の決まりを外す、並びの終わりまで届く 5 字以上の英単語。頭は並びの頭か音の切れ目 (母音・n のすぐ後ろ)
    /// 2026-12-23: 手が止まったときに見せた英語の句は、続きを打っても語ごとの英字のまま。消したら語ごとに外れ、最後の語の続きを打てばその語に読み直す
    #[test]
    fn a_shown_phrase_keeps_its_words_while_typing_on() {
        set_test_words(&["google", "test", "hello", "windows", "home", "game", "sushi", "python", "ken", "anki", "shop", "check", "think", "github", "youtube", "type", "main", "push", "chat", "two", "able", "tests", "login"]);
        let _phrases = set_test_phrases(&["mossy crab", "turbo log", "turbo login"]);
        let text = |tokens: &[Token]| tokens.iter().map(|t| if t.kind == TokenKind::English { format!("[{}]", t.raw) } else { t.raw.clone() }).collect::<Vec<_>>().join("|");
        assert!(!text(&segment("mossycrab")).contains("[mossy]|[crab]"));
        let shown = shown_phrase("mossycrab").unwrap();
        for (raw, expected) in [("mossycrab", "[mossy]|[crab]"), ("mossycrabw", "[mossy]|[crab]|w"), ("mossycrabwo", "[mossy]|[crab]|wo"),
                                ("mossycrabwomi", "[mossy]|[crab]|wo|mi")] {
            assert_eq!(text(&segment_shown(raw, Some(&shown))), expected, "{raw}");
            assert_eq!(segment_shown_with_products(raw, Some(&shown)), (segment_shown(raw, Some(&shown)), vec![]), "{raw}");
        }
        assert!(text(&segment_shown("mossycra", Some(&shown))).starts_with("[mossy]|"));
        // 句の頭より短くなった・別の列なら、ふつうの区切り
        for raw in ["mos", "negima", ""] { assert_eq!(segment_shown(raw, Some(&shown)), segment(raw), "{raw}"); }
        assert_eq!(segment_shown("mossycrab", None), segment("mossycrab"));
        // 句の終わりがかなの頭だったとき (check + not → check のて)、続きを打って読めたら、ふつうの区切りに戻す
        let _phrases = set_test_phrases(&["mossy crab", "turbo log", "turbo login", "check not"]);
        let shown = shown_phrase("checknot").unwrap();
        assert_eq!(text(&segment_shown("checknot", Some(&shown))), "[check]|[not]");
        assert_eq!(segment_shown("checknote", Some(&shown)), segment("checknote"));
        assert_eq!(text(&segment("checknote")), "[check]|no|te");
        let shown = shown_phrase("turbolog").unwrap();
        assert_eq!(text(&segment_shown("turbologin", Some(&shown))), "[turbo]|[login]");
        assert_eq!(shown_phrase("numanonegima"), None);
        // Backspace で空白なしに戻した句は、空白を入れないが、語は英字のまま
        let _phrases = set_test_phrases(&["mossy crab"]);
        assert_eq!(segment_finishing_with_spaces("mossycrab").1, vec![5]);
        decline_phrase("mossycrab");
        let (tokens, spaces) = segment_finishing_with_spaces("mossycrab");
        assert_eq!((text(&tokens).as_str(), spaces), ("[mossy]|[crab]", vec![]));
        assert!(has_finishing_phrase("mossycrab") && shown_phrase("mossycrab").is_some());
        DECLINED_PHRASES.with(|d| d.borrow_mut().clear());
    }

    /// 2026-12-30: 手が止まったときに英字で見せる 1 語の決まり
    #[test]
    fn a_resting_word_needs_length_and_a_sign() {
        let score = |w: &str| match w { "super" | "basic" => Some(9500), "mixer" => Some(10500), "folder" => Some(10900), "toaster" => Some(11900), "bazaars" => Some(12100), _ => None };
        let listed = |w: &str| ["document", "gamepad"].contains(&w);
        let heads = |k: &str| if k == "ねぎま" { 50 } else { 0 };
        let signs = |word: &str, whole: bool| resting_word_signs(word, whole, score, listed, heads);
        // ① 5 字は入力がその 1 語だけのとき。字数ごとの線
        assert_eq!(signs("super", true), [true, false, false]);
        assert_eq!(signs("super", false), [false, false, false]);
        assert_eq!(signs("mixer", true), [false, false, false]);
        for whole in [true, false] { assert!(signs("folder", whole)[0] && signs("toaster", whole)[0] && !signs("bazaars", whole)[0], "{whole}"); }
        // ② 8 字以上で表の語 (7 字の語は表にあっても当てない)
        assert_eq!(signs("document", false), [false, true, false]);
        assert_eq!(signs("gamepad", false), [false, false, false]);
        // ③ 7 字以上で入力がその 1 語だけ、読みの頭の 3 音が日本語の語の頭に無い
        assert_eq!(signs("zunubench", true), [false, false, true]);
        assert_eq!(signs("zunubench", false), [false, false, false]);
        assert_eq!(signs("negimat", true), [false, false, false]);
        assert_eq!(signs("zunubt", true), [false, false, false]);
    }

    /// 2026-12-30: 時計を仕掛ける形: 終わりの小文字の並びが 6 字以上 (入力の全体なら 5 字以上) で、母音で終わらない
    #[test]
    fn a_resting_word_is_looked_for_only_after_a_long_unfinished_run() {
        for raw in ["super", "document", "numanosuper", "2024document", "Bigdocument"] { assert!(may_rest_as_word(raw), "{raw}"); }
        for raw in ["", "supe", "2super", "Msuper", "numanonegima", "documenta", "DOCUMENT", "document2", "document-"] { assert!(!may_rest_as_word(raw), "{raw}"); }
    }

    /// 2026-12-30: 母音で終わらない英単語は、手が止まったら打ち終えの区切りと同じ英字で見せる。日本語を音の途中まで打ったところは、かなのまま。
    /// 続きを打ってかなに読めたら、ふつうの区切りに戻る
    #[test]
    fn a_word_at_the_end_is_shown_in_letters_when_typing_rests() {
        set_test_words(&["google", "test", "hello", "windows", "home", "game", "sushi", "python", "ken", "anki", "shop", "check", "think", "github", "youtube", "type", "main", "push", "chat", "two", "able", "tests", "login"]);
        let text = |tokens: &[Token]| tokens.iter().map(|t| if t.kind == TokenKind::English { format!("[{}]", t.raw) } else { t.raw.clone() }).collect::<Vec<_>>().join("|");
        for (raw, expected) in [("tomorrow", "[tomorrow]"), ("numanotomorrow", "nu|ma|no|[tomorrow]")] {
            assert!(!text(&segment(raw)).contains('['), "{raw}");
            assert_eq!(text(&segment_finishing(raw)), expected, "{raw}");
            assert_eq!(text(&segment_shown(raw, shown_phrase(raw).as_ref())), expected, "{raw}");
            assert!(may_have_phrase(raw), "{raw}");
        }
        let shown = shown_phrase("tomorrow").unwrap();
        for raw in ["tomorrown", "tomorrowno"] { assert_eq!(text(&segment_shown(raw, Some(&shown))), format!("[tomorrow]|{}", &raw[8..]), "{raw}"); }
        for raw in ["tomorro", "tomo", "tomorrowo", "tomorrowoo"] { assert_eq!(segment_shown(raw, Some(&shown)), segment(raw), "{raw}"); }
        for raw in ["tomorrow", "tomorrown", "tomorrowno", "tomorrowo", "tomorro"] {
            assert_eq!(word_hides_reading(raw, Some(&shown)), segment_shown(raw, Some(&shown)) != segment(raw), "{raw}");
        }
        assert!(word_hides_reading("tomorrow", Some(&shown)) && !word_hides_reading("tomorrow", None));
        assert!(!text(&segment("tomorrowo")).contains('['));
        for raw in ["numanonegimas", "negimatabet", "sushiwotabet", "tabemas"] { assert_eq!(shown_phrase(raw), None, "{raw}"); }
        // d で止まって英字に見えたあと hi を打ったら、でぃ と読めるので、かなに戻す。読めない並びなら、見せた英字のまま
        let shown = |single| ShownPhrase { tokens: vec![Token { raw: "numanod".to_string(), kind: TokenKind::English }], over_reading: false, single };
        assert_eq!(text(&segment("numanodhi")), "nu|ma|no|d|hi");
        assert_eq!(segment_shown("numanodhi", Some(&shown(true))), segment("numanodhi"));
        assert_eq!(text(&segment_shown("numanodhi", Some(&shown(false)))), "[numanod]|hi");
        assert_eq!(text(&segment_shown("numanodba", Some(&shown(true)))), "[numanod]|ba");
    }

    /// 2026-12-25: ' の入る語 (can't) があっても、その後ろまで英語の句として分ける。' の入る語が表に無ければ、今までどおり ' で切った並びごとに見る
    #[test]
    fn an_apostrophe_after_n_separates_it_from_a_vowel_or_y_or_n() {
        let read = |parts: &[(&str, TokenKind)]| {
            let tokens: Vec<Token> = parts.iter().map(|(raw, kind)| Token { raw: raw.to_string(), kind: kind.clone() }).collect();
            let (runs, separated) = kana_runs(&tokens);
            assert_eq!(runs.iter().map(|(text, _)| text.len()).sum::<usize>(), parts.iter().map(|(raw, _)| raw.len()).sum::<usize>(), "{parts:?}");
            assert_eq!(separated, !n_separators(&super::runs(&tokens)).is_empty(), "{parts:?}");
            let kana: String = runs.iter().map(|(text, kind)| if *kind == TokenKind::English { format!("[{text}]") }
                else { crate::engine::romaji_style::simulate(text).iter().map(|unit| unit.kana.as_str()).collect() }).collect();
            (kana, separated)
        };
        use TokenKind::{English, Romaji};
        for (typed, kana, separated) in [
            ("numan'ano", "ぬまんあの", true), ("negin'yanonuma", "ねぎんやのぬま", true), ("numan'no", "ぬまんの", true), ("n'ya", "んや", true),
            // nn で打った ん のあと、続きが子音か無いとき、引用符で囲んだ読みは、' を残す
            ("numann'ano", "ぬまん'あの", false), ("numan'", "ぬまん'", false), ("numan'ga", "ぬまん'が", false),
            ("'numan'ano", "'ぬまん'あの", false), ("numan'ga'numan'ano", "ぬまん'が'ぬまんあの", true), ("numan'ano'numan'ano", "ぬまんあの'ぬまん'あの", true),
        ] { assert_eq!(read(&[(typed, Romaji)]), (kana.to_string(), separated), "{typed}"); }
        // 英字の語と、中国語・韓国語の範囲の ' は、そのまま。前の並びの閉じていない ' は、次の並びでも数える
        assert_eq!(read(&[("can't", English), ("numan'ano", Romaji)]), ("[can't]ぬまんあの".into(), true));
        assert_eq!(read(&[("ho", Romaji), ("n'a", English)]), ("ほ[n'a]".into(), false));
        assert_eq!(read(&[("'", Romaji), ("mossy", English), ("numan'ano", Romaji)]), ("'[mossy]ぬまん'あの".into(), false));
    }

    #[test]
    fn a_phrase_goes_on_after_a_word_with_an_apostrophe() {
        set_test_words(&["google", "test", "hello", "windows", "home", "game", "sushi", "python", "ken", "anki", "shop", "check", "think", "github", "youtube", "type", "main", "push", "chat", "two", "able", "tests", "login"]);
        let text = |tokens: &[Token]| tokens.iter().map(|t| if t.kind == TokenKind::English { format!("[{}]", t.raw) } else { t.raw.clone() }).collect::<Vec<_>>().join("|");
        let _phrases = set_test_phrases(&["mossy crab can't check", "let's mossy"]);
        let (tokens, spaces) = segment_finishing_with_spaces("mossycrabcan'tcheck");
        assert_eq!((text(&tokens).as_str(), spaces), ("[mossy]|[crab]|[can't]|[check]", vec![5, 9, 14]));
        assert_eq!(segment_finishing_with_spaces("let'smossycrab").1, vec![5, 10]);
        assert!(may_have_phrase("can'tlog") && !may_have_phrase("n'ya"));
        // 続きを打つ前に見せた句も同じ
        let shown = shown_phrase("mossycrabcan'tcheck").unwrap();
        assert_eq!(text(&segment_shown("mossycrabcan'tcheckn", Some(&shown))), "[mossy]|[crab]|[can't]|[check]|n");
        // ' の入る語が表に無い・日本語の n' は今までどおり
        assert_eq!(segment_finishing_with_spaces("mossycrab'zu").1, vec![5]);
        for raw in ["negin'yanonuma", "numan'ano", "mossycrab'"] { assert_eq!(text(&segment_finishing(raw)).replace(['[', ']', '|'], ""), raw); }
        assert_eq!(segment_finishing_with_spaces("negin'yanonuma").1, Vec::<usize>::new());
        // Backspace で戻した並びは、' も入れて覚える
        assert_eq!(phrase_runs("mossycrabcan'tcheck,numa", &[5, 9, 14]), vec!["mossycrabcan'tcheck".to_string()]);
        assert_eq!(phrase_runs("mossycrab'", &[5]), vec!["mossycrab".to_string()]);
        for run in phrase_runs("mossycrab'zu", &[5]) { decline_phrase(&run); }
        decline_phrase("mossycrabcan'tcheck");
        for raw in ["mossycrabcan'tcheck", "mossycrab'zu"] {
            assert!(segment_finishing_with_spaces(raw).1.is_empty() && has_finishing_phrase(raw), "{raw}");
        }
        DECLINED_PHRASES.with(|d| d.borrow_mut().clear());
    }

    /// 2026-12-25: ' を省いた形は、' 入りの語から決まりだけで作る。別の語になる綴り・めったに出ない語・' が 2 つの語は入らない
    #[test]
    fn words_without_their_apostrophe_come_from_the_table_unless_they_are_other_words() {
        let list = [("don't", 6107), ("can't", 6200), ("cant", 12000), ("i'll", 6500), ("numa's", 9900), ("num'as", 9800), ("mossy's", 10001), ("o'numa's", 8000), ("numa", 5000), ("caf\u{e9}'s", 9000)];
        let bare = bare_words(list.len(), &|id| list[id].1, &|id| list[id].0.to_string(), &|w: &str| ["cant", "ill", "numa"].contains(&w));
        let mut bare: Vec<(String, usize)> = bare.into_iter().collect();
        bare.sort();
        assert_eq!(bare, vec![("dont".to_string(), 0), ("numas".to_string(), 5)]);
    }

    /// 2026-12-24: かなと英単語の混ざりとしても読める列を、日本語より安いので英語の句と見せたあとは、続きを打ってもその語のまま
    /// (打つたびに、かなと行き来しない)
    #[test]
    fn a_phrase_shown_over_a_readable_run_stays_while_typing_on() {
        use super::super::embedded;
        struct Flat;
        impl Drop for Flat { fn drop(&mut self) { embedded::set_flat_kana_for_tests(false); } }
        set_test_words(&["google", "test", "hello", "windows", "home", "game", "sushi", "python", "ken", "anki", "shop", "check", "think", "github", "youtube", "type", "main", "push", "chat", "two", "able", "tests", "login"]);
        let text = |tokens: &[Token]| tokens.iter().map(|t| if t.kind == TokenKind::English { format!("[{}]", t.raw) } else { t.raw.clone() }).collect::<Vec<_>>().join("|");
        let _phrases = set_test_phrases(&["numa no github"]);
        assert_eq!(text(&segment_finishing("numanogithub")), "nu|ma|no|[github]");
        assert_eq!(shown_phrase("numanogithub"), None);
        let _flat = Flat;
        embedded::set_flat_kana_for_tests(true);
        assert_eq!(segment_finishing_with_spaces("numanogithub").1, vec![4, 6]);
        let shown = shown_phrase("numanogithub").unwrap();
        for (raw, expected) in [("numanogithub", "[numa]|[no]|[github]"), ("numanogithubw", "[numa]|[no]|[github]|w"), ("numanogithubwo", "[numa]|[no]|[github]|wo")] {
            assert_eq!(text(&segment_shown(raw, Some(&shown))), expected, "{raw}");
        }
    }

    /// 2026-12-23: ふつうの区切りで全部がかなとして読める所は、手が止まったとき・Enter では英語の句にしない (Space は今までどおり分ける)
    #[test]
    fn text_that_reads_as_kana_is_not_a_phrase_until_space() {
        set_test_words(&["google", "test", "hello", "windows", "home", "game", "sushi", "python", "ken", "anki", "shop", "check", "think", "github", "youtube", "type", "main", "push", "chat", "two", "able", "tests", "login"]);
        assert!(reads_as_kana("numanotawas", 6, 11) && reads_as_kana("tawas", 0, 5));
        assert!(!reads_as_kana("mossycrab", 0, 9) && !reads_as_kana("numanomossycrab", 6, 15));
        // 打ちかけの子音は、打った列の終わりにあるものだけ
        assert!(!reads_as_kana("tawasdewa", 0, 5));
        let _phrases = set_test_phrases(&["mossy crab", "numa no min", "nega mis"]);
        for raw in ["numanomin", "negamis", "numanonegamis"] {
            assert!(reads_as_kana(raw, 0, raw.len()), "{raw}");
            assert_eq!(shown_phrase(raw), None, "{raw}");
            assert!(!kana_first(|| has_finishing_phrase(raw)), "{raw}");
        }
        assert_eq!(segment_finishing_with_spaces("negamis").1, vec![4]);
        assert_eq!(kana_first(|| segment_finishing_with_spaces("mossycrab")).1, vec![5]);
        assert_eq!(kana_first(|| segment_finishing_with_spaces("numanomossycrabwo")).1, vec![11]);
        assert!(shown_phrase("numanomossycrabwo").is_some());
    }

    #[test]
    fn long_words_ending_in_w_are_not_grass() {
        let lexicon = |w: &str| ["window", "shadow", "tomorrow", "new"].contains(&w);
        assert!(long_word_reaches_end("window", lexicon));
        assert!(long_word_reaches_end("kinouwindow", lexicon));
        assert!(long_word_reaches_end("sonoshadow", lexicon));
        // 子音のすぐ後ろからは始めない・4 字以下の語 (new) は数えない・表に無い並び (ですよねw・だけどw) はそのまま
        assert!(!long_word_reaches_end("xwindow", lexicon));
        assert!(!long_word_reaches_end("sounanew", lexicon));
        assert!(!long_word_reaches_end("desuyonew", lexicon));
        assert!(!long_word_reaches_end("dakedow", lexicon));
    }

    /// 2026-11-27: 配る版の表で、…ow で終わる英単語は打ち終えても英字のまま (表を読み込めたときだけ。ふつうの試験の表には無い)
    #[test]
    fn readable_words_ending_in_w_stay_english_with_the_release_tables() {
        if !is_lexicon_word("window") || !is_lexicon_word("shadow") {
            return;
        }
        let show = |raw: &str| segment_finishing(raw).iter().map(|t| match t.kind {
            TokenKind::English => format!("[{}]", t.raw),
            TokenKind::Romaji => t.raw.clone(),
        }).collect::<Vec<_>>().join("|");
        assert_eq!(show("window"), "[window]");
        assert_eq!(show("shadow"), "[shadow]");
        assert!(show("kinounowindow").ends_with("[window]"), "{}", show("kinounowindow"));
        // 草の w はそのまま
        assert_eq!(show("desuyonew"), "de|su|yo|ne|[w]");
        assert_eq!(show("dakedow"), "da|ke|do|[w]");
    }

    /// 2026-11-27: 2〜3 字の略語 (os・ux・eq) は、読めない字を残すより英字に。表記は日本語にすき間なくつながるときだけ大文字。
    /// 母音の前 (osaka)・促音 (ippon・itta)・ふつうのかな (okane) は今までどおり
    #[test]
    fn short_abbreviations_before_japanese_become_latin() {
        set_test_words(&["google", "test", "hello", "windows", "home", "game", "sushi", "python", "ken", "anki", "shop", "check", "think", "github", "youtube", "type", "main", "push", "chat", "two", "able", "tests", "login"]);
        let show = |raw: &str| segment_finishing(raw).iter().map(|t| match t.kind {
            TokenKind::English => format!("[{}]", t.raw),
            TokenKind::Romaji => t.raw.clone(),
        }).collect::<Vec<_>>().join("|");
        assert_eq!(show("osgawade"), "[os]|ga|wa|de");
        assert_eq!(show("uxtosite"), "[ux]|to|si|te");
        assert!(show("eqgatyotto").starts_with("[eq]|ga"), "{}", show("eqgatyotto"));
        assert!(show("kyouhaosnokousin").contains("[os]|no"), "{}", show("kyouhaosnokousin"));
        for japanese in ["osaka", "okane", "ippon", "itta"] {
            assert!(!show(japanese).contains("[os]") && !show(japanese).contains("[ip]"), "{japanese}: {}", show(japanese));
        }
        assert_eq!(japanese_context_case("os"), Some("OS"));
        assert_eq!(canonical_case("os"), None, "short abbreviations are capitalized only next to Japanese");
    }

    /// 2026-11-28: か・く・こ・せ・し を c で打つ人の文 (訓令式の判定)。c で打った音 + 促音の重ね (cat + te = かって) を、
    /// c + 母音で始まる略語 (試験で足した cat) にしない。c で始まらない略語 (試験で足した dtb) は今までどおり英字に
    #[test]
    fn short_abbreviations_skip_c_row_syllables() {
        set_test_words(&["google", "test", "hello", "windows", "home", "game", "sushi", "python", "ken", "anki", "shop", "check", "think", "github", "youtube", "type", "main", "push", "chat", "two", "able", "tests", "login"]);
        TEST_SHORT_ABBREVIATIONS.with(|list| *list.borrow_mut() = vec!["cat", "dtb"]);
        let show = |tokens: &[Token]| tokens.iter().map(|t| match t.kind {
            TokenKind::English => format!("[{}]", t.raw),
            TokenKind::Romaji => t.raw.clone(),
        }).collect::<Vec<_>>().join("|");
        let kunrei = |raw: &str| {
            FINISHING.set(true);
            let tokens = segment_with(raw, Style { kunrei_nn: true, adaptive: None });
            FINISHING.set(false);
            show(&tokens)
        };
        for raw in ["honnwocattekita", "cattekita", "kinoucattanoha"] {
            assert!(!kunrei(raw).contains("[cat]"), "{raw}: {}", kunrei(raw));
            assert!(!show(&segment_finishing(raw)).contains("[cat]"), "{raw}: {}", show(&segment_finishing(raw)));
        }
        assert!(show(&segment_finishing("dtbgaowatta")).starts_with("[dtb]|ga"), "{}", show(&segment_finishing("dtbgaowatta")));
        TEST_SHORT_ABBREVIATIONS.with(|list| list.borrow_mut().clear());
    }

    /// 2026-12-11 (a/kanasplit): かなの語の終わりの母音 (そう の う) のすぐ後ろの略語 (試験で足した dtb・tps) は、「前が 1 字だけの母音」とみなさずに英字にする。
    /// 略語の終わりの字と助詞で 1 音になる所 (s + ha = しゃ) も、助詞のあとに読めるかなが 2 音以上あれば略語で切る (かなのすぐ後ろでも、並びの頭でも)
    #[test]
    fn short_abbreviations_after_a_kana_word_ending_in_a_vowel() {
        set_test_words(&["google", "test", "hello", "windows", "home", "game", "sushi", "python", "ken", "anki", "shop", "check", "think", "github", "youtube", "type", "main", "push", "chat", "two", "able", "tests", "login"]);
        TEST_SHORT_ABBREVIATIONS.with(|list| *list.borrow_mut() = vec!["dtb", "tps", "ps"]);
        let show = |raw: &str| segment_finishing(raw).iter().map(|t| match t.kind {
            TokenKind::English => format!("[{}]", t.raw),
            TokenKind::Romaji => t.raw.clone(),
        }).collect::<Vec<_>>().join("|");
        assert!(show("hisoudtbganukeru").contains("[dtb]|ga"), "{}", show("hisoudtbganukeru"));
        // 2 字の英単語 (up) が そう の う を巻き込む形より、略語 (ps) + 助詞 を選ぶ
        assert!(show("hisoupsganukeru").contains("u|[ps]|ga"), "{}", show("hisoupsganukeru"));
        assert!(show("kosoutpshahiroi").contains("[tps]|ha"), "{}", show("kosoutpshahiroi"));
        assert!(show("tpshanagai").starts_with("[tps]|ha"), "{}", show("tpshanagai"));
        TEST_SHORT_ABBREVIATIONS.with(|list| list.borrow_mut().clear());
    }

    /// 2026-12-13 (a/endanchor): かなの語 + 略語 + 助詞 で並びが終わるときも、かなの音を巻き込んだ表の英単語 (ma + c の mac) で割らない
    /// (前は助詞のあとに読めるかなが 2 音以上続くときだけ錨にしていたので、助詞で手が止まると ku + mac + pu + wo になった)
    #[test]
    fn swallowing_word_loses_to_an_abbreviation_before_a_final_particle() {
        set_test_words(&["google", "test", "hello", "windows", "home", "game", "sushi", "python", "ken", "anki", "shop", "check", "think", "github", "youtube", "type", "main", "push", "chat", "two", "able", "tests", "login"]);
        TEST_SHORT_ABBREVIATIONS.with(|list| *list.borrow_mut() = vec!["cpu"]);
        let show = |raw: &str| segment_finishing(raw).iter().map(|t| match t.kind {
            TokenKind::English => format!("[{}]", t.raw),
            TokenKind::Romaji => t.raw.clone(),
        }).collect::<Vec<_>>().join("|");
        // 助詞で終わる (手が止まった・Space を押した所)
        assert!(show("kumacpuwo").ends_with("[cpu]|wo"), "{}", show("kumacpuwo"));
        assert!(show("kumacpuga").ends_with("[cpu]|ga"), "{}", show("kumacpuga"));
        // 助詞のあとにかなが続く形は前から同じ (錨あり)
        assert!(show("kumacpunisasaru").contains("[cpu]|ni"), "{}", show("kumacpunisasaru"));
        // 助詞が無く並びが終わる所は前から略語 (入力の終わりの略語。この直しの錨は使わない)
        assert!(show("kumacpu").ends_with("[cpu]"), "{}", show("kumacpu"));
        TEST_SHORT_ABBREVIATIONS.with(|list| list.borrow_mut().clear());
    }

    /// 2026-12-11 (a/kanasplit): かなの語の途中から始まり、読める音を巻き込んで読めない 1 字で終わる形 (yo + soup + df…) の見分け
    #[test]
    fn kana_swallowing_word_shape() {
        set_test_words(&["google", "test", "hello", "windows", "home", "game", "sushi", "python", "ken", "anki", "shop", "check", "think", "github", "youtube", "type", "main", "push", "chat", "two", "able", "tests", "login"]);
        // 助詞でない 子音 + 母音 の音のすぐ後ろ・ん (n・nn) のすぐ後ろから始まる
        assert!(kana_swallowing_word("yosoupdfwo", 2, 6));
        assert!(kana_swallowing_word("kansoupdf", 3, 7));
        assert!(kana_swallowing_word("minnsoupdf", 4, 8));
        assert!(kana_swallowing_word("yoseepdf", 2, 6));
        assert!(kana_swallowing_word("hisoupsga", 4, 6));
        // 前が助詞 (の) なら切れ目なので除く。並びの頭からの語も除く
        assert!(!kana_swallowing_word("nosoupdfwo", 2, 6));
        assert!(!kana_swallowing_word("soupdf", 0, 4));
        // 終わりの字から音が始まる (k + a)・っ (p + p) なら読めない字ではない
        assert!(!kana_swallowing_word("yosoukawo", 2, 6));
        assert!(!kana_swallowing_word("yosouppu", 2, 6));
        // かなの語の終わりの母音。母音の前の音が助詞 (は) なら除く、母音 + 略語 が表の語 (anki) なら除く
        assert!(vowel_ends_kana_word("hisoudtb", 5, 8));
        assert!(!vowel_ends_kana_word("kimihaimsga", 7, 9));
        assert!(!vowel_ends_kana_word("suanki", 3, 6));
    }

    /// 2026-12-12 (u1212 の型): 読める英単語 + 読めない英単語 を、並びの途中の助詞 (de・made) のすぐ後ろでも 1 語に。
    /// 助詞でない かな のすぐ後ろ・読める側がよく使う読み (sore)・後ろが名前・母音 1 字 (一) は今のまま
    #[test]
    fn readable_english_word_after_a_particle_joins_the_following_word() {
        let t = |raw: &str, kind| Token { raw: raw.into(), kind };
        let r = |raw: &str| t(raw, TokenKind::Romaji);
        let e = |raw: &str| t(raw, TokenKind::English);
        let shown = |v: Vec<Token>| v.iter().map(|x| if x.kind == TokenKind::English { format!("[{}]", x.raw) } else { x.raw.clone() }).collect::<String>();
        let lexicon = |w: &str| ["wallet", "base", "class", "python", "sore", "shop"].contains(&w);
        let name = |w: &str| w == "python";
        let common = |w: &str| w == "sore";
        let join = |run: &str, tokens: Vec<Token>| shown(join_after_particle_into_english_with(run, tokens, lexicon, name, common));
        assert_eq!(join("pythondebaseclassni", vec![e("python"), r("de"), r("ba"), r("se"), e("class"), r("ni")]), "[python]de[baseclass]ni");
        // 助詞のすぐ前が かな の語なら今のまま (日本語の文の中の 2 語)
        assert_eq!(join("yamamadebaseclassni", vec![r("ya"), r("ma"), r("ma"), r("de"), r("ba"), r("se"), e("class"), r("ni")]), "yamamadebase[class]ni");
        // っ で始まる助詞 (って) のすぐ後ろも
        assert_eq!(join("pythonttebaseclassni", vec![e("python"), r("t"), r("te"), r("ba"), r("se"), e("class"), r("ni")]), "[python]tte[baseclass]ni");
        assert_eq!(join("kinoubaseclassni", vec![r("ki"), r("no"), r("u"), r("ba"), r("se"), e("class"), r("ni")]), "kinoubase[class]ni");
        assert_eq!(join("walletdesoreshopni", vec![e("wallet"), r("de"), r("so"), r("re"), e("shop"), r("ni")]), "[wallet]desore[shop]ni");
        assert_eq!(join("yamadebasepythonni", vec![r("ya"), r("ma"), r("de"), r("ba"), r("se"), e("python"), r("ni")]), "yamadebase[python]ni");
        assert_eq!(join("yamadeewalletni", vec![r("ya"), r("ma"), r("de"), r("e"), e("wallet"), r("ni")]), "yamadee[wallet]ni");
        // 並びの頭は join_head_into_english_with の受け持ち
        assert_eq!(join("baseclassni", vec![r("ba"), r("se"), e("class"), r("ni")]), "base[class]ni");
    }

    /// 2026-12-12 (案 C の段 2): 表に無い語の決まりは、錨の表の助詞 (ほど・くらい) を越えて英字の語を伸ばさない
    #[test]
    fn unknown_words_stop_before_particle_anchors() {
        set_test_words(&["google", "test", "hello", "windows", "home", "game", "sushi", "python", "ken", "anki", "shop", "check", "think", "github", "youtube", "type", "main", "push", "chat", "two", "able", "tests", "login"]);
        let show = |raw: &str| segment_finishing(raw).iter().map(|t| match t.kind {
            TokenKind::English => format!("[{}]", t.raw),
            TokenKind::Romaji => t.raw.clone(),
        }).collect::<Vec<_>>().join("|");
        assert!(starts_with_particle_anchor("hodo") && starts_with_particle_anchor("kurai") && !starts_with_particle_anchor("ho"));
        // っ で始まる助詞は表にあるが、表に無い語の切れ目には使わない
        assert!(particle_anchor_forms().contains("tte") && !starts_with_particle_anchor("tteiru"));
        assert!(show("zqxbhodozqxbga").contains("|ho|do|"), "{}", show("zqxbhodozqxbga"));
        assert!(show("zqxbkuraizqxbwo").contains("|ku|ra|i|"), "{}", show("zqxbkuraizqxbwo"));
    }

    /// 2026-12-12 (u1212 の型 (1)): 並びの頭の、大文字の形を持つ表の語で、語だけでは読めず語の終わりの字と助詞で 1 音になる形 (chat + to = ちゃっと) +
    /// 読めるかな 2 音以上 (か表の英単語) は、助詞までの読みが日本語のよく使う語でなければ英字に。読める英単語 (game) は前のまま
    #[test]
    fn head_table_word_before_a_strong_particle() {
        set_test_words(&["google", "test", "hello", "windows", "home", "game", "sushi", "python", "ken", "anki", "shop", "check", "think", "github", "youtube", "type", "main", "push", "chat", "two", "able", "tests", "login"]);
        let local = |w: &str| local_romaji_suffixes(w, false);
        let named = |w: &str| w == "chat" || w == "game";
        let never = |_: &str| false;
        let with = |raw: &str, j: usize, common: &dyn Fn(&str) -> bool| head_word_before_particle_with(raw, raw, j, &local(raw), named, common);
        assert!(with("chattonagai", 4, &never));
        assert!(with("chattogithubdesu", 4, &never));
        // 助詞までの読みがよく使う語・名前の表に無い・読める英単語・助詞のあとが 1 音だけ は当てない
        assert!(!with("chattonagai", 4, &|w: &str| w == "chatto"));
        // 1 音になった所から始まる日本語のよく使う語 (とらぶる) があるなら当てない
        assert!(!with("chattoraburu", 4, &|w: &str| w == "toraburu"));
        assert!(!head_word_before_particle_with("chattonagai", "chattonagai", 4, &local("chattonagai"), |_: &str| false, never));
        assert!(!with("gamehaiiyo", 4, &never));
        assert!(!with("chattoi", 4, &never));
        let show = |raw: &str| segment_finishing(raw).iter().map(|t| match t.kind {
            TokenKind::English => format!("[{}]", t.raw),
            TokenKind::Romaji => t.raw.clone(),
        }).collect::<Vec<_>>().join("|");
        assert!(show("gamehaiiyo").starts_with("ga|me|ha"), "{}", show("gamehaiiyo"));
    }

    /// 2026-11-27: ハイフンの片側が読めない英単語なら、反対側の短い並びも英字に (自作の語)。読める語どうしはつながない
    #[test]
    fn hyphen_compounds_join_short_sides() {
        let tok = |raw: &str, english: bool| Token { raw: raw.into(), kind: if english { TokenKind::English } else { TokenKind::Romaji } };
        let show = |tokens: Vec<Token>| tokens.iter().map(|t| match t.kind {
            TokenKind::English => format!("[{}]", t.raw),
            TokenKind::Romaji => t.raw.clone(),
        }).collect::<Vec<_>>().join("|");
        // xd + - + [blocks]: 読めない短い側 (xd) をつなぐ
        assert_eq!(show(join_hyphen_compounds(vec![tok("x", false), tok("d", false), tok("-", false), tok("blocks", true)])), "[xd]|[-]|[blocks]");
        // [blocks] + - + pt
        assert_eq!(show(join_hyphen_compounds(vec![tok("blocks", true), tok("-", true), tok("p", false), tok("t", false)])), "[blocks]|[-]|[pt]");
        // 読める語どうし (ra + ー + me + n) はそのまま。英字の語が読める (men) ときもつながない
        assert_eq!(show(join_hyphen_compounds(vec![tok("ra", false), tok("-", false), tok("me", false), tok("n", false)])), "ra|-|me|n");
        assert_eq!(show(join_hyphen_compounds(vec![tok("ra", false), tok("-", false), tok("men", true)])), "ra|-|[men]");
        // 反対側が長い (6 字以上) ときはつながない
        assert_eq!(show(join_hyphen_compounds(vec![tok("a", false), tok("ri", false), tok("ga", false), tok("to", false), tok("-", false), tok("blocks", true)])), "a|ri|ga|to|-|[blocks]");
    }

    /// 2026-11-03 (仕事 11): 英単語のすぐ後ろの読みの頭。たげ (日本語の Wikipedia で英字の語のすぐ後ろに 2 回)・たちお (3 回) は来にくい、
    /// では・して・の・から・ばん は来やすい。打ちかけで 2 音そろわないときは来にくいとしない
    #[test]
    fn rare_kana_after_english() {
        assert_eq!(kana_morae("tagede", 0, 3), vec!["た", "げ", "で"]);
        assert_eq!(kana_morae("kyoutto", 0, 3), vec!["きょ", "う", "っ"]);
        assert_eq!(kana_morae("shinbun", 0, 3), vec!["し", "ん", "ぶ"]);
        assert_eq!(kana_morae("powerstage", 6, 3), vec!["た", "げ"]);
        assert_eq!(kana_morae("tan", 0, 3), vec!["た"]);
        // 表は組み込んだ文字のまま二分探索で引く (頭の # の行は飛ばす。無い並びは 0)
        let table = "# 見出し\n# 2 行目\nあい\t3\nかき\t12\nかきく\t5\nさ\t40\n";
        for (key, count) in [("あい", 3), ("かき", 12), ("かきく", 5), ("さ", 40), ("あ", 0), ("かく", 0), ("ん", 0), ("", 0)] {
            assert_eq!(sorted_table_count(table, key), count, "{key}");
        }
        assert_eq!(sorted_table_count("# だけ\n", "あ"), 0);
        let floors = AFTER_LATIN_FLOORS;
        for rare in ["tage", "tagede", "tation"] {
            assert!(rare_after_latin(rare, 0, floors), "{rare}");
        }
        for common in ["deha", "shite", "nosettei", "kara", "bannga", "ta", "tati"] {
            assert!(!rare_after_latin(common, 0, floors), "{common}");
        }
    }

    /// 2026-11-25: 表に無い造語 (頭が英単語) + 1 音節 + 日本語 (storm + ぺ + つかってる) は、その音節も造語に含める。
    /// 〜後に・〜氏の (英字のすぐ後ろによく来る 2 音)、語の頭としてよく出る並び (さがす・みてみる)、助詞・母音の音節、並びの終わり、
    /// ローマ字として読める英単語 (game) は替えない。作った語で、表の語ではない
    #[test]
    fn coined_words_keep_their_last_syllable() {
        let tok = |raw: &str, english: bool| Token { raw: raw.into(), kind: if english { TokenKind::English } else { TokenKind::Romaji } };
        let extend = |shape: &str| {
            let tokens: Vec<Token> = shape.split('|').map(|t| match t.strip_prefix('[').and_then(|t| t.strip_suffix(']')) {
                Some(w) => tok(w, true), None => tok(t, false) }).collect();
            let run: String = tokens.iter().map(|t| t.raw.as_str()).collect();
            extend_coined_word(&run, tokens, AFTER_LATIN_FLOORS).iter()
                .map(|t| if t.kind == TokenKind::English { format!("[{}]", t.raw) } else { t.raw.clone() }).collect::<Vec<_>>().join("|")
        };
        assert_eq!(extend("[storm]|pe|tu|ka|t|te|ru"), "[stormpe]|tu|ka|t|te|ru");
        assert_eq!(extend("[storm]|pe|tsu|ka|t|te|ru"), "[stormpe]|tsu|ka|t|te|ru");
        assert_eq!(extend("[brick]|ra|tu|ka|t|te|ru"), "[brickra]|tu|ka|t|te|ru");
        assert_eq!(extend("[Storm]|pe|tu|ka|t|te|ru"), "[Stormpe]|tu|ka|t|te|ru");
        // けつ は英字の後ろに多いが、けつか は来にくく、つかっ は語の頭としてよく出る
        assert_eq!(extend("[light]|ke|tu|ka|t|te|ru"), "[lightke]|tu|ka|t|te|ru");
        // 助詞が続く (stormpe + を + つかう)
        assert_eq!(extend("[storm]|pe|wo|tu|ka|u"), "[stormpe]|wo|tu|ka|u");
        for shape in ["[deploy]|go|ni|su|ru", "[python]|si|no|ko|to", "[google]|sa|ga|su", "[tiktok]|mi|te|mi|ru", "[storm]|pe",
                      "[game]|pe|tu|ka|t|te|ru", "[storm]|no|tu|ka|i|ka|ta", "[storm]|a|tu|ka|t|te|ru", "[test]|su|ru|to|ki", "[storm]|pe|ra|pe|ra"] {
            assert_eq!(extend(shape), shape, "{shape}");
        }
    }

    /// 2026-11-25: かなの切れ端 + 短い英単語 が、表の長い英単語の終わりをまたぐ区切り (google + ちゃ + two、google + も・め・ん + two) より、
    /// 長い英単語 + 助詞 (google + chat + を、google + moment + を)。切れ端が助詞の形 (haniword + de + test) は今までどおり (その試験は表の語があるときだけ)
    #[test]
    fn short_words_do_not_cut_the_end_of_a_longer_word() {
        set_test_words(&["google", "test", "hello", "windows", "home", "game", "sushi", "python", "ken", "anki", "shop", "check", "think", "github", "youtube", "type", "main", "push", "chat", "two", "able", "tests", "login"]);
        assert_eq!(show("googlechatwo"), "[google][chat]wo");
        assert_eq!(show("googlechatwohiraku"), "[google][chat]wohiraku");
        assert_eq!(show("chatwo"), "[chat]wo");
        if is_word("moment") && is_word("document") {
            assert_eq!(show("googlemomentwo"), "[google][moment]wo");
            assert_eq!(show("googledocumentwo"), "[google][document]wo");
        }
        // 2026-11-25: かなの語の途中から始まる長い語 (きょ + unicos) より、助詞のすぐ後ろの短い語 (きょう + に + cos)。表の語があるときだけ
        if is_word("unicos") && is_word("cos") {
            assert_eq!(show("kyounicosde"), "kyouni[cos]de");
        }
    }

    /// 2026-11-04 (仕事 11): 英単語 + 来にくい かな (powers + たげ) は、表の英単語 2 つにちょうど分けられるときだけ分ける
    #[test]
    fn rare_kana_after_english_splits_into_two_words() {
        let table = ["power", "powers", "stage", "sound", "sounds", "station", "plan", "patch", "kite"];
        let tok = |raw: &str, english: bool| Token { raw: raw.into(), kind: if english { TokenKind::English } else { TokenKind::Romaji } };
        let show = |tokens: Vec<Token>| tokens.iter().map(|t| if t.kind == TokenKind::English { format!("[{}]", t.raw) } else { t.raw.clone() }).collect::<Vec<_>>().join("|");
        let split = |run: &str, tokens: Vec<Token>| {
            let lower = run.to_ascii_lowercase();
            show(split_rare_after_english(run, tokens, AFTER_LATIN_FLOORS, false, |w| table.contains(&w), |_| true,
                |e| ["de", "no", "wo"].iter().any(|p| lower[e..].starts_with(*p))))
        };
        assert_eq!(split("powerstage", vec![tok("powers", true), tok("ta", false), tok("ge", false)]), "[power]|[stage]");
        assert_eq!(split("soundstagede", vec![tok("sounds", true), tok("ta", false), tok("ge", false), tok("de", false)]), "[sound]|[stage]|de");
        // たちお は日本語の語の頭として 99 回 (立ち往生など) なので分けない (語の頭の線 40)
        assert_eq!(split("powerstation", vec![tok("powers", true), tok("ta", false), tok("ti", false), tok("o", false), tok("n", false)]), "[powers]|ta|ti|o|n");
        // 英単語のあとに助詞なしで続けた和文 (patch + 来てから・きてか は語の頭として 44 回) は分けない
        assert_eq!(split("patchkitekara", vec![tok("patch", true), tok("ki", false), tok("te", false), tok("ka", false), tok("ra", false)]), "[patch]|ki|te|ka|ra");
        // 英単語 2 つに分けられなければ何もしない (plan + まだき…)。大文字を交ぜて打った語もそのまま
        assert_eq!(split("planmadaki", vec![tok("plan", true), tok("ma", false), tok("da", false), tok("ki", false)]), "[plan]|ma|da|ki");
        assert_eq!(split("Powerstage", vec![tok("Powers", true), tok("ta", false), tok("ge", false)]), "[Powers]|ta|ge");
        // 来やすい かな (stage + で) は見ない
        assert_eq!(split("stagede", vec![tok("stage", true), tok("de", false)]), "[stage]|de");
    }

    /// 2026-12-18 (英字の読み直しの後ろ向き): 打ち終えでは、英単語のすぐ後ろから並びの終わりまでの 2 音も、終わりを助詞の前と同じに見る
    /// (windows + ほめ は、助詞を足したどの 3 音も英字の語の後ろに来にくい)。終わりによく来る語 (だめ・よう・それ) と、打っている途中は替えない
    #[test]
    fn the_end_of_a_finished_input_counts_as_a_particle_after_english() {
        let table = ["windows", "home", "dame", "you", "sore", "homes"];
        // 2026-12-18: 終わりまでを分けるときは、分けた後ろの語がよく使う英単語のときだけ (試験では home をよく使う語とする)
        let common = ["home"];
        let tok = |raw: &str, english: bool| Token { raw: raw.into(), kind: if english { TokenKind::English } else { TokenKind::Romaji } };
        let show = |tokens: Vec<Token>| tokens.iter().map(|t| if t.kind == TokenKind::English { format!("[{}]", t.raw) } else { t.raw.clone() }).collect::<Vec<_>>().join("|");
        let split_with = |run: &str, tokens: Vec<Token>, finishing: bool, common: &[&str]| {
            let lower = run.to_ascii_lowercase();
            show(split_rare_after_english(run, tokens, AFTER_LATIN_FLOORS, finishing, |w| table.contains(&w), |w| common.contains(&w),
                |e| ["de", "no", "wo"].iter().any(|p| lower[e..].starts_with(*p))))
        };
        let split = |run: &str, tokens: Vec<Token>, finishing: bool| split_with(run, tokens, finishing, &common);
        let syllables = |head: &str, rest: &[&str]| std::iter::once(tok(head, true)).chain(rest.iter().map(|r| tok(*r, false))).collect::<Vec<_>>();
        assert_eq!(split("windowshome", syllables("windows", &["ho", "me"]), true), "[windows]|[home]");
        assert_eq!(split("windowshome", syllables("windows", &["ho", "me"]), false), "[windows]|ho|me");
        // 分けた後ろの語がめったに使わない英単語なら、打ち終えでも分けない (ここでは home をよく使う語から外して見る)
        assert_eq!(split_with("windowshome", syllables("windows", &["ho", "me"]), true, &[]), "[windows]|ho|me");
        // 助詞が続く形 (前からの決まり) は、よく使うかを見ない
        assert_eq!(split_with("windowshomewo", syllables("windows", &["ho", "me", "wo"]), false, &[]), "[windows]|[home]|wo");
        // 助詞が続く形は前から分けていた (ほめを が来にくい)
        assert_eq!(split("windowshomewo", syllables("windows", &["ho", "me", "wo"]), false), "[windows]|[home]|wo");
        for (run, rest) in [("windowsdame", &["da", "me"][..]), ("windowsyou", &["yo", "u"][..]), ("windowssore", &["so", "re"][..])] {
            assert_eq!(split_with(run, syllables("windows", rest), true, &table), format!("[windows]|{}", rest.join("|")), "{run}");
        }
        // 終わりまでが 2 音でないとき (ほめす の 3 音) は、この決まりでは見ない
        assert!(!rare_before_end("homesu", 0, AFTER_LATIN_FLOORS) || rare_after_latin("homesu", 0, AFTER_LATIN_FLOORS));
        assert!(rare_before_end("home", 0, AFTER_LATIN_FLOORS));
        assert!(!rare_before_end("hom", 0, AFTER_LATIN_FLOORS));
    }

    #[test]
    fn typing_backspace_latency_probe() {
        let Ok(directory) = std::env::var("AZK_BACKSPACE_LATENCY_DIR") else { return };
        let root = std::path::PathBuf::from(directory);
        assert!(root.join("isolated_latency_fixture.json").is_file());
        let appdata = std::path::PathBuf::from(std::env::var_os("APPDATA").unwrap());
        assert_eq!(appdata.canonicalize().unwrap(), root.join("appdata").canonicalize().unwrap());
        let words = std::path::PathBuf::from(std::env::var_os("AZK_WORDS_DIR").unwrap());
        assert_eq!(words.canonicalize().unwrap(), root.join("words").canonicalize().unwrap());
        let fixtures: serde_json::Value = serde_json::from_str(&std::fs::read_to_string(root.join("cases.json")).unwrap()).unwrap();
        let mut rows = Vec::new();
        for case in fixtures["cases"].as_array().unwrap() {
            let raw = case["raw"].as_str().unwrap();
            let mut typed = String::new();
            for character in raw.chars() {
                typed.push(character);
                LEARNED_REFRESH_QUERIES.set(0);
                let start = std::time::Instant::now();
                let tokens = segment(&typed);
                let elapsed = start.elapsed().as_secs_f64() * 1000.0;
                assert_eq!(tokens.iter().map(|t| t.raw.as_str()).collect::<String>(), typed);
                rows.push(serde_json::json!({"case":case["id"],"phase":"typing", "length":typed.len(),
                    "milliseconds":elapsed, "learned_refresh_queries":LEARNED_REFRESH_QUERIES.get(),
                    "english_active":has_english(&tokens)}));
            }
            for _ in 0..12 {
                if typed.is_empty() { break; }
                LEARNED_REFRESH_QUERIES.set(0);
                let start = std::time::Instant::now();
                let tokens = segment(&typed);
                let english = has_english(&tokens);
                if let Some(last) = tokens.last() {
                    let remove = if english && last.kind == TokenKind::English {
                        last.raw.chars().last().unwrap().len_utf8()
                    } else { last.raw.len() };
                    typed.truncate(typed.len() - remove);
                }
                if english {
                    let next = segment(&typed);
                    let _ = runs(&next);
                }
                rows.push(serde_json::json!({"case":case["id"],"phase":"backspace", "length":typed.len(),
                    "milliseconds":start.elapsed().as_secs_f64()*1000.0,
                    "learned_refresh_queries":LEARNED_REFRESH_QUERIES.get(),
                    "english_active":english}));
            }
        }
        let out = root.join("classifier.json");
        assert!(!out.exists());
        std::fs::write(out, serde_json::to_vec_pretty(&serde_json::json!({"status":"measured", "rows":rows,
            "scope":"Current source classifier and Backspace token decisions; excludes RPC/TSF/display",
            "installed_client_measured":false,"production_pipe_used":false,"user_data_used":false})).unwrap()).unwrap();
    }

    #[test]
    fn classification_reuses_one_learning_snapshot_and_releases_it() {
        assert!(SEGMENT_LEARNING.with_borrow(Option::is_none));
        LEARNED_REFRESH_QUERIES.set(0);
        segment("mikakuteityuunoBackspacemokakuninnsimasu");
        assert_eq!(LEARNED_REFRESH_QUERIES.get(), 1);
        assert!(SEGMENT_LEARNING.with_borrow(Option::is_none));
        segment("gyakuyunyuugaga");
        assert_eq!(LEARNED_REFRESH_QUERIES.get(), 2);
        super::super::embedded_shown::find("funehayozorani", &[], &[], false);
        assert_eq!(LEARNED_REFRESH_QUERIES.get(), 3);
    }

    #[test]
    fn learning_snapshot_nesting_and_unwinding_release_the_owner() {
        LEARNED_REFRESH_QUERIES.set(0);
        let result = std::panic::catch_unwind(|| {
            let _outer = SegmentLearning::new();
            {
                let _nested = SegmentLearning::new();
                assert_eq!(LEARNED_REFRESH_QUERIES.get(), 1);
            }
            assert!(SEGMENT_LEARNING.with_borrow(Option::is_some));
            panic!("synthetic snapshot unwind");
        });
        assert!(result.is_err());
        assert!(SEGMENT_LEARNING.with_borrow(Option::is_none));
    }

    #[test]
    fn learning_cache_does_not_reuse_data_for_a_denied_or_different_path() {
        let timestamp = Some(std::time::UNIX_EPOCH);
        let path = Some(std::path::PathBuf::from("synthetic-learning.txt"));
        let cache = Learned { path: path.clone(), modified: timestamp, ..Default::default() };
        assert!(cache.matches(&path, timestamp));
        assert!(!cache.matches(&None, timestamp));
        assert!(!cache.matches(&Some(std::path::PathBuf::from("another-fixture.txt")), timestamp));
        assert!(!cache.matches(&path, None));
    }

    #[test]
    fn literal_suffixes_distinguish_particles_from_english() {
        for suffix in ["de", "ni", "no", "wo", "nisite", "wotukau", "tokumiawaseru"] {
            assert!(japanese_particle_suffix(suffix), "{suffix}");
        }
        for suffix in ["", "d", "r", "word", "download", "network", " no", ".", "in", "and"] {
            assert!(!japanese_particle_suffix(suffix), "{suffix}");
        }
    }

    #[test]
    fn literal_notation_does_not_capture_a_partial_english_component() {
        for raw in ["lo-fidelity", "wi-finish", "koreha.iidesu", "nihongo.configdehanai"] {
            assert_eq!(literal_notation_span(raw, STANDARD), None, "{raw}");
        }
        if is_word("finance") || words().context.contains("finance") {
            assert_eq!(literal_notation_span("hi-finance", STANDARD), None);
        }
        assert_eq!(literal_notation_span("B.o.Bni", STANDARD), Some((0, 5)));
        assert_eq!(literal_notation_span("korehaB.o.B", STANDARD), Some((6, 11)));
    }

    #[test]
    fn mixed_language_usage_probe() {
        let (Ok(input), Ok(output)) = (std::env::var("AZK_MIXED_CASES"), std::env::var("AZK_MIXED_OUT")) else { return };
        let fixture: serde_json::Value = serde_json::from_str(&std::fs::read_to_string(input).unwrap()).unwrap();
        let mut cases = fixture["cases"].as_array().unwrap().clone();
        for word in fixture["it_terms"].as_array().unwrap() {
            let name = word.as_str().unwrap();
            for spelling in [name.to_string(), name.to_ascii_lowercase()] {
                for template in fixture["it_templates"].as_array().unwrap() {
                    let template = template.as_str().unwrap();
                    cases.push(serde_json::json!({"family":"it_usage", "raw":template.replace("{word}", &spelling),
                        "expected":template.replace("{word}", &format!("[{spelling}]"))}));
                }
            }
        }
        let annotate = |tokens: &[Token]| {
            let mut text = String::new();
            let mut latin = false;
            for token in tokens {
                let next = token.kind == TokenKind::English;
                if latin != next { text.push(if next { '[' } else { ']' }); }
                text += &token.raw;
                latin = next;
            }
            if latin { text.push(']'); }
            text
        };
        let mut rows = Vec::new();
        for case in cases {
            let raw = case["raw"].as_str().unwrap();
            let expected = case["expected"].as_str().unwrap();
            assert_eq!(expected.replace(['[', ']'], ""), raw);
            for style in [STANDARD, Style { kunrei_nn: true, adaptive: None }] {
                for context in [false, true] {
                    set_english_sentence(false);
                    if context { note_sentence_commit(true, true, true); }
                    for finishing in [false, true] {
                        FINISHING.set(finishing);
                        let tokens = segment_with(raw, style);
                        let shown = annotate(&tokens);
                        let mut reading: String = runs(&tokens).iter().map(|(text, kind)| if *kind == TokenKind::English {
                            text.clone()
                        } else { super::super::romaji_style::simulate(&super::super::full_width::to_fullwidth(text, false))
                            .iter().map(|unit| unit.kana.as_str()).collect() }).collect();
                        if finishing && reading.ends_with('n') && tokens.last().is_some_and(|t| t.kind == TokenKind::Romaji) {
                            reading.pop();
                            reading.push('\u{3093}');
                        }
                        let operations: Vec<_> = runs(&tokens).iter().map(|(text, kind)| serde_json::json!([
                            if *kind == TokenKind::English { text.clone() } else { super::super::full_width::to_fullwidth(text, false) },
                            *kind == TokenKind::English])).collect();
                        rows.push(serde_json::json!({"family":case["family"], "raw":raw, "expected":expected,
                            "style":if style.kunrei_nn {"kunrei_nn"} else {"standard"}, "context":context,
                            "finishing":finishing, "shown":shown, "reading":reading, "pass":shown == expected,
                            "operations":operations,
                            "diagnostic_only":case["diagnostic_only"].as_bool().unwrap_or(false)
                                || (case["nn_finishing_ambiguous"] == true && style.kunrei_nn && finishing)}));
                    }
                    FINISHING.set(false);
                    if case["stable_prefix"].as_bool().unwrap_or(false) {
                        for (position, ch) in raw.char_indices() {
                            let prefix = &raw[..position + ch.len_utf8()];
                            let shown = annotate(&segment_with(prefix, style));
                            rows.push(serde_json::json!({"family":"japanese_prefix", "raw":prefix, "word":raw,
                                "style":if style.kunrei_nn {"kunrei_nn"} else {"standard"}, "context":context,
                                "finishing":false, "expected":prefix, "shown":shown, "pass":shown == prefix,
                                "diagnostic_only":context}));
                        }
                    }
                }
            }
        }
        FINISHING.set(false);
        set_english_sentence(false);
        let failed = rows.iter().filter(|row| row["pass"] == false && row["diagnostic_only"] != true).count();
        std::fs::write(output, serde_json::to_string_pretty(&serde_json::json!({"rows":rows, "failed":failed})).unwrap()).unwrap();
        if std::env::var_os("AZK_MIXED_CHECK").is_some() { assert_eq!(failed, 0, "See mixed language report"); }
    }

    /// 2026-10-15: ローマ字の判定をまとめて見る (AZK_ROMAJI_PROBE=入力ファイル・AZK_ROMAJI_PROBE_OUT=出力ファイルのときだけ)。
    /// 1 行 = 打った文字列<TAB>打っている途中 (ふつう)<TAB>Space・Enter の時点<TAB>同じく nn と打つ人<TAB>英語の文脈で打っている途中<TAB>英語の文脈で Space・Enter
    #[test]
    fn romaji_judgement_probe() {
        let (Ok(input), Ok(output)) = (std::env::var("AZK_ROMAJI_PROBE"), std::env::var("AZK_ROMAJI_PROBE_OUT")) else { return };
        let mut out = String::new();
        set_english_sentence(false);
        for raw in std::fs::read_to_string(input).unwrap().lines().filter(|l| !l.is_empty()) {
            let typing = show_with(raw, STANDARD);
            FINISHING.set(true);
            let finishing = show_with(raw, STANDARD);
            let finishing_nn = show_with(raw, Style { kunrei_nn: true, adaptive: None });
            FINISHING.set(false);
            // 英語の文脈 (直前に英字を確定した) のとき
            set_english_sentence(true);
            let typing_context = show_with(raw, STANDARD);
            FINISHING.set(true);
            let finishing_context = show_with(raw, STANDARD);
            FINISHING.set(false);
            // 訓令式・nn の人の英語の文脈
            let kunrei = Style { kunrei_nn: true, adaptive: None };
            let typing_context_nn = show_with(raw, kunrei);
            FINISHING.set(true);
            let finishing_context_nn = show_with(raw, kunrei);
            FINISHING.set(false);
            set_english_sentence(false);
            // 設定の打ち方 (AZK_ROMAJI_STYLE。公開版の初期値は auto) で Space を押した時点
            FINISHING.set(true);
            let finishing_configured = show_with(raw, style());
            FINISHING.set(false);
            out += &format!("{raw}\t{typing}\t{finishing}\t{finishing_nn}\t{typing_context}\t{finishing_context}\t{typing_context_nn}\t{finishing_context_nn}\t{finishing_configured}\n");
        }
        std::fs::write(output, out).unwrap();
    }

    #[test]
    fn small_kana_dictionary_probe() {
        let Ok(output) = std::env::var("AZK_SMALL_KANA_PROBE") else { return };
        let mut rows = Vec::new();
        for style in [STANDARD, Style { kunrei_nn: true, adaptive: None }] {
            for raw in ["sekyuriteximennde", "sekyuritelimennde", "sekyurithimennde", "texisyatu", "dexisupurei",
                        "sekyuritexisisutemu", "sekyuritelisisutemu", "fuxairu", "fulairu", "vuxiniru", "vuliniru", "texime", "TeXIME",
                        "korehataxide", "text", "file", "indexing", "axial", "github", "supermario"] {
                rows.push(serde_json::json!({"style": if style.kunrei_nn { "kunrei_nn" } else { "standard" },
                    "raw": raw, "shown": show_with(raw, style),
                    "kana": super::super::romaji_style::simulate(raw).iter().map(|unit| unit.kana.as_str()).collect::<String>()}));
            }
        }
        std::fs::write(output, serde_json::to_string_pretty(&rows).unwrap()).unwrap();
    }

    #[test]
    fn command_names_keep_their_final_consonant_before_particles() {
        if std::env::var_os("AZK_COMMANDS_CHECK").is_none() { return; }
        for style in [STANDARD, Style { kunrei_nn: true, adaptive: None }] {
            set_english_sentence(false);
            for command in ["pwd", "cwd", "gdb", "gcc", "awk", "sed", "grep", "chmod", "chown", "mkdir", "rmdir", "ssh", "npm"] {
                assert!(!learned_english(command), "Regression must not depend on learning: {command}");
                for (prefix, suffix) in [("", "wo"), ("", "wonyuuryoku"), ("", "de"), ("", "ni"), ("mazu", "wotukau")] {
                    let raw = format!("{prefix}{command}{suffix}");
                    assert_eq!(show_with(&raw, style), format!("{prefix}[{command}]{suffix}"), "{raw}");
                }
            }
            for raw in ["dwo", "dwonn", "dwu", "sedai", "sedainosa", "gitaa", "mazuhakakunin"] {
                assert_eq!(show_with(raw, style), raw, "Japanese must survive: {raw}");
            }
            assert_eq!(show_with("issh", style), "issh");
            assert_eq!(show_with("isshoni", style), "isshoni");
            assert_eq!(show_with("hassh", style), "hassh");
            assert_eq!(show_with("hasshin", style), "hasshin");
            FINISHING.set(true);
            assert_eq!(show_with("ssh", style), "[ssh]");
            FINISHING.set(false);
        }
    }

    #[test]
    fn uncommon_combined_kana_yields_to_words_but_explicit_small_kana_survives() {
        if std::env::var_os("AZK_COMMANDS_CHECK").is_none() { return; }
        for keys in UNCOMMON_SMALL_KANA {
            assert!(super::super::romaji_table::ROMAJI_TABLE.iter().any(|(input, _)| input == keys), "{keys}");
        }
        for style in [STANDARD, Style { kunrei_nn: true, adaptive: None }] {
            set_english_sentence(false);
            for word in ["two", "the", "sweat", "switch", "dwell", "dwarf", "twice", "who", "deli"] {
                assert_eq!(show_with(word, style), format!("[{word}]"), "{word}");
            }
            for raw in ["doxo", "dolo", "toxo", "tolo", "texi", "teli", "dexi", "delisupurei", "suxa", "sula",
                        "sha", "cha", "fa", "dwo", "dwonn", "dwuxa", "dwula"] {
                assert_eq!(show_with(raw, style), raw, "{raw}");
            }
        }
    }

    /// 2026-12-21: くっつかない小さい字の位置 (stray_small_kana_ends)。表の語に依らない
    #[test]
    fn stray_small_kana_ends_mark_only_unjoined_units() {
        let marks = |raw: &str| stray_small_kana_ends(raw).iter().enumerate().filter(|(_, flag)| **flag).map(|(k, _)| k).collect::<Vec<_>>();
        // て + ょ・で + ょ・ぼ + ょ・て + ゃ・て + ぁ はくっつかない (l・x のすぐ後ろに印)
        assert_eq!(marks("texyori"), vec![3]);
        assert_eq!(marks("modelyori"), vec![5]);
        assert_eq!(marks("indexyori"), vec![5]);
        assert_eq!(marks("boxyori"), vec![3]);
        assert_eq!(marks("texyasui"), vec![3]);
        assert_eq!(marks("texarimasu"), vec![3]);
        // 拗音・外来語の音 (きょ・しゃ・りょ・てぃ・でぃ・ふぁ)、同じ母音の伸ばし (まぁ・そぉ)、っ、並びの頭の小さい字には印を付けない
        for raw in ["kixyou", "sixyasinn", "matorixyou", "texi-", "dexisupurei", "delisupurei", "fuxairu", "maxa", "soxo",
                    "xtu", "ltu", "ixtutekimasu", "kawaiixtu", "attaltu", "kitte", "kyou", "TeXyori"] {
            assert!(marks(raw).is_empty(), "{raw}: {:?}", marks(raw));
        }
        // 文の終わりの だ + ょ はくっつかない形 (印は付く)。手前が表の英字の語でなければ判定は変わらない (下の試験)
        assert_eq!(marks("daxyo"), vec![3]);
        assert!(marks("xyo").is_empty());
    }

    /// 2026-12-21: x・l で終わる英字の語 + や行・母音で始まる読み (tex + yori)。本物の表で確かめる (AZK_WORDS_DIR と AZK_STRAY_SMALL_CHECK を指定したときだけ)
    #[test]
    fn latin_word_before_unjoined_small_kana_spelling() {
        if std::env::var_os("AZK_STRAY_SMALL_CHECK").is_none() { return; }
        for style in [STANDARD, Style { kunrei_nn: true, adaptive: None }] {
            set_english_sentence(false);
            for finishing in [false, true] {
                FINISHING.set(finishing);
                // 語の終わりの x・l と続きの頭が、くっつかない小さい字の綴りに読める並びは、英字の語 + かな
                for (raw, expected) in [("texyori", "[tex]yori"), ("texyasui", "[tex]yasui"), ("texarimasu", "[tex]arimasu"),
                    ("latexyorimo", "[latex]yorimo"), ("indexyori", "[index]yori"), ("modelyori", "[model]yori"),
                    ("hotelyori", "[hotel]yori"), ("regexyori", "[regex]yori"), ("kyouhatexyori", "kyouha[tex]yori"),
                    ("kyouhaindexyori", "kyouha[index]yori")] {
                    assert_eq!(show_with(raw, style), expected, "{raw} finishing={finishing}");
                }
                // 小さい字を x・l で打つふつうの打ち方は今までどおり全部かな (っ・拗音・外来語の音・同じ母音の伸ばし・文の終わりの ょ)。
                // くっつく形 (りょ・みょ・しょ・でぃ) になる並び、3 字の語 (tax・box・max・mix・six)、語の途中 (いま + ゃ) も変えない
                for raw in ["xtu", "ltu", "xya", "lyo", "xyo", "kixyou", "kilyou", "sixyasinn", "dexisupurei", "delisupurei", "texi-",
                    "maxa", "soxo", "kawaiixtu", "ixtutekimasu", "iltutekimasu", "attaxtu", "kyouhaiitenkidaxyo", "sorehadexyo",
                    "mixyori", "sixyori", "taxyori", "boxyori", "boxaru", "maxyori", "saxikinn", "nasalizo", "yominasalizo",
                    "sonoyarikatahasaxikinnda"] {
                    assert_eq!(show_with(raw, style), raw, "{raw} finishing={finishing}");
                }
            }
            FINISHING.set(false);
        }
    }

    #[test]
    fn native_suffix_evidence_matches_forward_readability() {
        for raw in ["", "iretai", "windowsproiretahougaii", "hiraiterubyuu", "nodexi", "ravi", "killing",
            "sy", "n", "nn", "kanpai", "kitte", "kotchi", "Google", "xyz", "v"] {
            for pending in [false, true] {
                let suffixes = native_romaji_suffixes(raw, pending);
                for index in 0..=raw.len() {
                    assert_eq!(suffixes[index], native_romaji_readable(&raw[index..], pending), "{raw}, {index}, {pending}");
                }
            }
        }
    }

    #[test]
    fn mixed_loanword_boundaries_regression() {
        if std::env::var_os("AZK_MIXED_LOANWORD_CHECK").is_none() { return; }
        let mut failures = Vec::new();
        for style in [STANDARD, Style { kunrei_nn: true, adaptive: None }] {
            for context in [0, 6] {
                SENTENCE.set(context);
                for finishing in [false, true] {
                    FINISHING.set(finishing);
                    for (raw, expected) in [
                        ("wikipedia", "[wikipedia]"),
                        ("wikimedia", "[wikimedia]"),
                        ("azookey", "[azookey]"),
                        ("azookeywotukau", "[azookey]wotukau"),
                        ("wikipediawoyomu", "[wikipedia]woyomu"),
                        ("wikimedianokiji", "[wikimedia]nokiji"),
                        ("toyotanodexi-ra-", "toyotanodexi-ra-"),
                        ("toyotanodeli-ra-", "toyotanodeli-ra-"),
                        ("nodexisupurei", "nodexisupurei"),
                        ("nodexi-ra-", "nodexi-ra-"),
                        ("nodeli-ra-", "nodeli-ra-"),
                        ("do-ravi-ra-", "do-ravi-ra-"),
                        ("windowsproiretahougaii", "[windows][pro]iretahougaii"),
                        ("githubiretai", "[github]iretai"),
                        ("googleerabu", "[google]erabu"),
                        ("microsoft", "[microsoft]"),
                        ("video", "[video]"),
                        ("indexing", "[indexing]"),
                        ("node.js", "[node.js]"),
                        ("deli", "[deli]"),
                        ("hanadi", "hanadi"),
                        ("tidimu", "tidimu"),
                        ("korehataxide", "koreha[taxi]de"),
                        ("hiraiterubyuu", "hiraiterubyuu"),
                    ] {
                        let actual = show_with(raw, style);
                        if actual != expected { failures.push(format!("{raw}: {actual} != {expected}, kunrei={} context={context} finishing={finishing}", style.kunrei_nn)); }
                    }
                    if context > 0 {
                        for raw in ["home-game", "state-of-the-art", "wikipedia-based", "node", "my", "in", "killing", "ire"] {
                            assert_eq!(show_with(raw, style), format!("[{raw}]"), "{raw}");
                        }
                    }
                }
            }
        }
        SENTENCE.set(0);
        FINISHING.set(false);
        assert!(failures.is_empty(), "{}", failures.join("\n"));
    }

    #[test]
    fn explicit_small_kana_units_have_indivisible_english_boundaries() {
        for raw in ["sekyuritexime", "sekyuritelime", "dexisupurei", "fuxairu", "fulairu", "vuxiniru", "vuliniru"] {
            let (joined, protected) = small_kana_boundaries(raw);
            assert!(joined.iter().any(|flag| *flag), "{raw}");
            assert!(protected.iter().any(|flag| *flag), "{raw}");
        }
        for raw in ["taxi", "text", "TeXIME", "TeX", "lime", "axial"] {
            assert!(small_kana_boundaries(raw).0.iter().all(|flag| !flag), "{raw}");
        }
    }

    #[test]
    fn automatic_adjacent_english_tokens_do_not_become_manual_learning() {
        let english = |raw: &str| Token { raw: raw.into(), kind: TokenKind::English };
        let kana = |raw: &str| Token { raw: raw.into(), kind: TokenKind::Romaji };
        assert!(automatically_detected_english(&[english("tex"), english("ime")], "texime"));
        assert!(automatically_detected_english(&[kana("koreha"), english("TeX"), english("IME"), kana("de")], "texime"));
        assert!(!automatically_detected_english(&[english("tex"), kana("i"), english("me")], "texime"));
        assert!(!automatically_detected_english(&[english("tex"), english(" "), english("ime")], "texime"));
        assert!(!automatically_detected_english(&[english("tex"), english("ime")], "tex"));
    }

    #[test]
    fn small_kana_dictionary_regressions() {
        if std::env::var_os("AZK_SMALL_KANA_CHECK").is_none() { return; }
        for style in [STANDARD, Style { kunrei_nn: true, adaptive: None }] {
            for raw in ["sekyuriteximennde", "sekyuritelimennde", "sekyurithimennde", "texisyatu", "telisyatu",
                        "dexisupurei", "delisupurei", "fuxairu", "fulairu", "vuxiniru", "vuliniru",
                        "sekyuritexisisutemu", "sekyuritelisisutemu"] {
                for context in [false, true] {
                    set_english_sentence(context);
                    for finishing in [false, true] {
                        FINISHING.set(finishing);
                        assert_eq!(show_with(raw, style), raw, "{raw} finishing={finishing} context={context}");
                    }
                    FINISHING.set(false);
                    if let Some(start) = raw.find("texi").or_else(|| raw.find("teli")) {
                        for end in start + 4..=raw.len() {
                            assert_eq!(show_with(&raw[..end], style), raw[..end], "{raw} prefix={end} context={context}");
                        }
                    }
                }
            }
            set_english_sentence(false);
            for raw in ["text", "file", "indexing", "github", "supermario"] {
                assert_eq!(show_with(raw, style), format!("[{raw}]"));
            }
            assert_eq!(show_with("korehataxide", style), "koreha[taxi]de");
            assert!(segment_with("TeXIME", style).iter().all(|token| token.kind == TokenKind::English));
            // 2026-10-15: 同じ母音を小さい文字で伸ばす形 (えぇ・まぁ・さぁ・ねぇ) は日本語。英単語の表にある語 (gala・solo・delete) は英語のまま
            for raw in ["exe", "ele", "mala", "malane", "salate", "sala", "inele", "urusexe", "nexe", "hexe", "malamala"] {
                for finishing in [false, true] {
                    FINISHING.set(finishing);
                    assert_eq!(show_with(raw, style), raw, "{raw} finishing={finishing}");
                }
                FINISHING.set(false);
            }
            for raw in ["gala", "solo", "delete", "select", "balance", "element", "hole"] {
                assert_eq!(show_with(raw, style), format!("[{raw}]"), "{raw}");
            }
            // 2026-10-15: 元素記号を助詞でつなぐ形と、大文字 1 字＋助詞＋日本語
            for (raw, expected) in [("HtoO", "[H]to[O]"), ("NatoCl", "[Na]to[Cl]"), ("FetoCu", "[Fe]to[Cu]"), ("HmoO", "[H]mo[O]"),
                                    ("HtoOnohannou", "[H]to[O]nohannou"), ("HtoOdeha", "[H]to[O]deha"), ("MotoGP", "[Moto][GP]"),
                                    ("Nagasakini", "[Nagasaki]ni"), ("Codeni", "[Code]ni"), ("Segade", "[Sega]de")] {
                assert_eq!(show_with(raw, style), expected, "{raw}");
            }
        }
    }

    #[test]
    fn context_dictionary_parser_filters_comments_and_invalid_lexemes() {
        let parsed = parse_context_words("# comment\nBrowser\nbrowser\ncan't\nself-hosted\n12\n--\nwrong123\nniño\n");
        assert_eq!(parsed, ["browser", "can't", "self-hosted"].into_iter().map(str::to_string).collect());
    }

    #[test]
    fn sentence_japanese_guard_includes_small_kana_and_unfinished_syllables() {
        for word in ["texisyatu", "telyuubunn", "vuxiniru", "gyakuyunyuugo", "sinnbunn", "kyouha", "kotchi", "metcha"] {
            assert!(sentence_romaji_readable(word, false), "{word}");
        }
        assert!(sentence_romaji_readable("texisyat", true));
        assert!(!sentence_romaji_readable("texisyat", false));
        assert!(!sentence_romaji_readable("browser", false));
        assert!(!sentence_romaji_readable("zxqw", true));
    }

    #[test]
    fn japanese_returns_after_strong_english_context() {
        let (Ok(_), Ok(path), Ok(out)) = (std::env::var("AZK_WORDS_DIR"), std::env::var("AZK_ROMAJI_TEST"), std::env::var("AZK_CONTEXT_JAPANESE_OUT")) else { return };
        let mut changed = vec![];
        let text = std::fs::read_to_string(path).unwrap();
        for (index, raw) in text.lines().enumerate() {
            set_english_sentence(false);
            let neutral = segment_finishing(raw);
            note_sentence_commit(true, true, true);
            note_sentence_commit(true, true, true);
            let contextual = segment_finishing(raw);
            if contextual != neutral { changed.push(format!("line={} input={raw} neutral={neutral:?} contextual={contextual:?}", index + 1)); }
        }
        set_english_sentence(false);
        std::fs::write(out, format!("lines={} context_changes={}\n{}", text.lines().count(), changed.len(), changed.join("\n"))).unwrap();
        assert!(changed.is_empty(), "Japanese return regressions: {}", changed.join(" / "));
    }

    #[test]
    fn selected_language_words_do_not_replace_readable_japanese() {
        for word in ["vono", "vino", "von", "netto", "desayuno"] { assert!(native_romaji_readable(word, false), "{word}"); }
        for word in ["leche", "queso", "milch", "ekmek", "bonjour"] { assert!(!native_romaji_readable(word, false), "{word}"); }
        assert!(native_romaji_readable("bonjour", true));
    }

    #[test]
    fn latin_dictionaries_are_selected_not_globally_enabled() {
        let dir = std::env::temp_dir().join(format!("azk-latin-{}-{}", std::process::id(), std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos()));
        std::fs::create_dir_all(dir.join("latin_words")).unwrap();
        std::fs::write(dir.join("latin_words/es.txt"), "# comment\nLeche\nque\ny\nniño\nwrong123\n").unwrap();
        std::fs::write(dir.join("latin_words/fr.txt"), "bonjour\n").unwrap();
        let mut set = HashSet::new();
        add_latin_words(&mut set, &dir, &[]);
        assert!(set.is_empty());
        add_latin_words(&mut set, &dir, &["es".into(), "../fr".into(), "unknown".into()]);
        assert_eq!(set, ["leche", "que", "y", "niño"].into_iter().map(str::to_string).collect());
        add_latin_words(&mut set, &dir, &["fr".into()]);
        assert!(set.contains("bonjour"));
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn latin_word_merging_respects_japanese_boundaries() {
        let english = |raw: &str| Token { raw: raw.into(), kind: TokenKind::English };
        let kana = |raw: &str| Token { raw: raw.into(), kind: TokenKind::Romaji };
        let known = |word: &str| word == "queso";
        assert_eq!(merge_latin_words(vec![english("que"), kana("so"), kana("wo")], known), vec![english("queso"), kana("wo")]);
        assert_eq!(merge_latin_words(vec![kana("ko"), kana("re"), kana("ha"), english("que"), kana("so")], known), vec![kana("ko"), kana("re"), kana("ha"), english("queso")]);
        let all_kana = vec![kana("que"), kana("so")];
        assert_eq!(merge_latin_words(all_kana.clone(), known), all_kana);
        let pending_word = vec![kana("bo"), kana("n"), kana("jou"), kana("r")];
        assert_eq!(merge_latin_words(pending_word.clone(), |w| w == "bonjour"), pending_word);
        FINISHING.set(true);
        let finished = merge_latin_words(pending_word, |w| w == "bonjour");
        FINISHING.set(false);
        assert_eq!(finished, vec![english("bonjour")]);
        let geminate = vec![kana("ne"), kana("t"), kana("to")];
        assert_eq!(merge_latin_words(geminate.clone(), |w| w == "net"), geminate);
        let inside_word = vec![kana("ka"), english("que"), kana("so"), kana("ru")];
        assert_eq!(merge_latin_words(inside_word.clone(), known), inside_word);
    }

    /// 2026-10-28: 母音の抜け (souiuktodesu の k) を直す候補。英字にした語・読めない字の並び・打ちかけの末尾は直さない
    #[test]
    fn vowel_repairs_skip_english_and_clusters() {
        set_test_words(&["google", "test", "hello", "windows", "home", "game", "sushi", "python", "ken", "anki", "shop", "check", "think", "github", "youtube", "type", "main", "push", "chat", "two", "able", "tests", "login"]);
        let spots = |raw: &str, finishing: bool| vowel_repairs(&if finishing { segment_finishing(raw) } else { segment(raw) }, finishing).iter().map(|&(p, v)| format!("{p}{v}")).collect::<Vec<_>>().join(" ");
        assert_eq!(spots("souiuktodesu", true), "6a 6i 6u 6e 6o");
        // 打っている途中の末尾は打ちかけ。打ち終えたら直す候補
        assert_eq!(spots("souiuk", false), "");
        // っ・ん・tch は読める
        for raw in ["mattya", "kanji", "kotchi", "sinnbunn"] { assert_eq!(spots(raw, true), "", "{raw}"); }
        // 英字にした語は直さない: 知っている語 (test)・文脈用の表の語 (bot)・語の途中に埋まった語 (tori + [shop] + ri)
        assert_eq!(spots("korehatestdesu", true), "");
        assert_eq!(spots("kinoutestwokatta", true), "");
        assert_eq!(spots("botde", true), "");
        assert_eq!(show("torishopri"), "tori[shop]ri");
        assert_eq!(spots("torishopri", true), "");
        // 読めない字の並び (略語・名前) は直さない
        assert_eq!(spots("dmmde", true), "");
        // 子音の超過: 3 つ重ねは促音の打ち間違いとして読み (shop + ppu にしない)、1 つ多い子音を返す
        assert_eq!(show("shopppu"), "shopppu");
        assert_eq!(show("shoppu"), "shoppu");
        assert_eq!(sokuon_repairs("shopppu"), vec![4]);
        assert_eq!(sokuon_repairs("matttya"), vec![3]);
        // 直した所の綴り (子音と前後 2 字ずつ)。試験では覚える先が無いので、直さない綴りは無い
        assert_eq!(typo_repair_key("souiuktodesu", 6), "iukto");
        assert_eq!(typo_repair_key("ktodesu", 1), "kto");
        assert!(!typo_repair_declined("iukto"));
        for raw in ["shoppu", "kitte", "www", "kusawwwa", "nnn"] { assert!(sokuon_repairs(raw).is_empty(), "{raw}"); }
    }

    /// 2026-11-04 (仕事 20): 英字の区切りになった母音の抜け (watsh + iha = watashiha) を直す候補。表の語・大文字を含む語・
    /// 1 字足しても読めない並び・足すと表の英単語が消える足し方は出さない
    #[test]
    fn vowel_repairs_inside_unknown_lowercase_english() {
        set_test_words(&["google", "test", "hello", "windows", "home", "game", "sushi", "python", "ken", "anki", "shop", "check", "think", "github", "youtube", "type", "main", "push", "chat", "two", "able", "tests", "login"]);
        let groups = |raw: &str| vowel_repairs_in_english(raw, &segment_finishing(raw), std::time::Duration::MAX).unwrap().iter()
            .map(|g| g.iter().map(|&(p, v)| format!("{p}{v}")).collect::<Vec<_>>().join(" ")).collect::<Vec<_>>();
        let finishing = |raw: &str| { FINISHING.set(true); let shown = show(raw); FINISHING.set(false); shown };
        // t のあとに母音を足すと全部読める (watashiha・watishiha …)。どれにするかは採点で決める
        assert_eq!(finishing("watshiha"), "[wat]shiha");
        assert_eq!(groups("watshiha"), vec!["3a 3i 3u 3e 3o"]);
        // n のあとに足すと t が読めない子音 1 字のローマ字で残る (tniki) ので、t のあとだけ
        assert_eq!(groups("kyouhatnkidesu"), vec!["7a 7i 7u 7e 7o"]);
        // 表の英単語 (github) はそのままで、後ろの表に無い区切り (mad) だけ
        assert_eq!(finishing("githubmadtoretenai"), "[github][mad]toretenai");
        assert_eq!(groups("githubmadtoretenai"), vec!["9a 9i 9u 9e 9o"]);
        // 時間の上限を超えたら、途中までの組も返さない。見る並びが無ければ時間に関係なく空
        assert_eq!(vowel_repairs_in_english("watshiha", &segment_finishing("watshiha"), std::time::Duration::ZERO), None);
        assert_eq!(vowel_repairs_in_english("korehatestdesu", &segment_finishing("korehatestdesu"), std::time::Duration::ZERO), Some(vec![]));
        // 表の語・大文字を含む語・1 字足しても読めない並び・読めない子音 1 字のローマ字 (vowel_repairs が見る) は組にしない
        // 括弧で挟まれた英字の並び (「crista」・[cristae]) も直さない
        for raw in ["korehatestdesu", "Watshiha", "kbctlwotsukau", "souiuktodesu", "kono「crista」toha", "kono[cristae]toha"] {
            assert!(groups(raw).is_empty(), "{raw}: {:?}", groups(raw));
        }
    }

    /// 2026-10-31: 数学をよく打つ分野に選んだ人 (度合い 2) は、引数の形が続く関数名 (sin2x・sin^2x・tan(x)・sinxno・detA) を英字に。
    /// ん + 子音 の日本語 (しんかんせん・たんちょう・しんつう・みんな) と、手前が n 1 字の並び (nmodp) は今までどおり
    #[test]
    fn math_function_names_when_math_is_focused() {
        set_test_words(&["google", "test", "hello", "windows", "home", "game", "sushi", "python", "ken", "anki", "shop", "check", "think", "github", "youtube", "type", "main", "push", "chat", "two", "able", "tests", "login"]);
        let finishing = |raw: &str| { FINISHING.set(true); let shown = show(raw); FINISHING.set(false); shown };
        let japanese = ["sinkansenninoru", "tanchoudearu", "sintsuugasuru", "minnadeiku", "sinbunwoyomu", "tannidekaku", "kensin2kaime", "kousinsita", "nmodpnokeisan"];
        MATH_LEVEL_FOR_TEST.set(Some(0));
        let before: Vec<String> = japanese.iter().map(|raw| finishing(raw)).collect();
        let sinx_before = finishing("kansuusinxnosyuuki");
        assert_ne!(finishing("sin2x"), "[sin]2[x]");
        MATH_LEVEL_FOR_TEST.set(Some(2));
        assert_eq!(finishing("sin2x"), "[sin]2[x]");
        assert_eq!(show("sin2x"), "[sin]2[x]");
        assert_eq!(finishing("sin^2x"), "[sin]^2x");
        assert_eq!(finishing("y=tan(x)nogurafu"), "y=[tan](x)nogurafu");
        assert_eq!(finishing("kansuusinxnosyuuki"), "kansuu[sinx]nosyuuki");
        assert_eq!(finishing("sinxtocosxnosekiwomotomeru"), "[sinx]to[cosx]nosekiwomotomeru");
        assert_eq!(finishing("detA=0"), "[detA]=0");
        for (raw, kana) in japanese.iter().zip(&before) { assert_eq!(&finishing(raw), kana, "{raw}"); }
        // 単独の関数名: と・や でつなぐ関数名どうし、助詞 + 数学の語 (手前が入力の頭・助詞・数学の語のとき)
        assert_eq!(finishing("sintocosnokankei"), "[sin]to[cos]nokankei");
        assert_eq!(finishing("sinyacostotan"), "[sin]ya[cos]to[tan]");
        assert_eq!(finishing("tannokahouteiri"), "[tan]nokahouteiri");
        assert_eq!(finishing("sinnoatai"), "[sin]noatai");
        let nn = Style { kunrei_nn: true, adaptive: None };
        let finishing_nn = |raw: &str| { FINISHING.set(true); let shown = show_with(raw, nn); FINISHING.set(false); shown };
        assert_eq!(finishing("kansuusinnoatai"), "kansuu[sin]noatai");
        assert_eq!(finishing_nn("tannohugou"), "[tan]nohugou");
        assert_eq!(finishing_nn("sintotan"), "[sin]to[tan]");
        let standalone_japanese = ["sintoukaisuru", "tantousya", "tannnohanasi", "minnadeiku", "sinnnoatai", "tanniwosoroeru", "sinnou",
            "tyuusinnoteigi", "tyuusintonaru", "sindendukuri", "zensinnokinniku"];
        MATH_LEVEL_FOR_TEST.set(Some(0));
        let standalone_before: Vec<(String, String)> = standalone_japanese.iter().map(|raw| (finishing(raw), finishing_nn(raw))).collect();
        MATH_LEVEL_FOR_TEST.set(Some(2));
        for (raw, (n, nn)) in standalone_japanese.iter().zip(&standalone_before) {
            assert_eq!(&finishing(raw), n, "{raw}");
            assert_eq!(&finishing_nn(raw), nn, "nn {raw}");
        }
        // 度合い 1 (^・(・数字 + 変数 の形だけ) では、関数名 + 変数 1 字 は今までどおり
        MATH_LEVEL_FOR_TEST.set(Some(1));
        assert_eq!(finishing("sin2x"), "[sin]2[x]");
        assert_eq!(finishing("kansuusinxnosyuuki"), sinx_before);
        MATH_LEVEL_FOR_TEST.set(None);
        // 物理を選んだ人も度合い 2 (sinωt・cosθ)
        assert_eq!(math_function_level_for(&["physics".to_string()]), 2);
        assert_eq!(math_function_level_for(&["law".to_string(), "math".to_string()]), 2);
        assert_eq!(math_function_level_for(&["chemistry".to_string()]), 1);
        assert_eq!(math_function_level_for(&[]), 1);
    }

    /// 2026-11-24: 助詞のすぐ後ろの、子音の字＋助詞 がまれな綴りになる所 (sonodwo) は 字＋助詞。並びの頭の dwo・英単語 (two) は今のまま
    #[test]
    fn rare_spelling_after_a_particle_reads_as_letter_and_particle() {
        set_test_words(&["google", "test", "hello", "windows", "home", "game", "sushi", "python", "ken", "anki", "shop", "check", "think", "github", "youtube", "type", "main", "push", "chat", "two", "able", "tests", "login"]);
        set_english_sentence(false);
        for style in [STANDARD, Style { kunrei_nn: true, adaptive: None }] {
            for (raw, expected) in [("sonodwo", "sono[d]wo"), ("sonodwotukau", "sono[d]wotukau"), ("kotiranothaookii", "kotirano[t]haookii")] {
                FINISHING.set(true);
                assert_eq!(show_with(raw, style), expected, "{raw}");
                FINISHING.set(false);
                assert_eq!(show_with(raw, style), expected, "途中 {raw}");
            }
            for raw in ["dwo", "dwoerabu", "dwotukau"] {
                assert!(!show_with(raw, style).contains('['), "並びの頭は どぉ のまま {raw}: {}", show_with(raw, style));
            }
            assert!(show_with("sonotwo", style).contains("[two]"), "英単語の表の語は英字: {}", show_with("sonotwo", style));
        }
        assert_eq!(rare_letter_particle_span("sonodwo"), Some(4));
        assert_eq!(rare_letter_particle_span("dwo"), None);
        assert_eq!(rare_letter_particle_span("yukkuridwo"), None, "助詞でない かな のすぐ後ろは見ない");
    }

    /// 2026-12-02 (報告 20): を のすぐ後ろの n + 子音 は英字の n (各項を n で割る・全体を n 倍する)。n のあとが子音でない所 (wonagameru・wonnomu・
    /// woyonde)、を でない助詞のあと (tonde・nonde)、英単語の表の語 (wonkish) は今までどおり
    #[test]
    fn letter_n_right_after_wo() {
        set_test_words(&["google", "test", "hello"]);
        set_english_sentence(false);
        for style in [STANDARD, Style { kunrei_nn: true, adaptive: None }] {
            for (raw, expected) in [("kakukouwondewaru", "kakukouwo[n]dewaru"), ("zentaiwonbaisuru", "zentaiwo[n]baisuru")] {
                FINISHING.set(true);
                assert_eq!(show_with(raw, style), expected, "{raw}");
                FINISHING.set(false);
                assert_eq!(show_with(raw, style), expected, "途中 {raw}");
            }
            for raw in ["hanawonagameru", "sakewonnomu", "honwoyonde", "sorawotonde", "mizuwononde"] {
                assert!(!show_with(raw, style).contains("[n]"), "{raw}: {}", show_with(raw, style));
            }
        }
        // を と n を含む所が英単語の表の語なら見ない (表は試験の中で決める: wonkish だけを知っている表)
        let only_wonkish = |w: &str| w == "wonkish";
        assert_eq!(wo_letter_n_span_with("sonowonkish", only_wonkish), None, "英単語の表の語 (wonkish) は見ない");
        assert_eq!(wo_letter_n_span_with("sonowondewaru", only_wonkish), Some(6), "表の語でなければ を の後ろの n は英字");
        assert_eq!(wo_letter_n_span("kakukouwondewaru"), Some(9));
        assert_eq!(wo_letter_n_span("twondewaru"), None, "を の手前が読み切れない (two の t)");
        assert_eq!(wo_letter_n_span("kakukouwon"), None, "n のあとに字が無い");
    }

    /// 2026-12-02 (報告 22): 大文字 1 字 + 助詞 + 1 字の変数 (読めない子音) + 日本語 は、大文字 1 字だけを英字にし、助詞はかなのまま (B の m 回目・X の p 番目)
    #[test]
    fn capital_particle_then_one_letter_variable() {
        set_test_words(&["google", "test", "hello"]);
        set_english_sentence(false);
        for raw in ["Bnomkaime", "Xnopbanme"] {
            let shown = show(raw);
            assert!(shown.starts_with(&format!("[{}]no", &raw[..1])), "{raw}: {shown}");
            assert!(!shown.contains("nom]") && !shown.contains("nop]"), "{raw}: {shown}");
        }
    }

    /// 2026-12-02 (報告 19): 数学をよく打つ人の、関数名のすぐ後ろの母音 1 字も、すぐ後ろが式の記号なら変数 (logu/v の u)。英字のまま残り、後ろの / は
    /// 半角の / のまま (前は / を打った所で ローマ字に読み直され、/ も ・ になっていた)。後ろが式の記号でないとき (sina・sinai・tanaka) は今までどおり
    #[test]
    fn vowel_variable_after_a_function_name_before_an_expression_mark() {
        MATH_LEVEL_FOR_TEST.set(Some(2));
        for raw in ["logu/v", "cose*2", "sini^2", "logu/"] {
            assert!(show(raw).starts_with(&format!("[{}]", &raw[..4])), "{raw}: {}", show(raw));
        }
        assert!(segment("logu/v").iter().any(|t| t.raw == "/" && t.kind == TokenKind::English), "/ は英字の側 (半角の /)");
        for raw in ["sina", "sinai", "tanaka", "sinaito", "tana-"] {
            assert!(!show(raw).contains("[sin") && !show(raw).contains("[tan"), "{raw}: {}", show(raw));
        }
        MATH_LEVEL_FOR_TEST.set(None);
    }

    /// 2026-11-24: ん を nn と打つ人 (設定の kunrei_nn・nn の記録のある auto) が、並びの中ですでに n を 1 つ打ち忘れていれば、Space の時点の末尾の n も
    /// 打ち忘れと見て日本語に (tenken = てんけん。前は て・ん・[ken])。並びがその語だけ (ken) は今までどおり英字。記録のない人は今までどおり
    #[test]
    fn nn_typist_lapsed_n_stays_japanese_at_finishing() {
        set_test_words(&["google", "test", "hello", "windows", "home", "game", "sushi", "python", "ken", "anki", "shop", "check", "think", "github", "youtube", "type", "main", "push", "chat", "two", "able", "tests", "login"]);
        set_english_sentence(false);
        let nn_record = crate::engine::romaji_style::count(&"sitatukatteziyuunisyabettannmonohutatu".repeat(400));
        let styles = [Style { kunrei_nn: true, adaptive: None }, Style { kunrei_nn: false, adaptive: Some(adaptive_table(&nn_record)) }];
        let finishing = |raw: &str, style: Style| { FINISHING.set(true); let shown = show_with(raw, style); FINISHING.set(false); shown };
        for style in styles {
            assert!(nn_typist(style));
            for raw in ["tenken", "tenkenn", "sinken"] {
                assert!(!finishing(raw, style).contains('['), "{raw}: {}", finishing(raw, style));
            }
            assert_eq!(finishing("ken", style), "[ken]", "並びがその語だけなら英字");
        }
        assert_eq!(finishing("tenken", STANDARD), "tenken");
    }

    /// 2026-11-04 (仕事 19 の 2): 英語の固有名詞の表は、英字の語の字の形 (einstein → Einstein) と Shift で打った英字の守り (Einstein + の) だけに使い、
    /// 区切りの判定には入れない (handoverdekiru の区切りは表の有り無しで同じ)
    #[test]
    fn english_proper_names_only_for_case_and_shift() {
        set_test_words(&["google", "test", "hello", "windows", "home", "game", "sushi", "python", "ken", "anki", "shop", "check", "think", "github", "youtube", "type", "main", "push", "chat", "two", "able", "tests", "login"]);
        ENGLISH_NAMES_FOR_TEST.with(|n| *n.borrow_mut() = Some(vec![]));
        let without = show("handoverdekiru");
        set_test_english_names(&["Einstein", "Dover", "Schrodinger"]);
        assert_eq!(show("handoverdekiru"), without);
        assert_eq!(english_name_case("einstein"), Some("Einstein".to_string()));
        assert_eq!(english_name_case("Einstein"), None);
        assert_eq!(english_name_case("eins"), None);
        // Shift で打った名前 + 助詞は名前の後ろで かな に。名前の打ちかけ (Einst) は決めない
        assert_eq!(temp_ascii_return_with("Einsteinno", TEMP_ASCII_RULES), Some(8));
        assert_eq!(temp_ascii_return_with("Einst", TEMP_ASCII_RULES), None);
        ENGLISH_NAMES_FOR_TEST.with(|n| *n.borrow_mut() = None);
    }

    /// 2026-11-04 (仕事 19 の 3a): 子音の字＋語を小文字で打った所 (jri-gu = Jリーグ・bkyuu = B級) は字だけを英字にし、字の形は表の多い形に。
    /// 母音の字・数字のすぐ後ろ・字が後ろと音を作る所 (tsyatu)・線より少ない語は今のまま
    #[test]
    fn lowercase_initial_letter_words() {
        set_test_words(&["google", "test", "hello", "windows", "home", "game", "sushi", "python", "ken", "anki", "shop", "check", "think", "github", "youtube", "type", "main", "push", "chat", "two", "able", "tests", "login"]);
        set_test_initial_words(&[("jri-gu", 'J', 29325, 1.0), ("bkyuu", 'B', 4397, 0.999), ("xsenn", 'X', 5893, 1.0), ("xziku", 'x', 311, 0.6),
            ("tsyatu", 'T', 6576, 1.0), ("gmenn", 'G', 40, 1.0), ("amenn", 'A', 9646, 1.0)]);
        let finishing = |raw: &str| { FINISHING.set(true); let shown = show(raw); FINISHING.set(false); shown };
        assert_eq!(finishing("jri-gunosennshu"), "[j]ri-gunosennshu");
        assert_eq!(finishing("bkyuugurume"), "[b]kyuugurume");
        assert_eq!(finishing("kotosihaxsenndesu"), "kotosiha[x]senndesu");
        // 助詞でない かな のすぐ後ろ (yukkurixsenn)・助詞に見える綴りの英字のすぐ後ろ (cache の he)・tch の っ は見ない
        set_test_initial_words(&[("jri-gu", 'J', 29325, 1.0), ("bkyuu", 'B', 4397, 0.999), ("xsenn", 'X', 5893, 1.0), ("tchi", 'T', 500, 1.0)]);
        for raw in ["yukkurixsenndesu", "cachebkyuu", "itchiwosagasu"] {
            let shown = finishing(raw);
            assert!(!shown.contains("[x]") && !shown.contains("[b]") && !shown.contains("[t]"), "{raw}: {shown}");
        }
        assert_eq!(initial_word_case("j", "ri-gunosennshu"), Some("J"));
        assert_eq!(initial_word_case("x", "senn"), Some("X"));
        // 多い形の割合・回数が線より下の語 (xziku・gmenn)、母音の字 (amenn)、字が後ろと音を作る所 (tsyatu の ts)、数字のすぐ後ろは区切らない
        assert_eq!(initial_word_case("x", "ziku"), None);
        // nn の 2 つ目の n から語 (N + きょく) を探さない (bmennkyoku = B面 + きょく)
        set_test_initial_words(&[("jri-gu", 'J', 29325, 1.0), ("bkyuu", 'B', 4397, 0.999), ("xsenn", 'X', 5893, 1.0), ("xziku", 'x', 311, 0.6),
            ("tsyatu", 'T', 6576, 1.0), ("gmenn", 'G', 40, 1.0), ("amenn", 'A', 9646, 1.0), ("bmenn", 'B', 9510, 1.0), ("nkyoku", 'N', 150, 1.0)]);
        assert_eq!(finishing("bmennkyoku"), "[b]mennkyoku");
        for raw in ["xzikudesu", "gmenndesu", "amenndesu", "tsyatuwokau", "10bkyuu", "amennkyoku"] {
            assert!(!finishing(raw).contains(&format!("[{}]", raw.trim_start_matches(char::is_numeric).chars().next().unwrap())), "{raw}: {}", finishing(raw));
        }
        INITIAL_WORDS_FOR_TEST.with(|t| *t.borrow_mut() = None);
    }

    /// 2026-11-03 (仕事 10): 数学か物理をよく打つ分野に選んだ人は、数式を英字・半角の記号のまま入れる (式のあとのローマ字は かな)。ほかの人は今のまま
    #[test]
    fn math_expressions_stay_literal_for_math_typists() {
        MATH_LEVEL_FOR_TEST.set(Some(2));
        for (raw, expected) in [
            ("2e+1/tkana", "[2e+1/t]kana"),
            ("3x+1=0wotoku", "[3x+1=0]wotoku"),
            ("1/2wokeisansuru", "[1/2]wokeisansuru"),
            ("x=-1notoki", "[x=-1]notoki"),
            ("kotaehax+1desu", "kotaeha[x+1]desu"),
            ("(x+1)(x-1)wotenkai", "[(x+1)(x-1)]wotenkai"),
            ("x²+1/xnituite", "[x²+1/x]nituite"),
            // 演算子の無い並び・ローマ字の長音・語の間の / は数式にしない
            ("2ennkasegu", "2ennkasegu"),
            ("ra-mennwotaberu", "ra-mennwotaberu"),
            ("toukyou/oosaka", "toukyou/oosaka"),
            ("nedann+500enn", "nedann+500enn"),
            // 2026-11-04 (仕事 10b): 1 字で音になる母音のすぐ後ろが演算子なら、前が日本語でも変数。子音と組む母音 (kare の e) はかなのまま
            ("kotaehaa=3desu", "kotaeha[a=3]desu"),
            ("a=1notoki", "[a=1]notoki"),
            ("kare=3", "kare=3"),
            // 式の中と数のすぐ後ろの、読めない 2〜3 字の並びは変数のかけ算。読み切れる並び (akarui・oosaka) はかな
            ("f(x)=axtosuru", "[f(x)=ax]tosuru"),
            ("y=ax^2+bx+cnogurafu", "[y=ax^2+bx+c]nogurafu"),
            ("2ax+1=0", "[2ax+1=0]"),
            ("kotaehaax+bdesu", "kotaeha[ax+b]desu"),
            // 入力の終わりの演算子 (打っている途中の a=)。- と / は ー と ・ のことが多いので式にしない
            ("a=", "[a=]"),
            ("kotaehax=", "kotaeha[x=]"),
            ("f(x)=", "[f(x)=]"),
            ("ra-", "ra-"),
            ("toukyou/", "toukyou/"),
            ("sugoi^", "sugoi^"),
            // 綴りの頭の字 (xtu・mod) からかけ算にしない
            ("i/xtu/po/nn", "i/xtu/po/nn"),
            ("2^10mod7", "[2^10][mod]7"),
        ] {
            assert_eq!(show(raw), expected, "{raw}");
        }
        assert!(!show("x+akarui").contains("[x+a"), "{}", show("x+akarui"));
        // 入力の終わりでない並び (後ろにほかの並びが続く所) は、演算子で終わっても式にしない
        RUN_AT_END.set(false);
        assert!(!show("a=").contains("[a="), "{}", show("a="));
        RUN_AT_END.set(true);
        // 関数名の今の動きは同じ (関数名を先に見る)
        assert!(show("sin2x+1").starts_with("[sin]2[x]"), "{}", show("sin2x+1"));
        MATH_LEVEL_FOR_TEST.set(Some(1));
        assert!(!show("2e+1/tkana").contains("[2e"), "{}", show("2e+1/tkana"));
        MATH_LEVEL_FOR_TEST.set(None);
    }

    #[test]
    fn z_symbol_shortcuts_stay_romaji() {
        // 2026-11-06: z ＋ . , / - [ ] (Mozc と同じ … ‥ ・ 〜 『 』)。z も記号もローマ字の側 (変換サーバーのローマ字の表で字にする)
        let shape = |raw: &str| segment_finishing(raw).iter().map(|t| format!("{}{}", if t.kind == TokenKind::English { "E:" } else { "R:" }, t.raw)).collect::<Vec<_>>().join(" ");
        for (raw, expected) in [("z.", "R:z R:."), ("z,", "R:z R:,"), ("z/", "R:z R:/"), ("z-", "R:z R:-"), ("z[", "R:z R:["), ("z]", "R:z R:]")] {
            assert_eq!(shape(raw), expected, "{raw}");
        }
        assert!(shape("korez.").ends_with("R:z R:."), "{}", shape("korez."));
        assert!(shape("sorede z.").ends_with("R:z R:."));
        // z で始まるローマ字・英単語と、z の前がローマ字として読めない英単語 (jazz・fizz) は今までどおり
        // (quiz のように z の前が読める英単語は、本物の表では英単語の表の語なので今までどおり。試験の表には無い)
        for raw in ["zu", "zehi", "zero", "jazz.", "fizz,"] {
            assert!(!shape(raw).contains("R:z R:"), "{raw}: {}", shape(raw));
        }
        assert_eq!(shape("zh"), "R:z R:h");
    }

    /// 2026-11-05 (仕事 22 の 1): 数字・英字の語のすぐ後ろの / は半角の / (英字の並び)。かなのあと・頭の / は今までどおり ・ (ローマ字の側)。
    /// 数字のすぐ後ろの . に拡張子が続けば (IMG_0001.JPG)、. と拡張子は英字のまま
    #[test]
    fn slash_and_period_after_digits_and_latin_stay_half_width() {
        set_test_words(&["google", "test", "hello", "windows", "home", "game", "sushi", "python", "ken", "anki", "shop", "check", "think", "github", "youtube", "type", "main", "push", "chat", "two", "able", "tests", "login"]);
        for (raw, expected) in [
            ("1/2", "1[/]2"),
            ("11/5nikaigi", "11[/]5nikaigi"),
            ("24/7", "24[/]7"),
            ("1/2nennsei", "1[/]2nennsei"),
            // 略語・大文字 1 字のあとは ・ のまま (TCP/IP は変換サーバーが組の表で / に戻す)
            ("TCP/IP", "[TCP]/[IP]"),
            ("jonn/F/kenedhi", "jonn/[F]/kenedhi"),
            ("github/main", "[github][/][main]"),
            ("toukyou/oosaka", "toukyou/oosaka"),
            ("kokugo/suugaku/eigo", "kokugo/suugaku/eigo"),
            ("/", "/"),
        ] {
            assert_eq!(show(raw), expected, "{raw}");
        }
        assert!(show("IMG_0001.JPG").ends_with("0001[.JPG]"), "{}", show("IMG_0001.JPG"));
        assert!(show("syasinn0001.jpgwookuru").contains("0001[.jpg]wookuru"), "{}", show("syasinn0001.jpgwookuru"));
        // 数字のあとの . に数字が続けば今までどおり小数点。文の終わりの 。 (100.) は 。 のまま
        assert_eq!(show("2.5"), "2[.]5");
        assert_eq!(show("goukeiha100."), "goukeiha100.");
        // 足した拡張子 (mp3) では、ローマ字の語の中の英単語 (mounerune の rune) をファイル名の頭にしない
        assert!(!show("mounerune.mp3haasukiku").contains("rune.mp3"), "{}", show("mounerune.mp3haasukiku"));
        // (仕事 22 の 2) かなのすぐ後ろの . に続く小文字の拡張子は、拡張子だけ英字 (. は 。 のまま。資料.pdf か 〜だよ。PDF かは変換サーバーが決める)
        assert_eq!(show("siryou.pdfha"), "siryou.[pdf]ha");
        assert_eq!(show("koregamatomedayo.pdfhakonoforuda"), "koregamatomedayo.[pdf]hakonoforuda");
        assert_eq!(show("gijiroku.docx"), "gijiroku.[docx]");
        assert!(kana_dot_extension("siryou.", "pdf") && !kana_dot_extension("siryou.", "PDF") && !kana_dot_extension("siryou", "pdf"));
        // 読める並び (sorede.gohann) は今までどおり
        assert_eq!(show("sorede.gohannwotaberu"), "sorede.gohannwotaberu");
    }

    /// 2026-11-05 (仕事 28 の 1): / と . の打ち分けの設定。いつも ・ か 。 (22 の前の動き)・いつも半角の / か .
    #[test]
    fn slash_and_period_key_settings() {
        set_test_words(&["google", "test", "hello", "windows", "home", "game", "sushi", "python", "ken", "anki", "shop", "check", "think", "github", "youtube", "type", "main", "push", "chat", "two", "able", "tests", "login"]);
        KEY_FORMS_FOR_TEST.set(Some((KeyForm::Japanese, KeyForm::Japanese)));
        assert_eq!(show("1/2"), "1/2");
        assert_eq!(show("github/main").matches("[/]").count(), 0, "{}", show("github/main"));
        assert!(!show("syasinn0001.jpgwookuru").contains("[.jpg]"), "{}", show("syasinn0001.jpgwookuru"));
        assert_eq!(show("2.5"), "2[.]5");
        KEY_FORMS_FOR_TEST.set(Some((KeyForm::Latin, KeyForm::Latin)));
        assert_eq!(show("kokugo/suugaku"), "kokugo[/]suugaku");
        assert_eq!(show("sounanda."), "sounanda[.]");
        KEY_FORMS_FOR_TEST.set(Some((KeyForm::Auto, KeyForm::Auto)));
        assert_eq!(show("1/2"), "1[/]2");
        assert_eq!(show("kokugo/suugaku"), "kokugo/suugaku");
        KEY_FORMS_FOR_TEST.set(None);
    }

    /// 2026-10-31: 数字のあとの 2 字以上の単位は、後ろが母音で始まる語でも単位 (5kgizyou = 5kg以上)。かなのすぐ後ろの単位は前の音を巻き込まない
    /// (sonnnakgdesu = そんな kg です)。読める単位 (5pa-sento の pa = ぱ) と、1 字短い単位でも読める並び (10mmade = 10m まで) は今までどおり
    #[test]
    fn unit_case_forms_after_numbers() {
        // 2026-12-05: 数字のすぐ後ろに小文字で打った単位の形 (単位の表)
        assert_eq!(unit_case_after_number("gb"), Some("GB"));
        assert_eq!(unit_case_after_number("mah"), Some("mAh"));
        assert_eq!(unit_case_after_number("khz"), Some("kHz"));
        // 大文字を交ぜて打った単位・表に無い単位 (形の替わらない kbps・1 字の m・意味の替わる mw) は無い
        assert_eq!(unit_case_after_number("Gb"), None);
        assert_eq!(unit_case_after_number("kbps"), None);
        assert_eq!(unit_case_after_number("m"), None);
        assert_eq!(unit_case_after_number("mw"), None);
    }

    #[test]
    fn units_after_numbers_and_kana() {
        set_test_words(&["google", "test", "hello", "windows", "home", "game", "sushi", "python", "ken", "anki", "shop", "check", "think", "github", "youtube", "type", "main", "push", "chat", "two", "able", "tests", "login"]);
        let finishing = |raw: &str| { FINISHING.set(true); let shown = show(raw); FINISHING.set(false); shown };
        assert_eq!(finishing("5kgizyou"), "5[kg]izyou");
        assert_eq!(finishing("30bpmika"), "30[bpm]ika");
        assert_eq!(finishing("2mmizyou"), "2[mm]izyou");
        assert_eq!(finishing("100kmuenitobu"), "100[km]uenitobu");
        assert_eq!(finishing("1000hpaika"), "1000[hpa]ika");
        assert_eq!(finishing("60hzmataha50hz"), "60[hz]mataha50[hz]");
        assert_eq!(finishing("sonnnakgdesu"), "sonnna[kg]desu");
        assert_eq!(finishing("saitekiphdesu"), "saiteki[ph]desu");
        assert_ne!(finishing("10mmade"), "10[mm]ade");
        // 2026-12-05: μ を u で打つ単位は、並び全体がかなとして読めるなら単位にしない (数字のあとに う・うご… を打つ)。
        // 入力の終わり・記号の前・助詞と単位の後ろによく来る語の前と、かなとして読めない並び (ugwo) は今までどおり単位
        assert_eq!(show("907u"), "907u");
        assert_eq!(finishing("907uta"), "907uta");
        assert_eq!(finishing("4ugai"), "4ugai");
        assert_eq!(show("3umaku"), "3umaku");
        assert_eq!(finishing("35ug"), "35[ug]");
        assert_eq!(show("35ug"), "35[ug]");
        assert_eq!(finishing("64um"), "64[um]");
        assert_eq!(finishing("35ugno"), "35[ug]no");
        assert_eq!(finishing("35ugwo"), "35[ug]wo");
        assert_eq!(finishing("35ugizyou"), "35[ug]izyou");
        assert_eq!(finishing("82umol"), "82[umol]");
        assert!(!finishing("5pa-sento").contains("[pa]"));
        // 表に無い略語の一部の 2 字 (nmr の nm・ims の ms・aml の ml)、母音の抜け (kdasai の kda)・綴りの途中 (compare の mpa・mshita の ms・
        // kigengire の ng) は単位にしない
        for (raw, unit) in [("okuseihanmrwomotiiru", "[nm]"), ("imshakaisou", "[ms]"), ("amldehatyuu", "[ml]"), ("kinnkyuumrigaokonaeru", "[um]"),
            ("mitekdasai", "[kda]"), ("ottemshita", "[ms]"), ("kigengirere", "[ng]"), ("korewocompareshite", "[mpa]"), ("tekban", "[kb]"), ("2Gbai", "[Gb]")] {
            assert!(!finishing(raw).contains(unit), "{raw}: {}", finishing(raw));
        }
        // 2026-12-05 (単位の表記): 単位の表に足した単位も、数字のすぐ後ろで単位として区切る (前は 7250 + ま + h・7193 + p + b)
        assert_eq!(finishing("7250mahde"), "7250[mah]de");
        assert_eq!(finishing("7193pbno"), "7193[pb]no");
        assert_eq!(finishing("480whno"), "480[wh]no");
        assert_eq!(finishing("12kwhka"), "12[kwh]ka");
    }

    /// 2026-10-31: 化学・生物・地学を選んだ人は、小文字で打った数を含む化学式 (co2・h2o・caco3) を英字に。読める固まり 1 つと数
    /// (no2 = の2・ba2)、単位 (80km)、日本語は今までどおり。選んでいない人は変わらない
    #[test]
    fn chemical_formulas_when_chemistry_is_focused() {
        set_test_words(&["google", "test", "hello", "windows", "home", "game", "sushi", "python", "ken", "anki", "shop", "check", "think", "github", "youtube", "type", "main", "push", "chat", "two", "able", "tests", "login"]);
        let finishing = |raw: &str| { FINISHING.set(true); let shown = show(raw); FINISHING.set(false); shown };
        let cases = ["taikichuunoco2noudo", "h2owodenkibunkaisuru", "caco3wokanetusuru",
            "dai1no2", "ba2kai", "sonohonhaomosiroi", "korehaatarasii", "kakuninnsite", "tanaka", "80kmmade", "11mnoitikara", "hagpsgaugokanai"];
        CHEM_FOCUS_FOR_TEST.set(Some(false));
        let before: Vec<String> = cases.iter().map(|raw| finishing(raw)).collect();
        CHEM_FOCUS_FOR_TEST.set(Some(true));
        assert_eq!(finishing("taikichuunoco2noudo"), "taikichuuno[co]2noudo");
        assert_eq!(finishing("h2owodenkibunkaisuru"), "[h]2[o]wodenkibunkaisuru");
        assert_eq!(finishing("caco3wokanetusuru"), "[caco]3wokanetusuru");
        for (raw, b) in cases.iter().zip(&before).skip(3) { assert_eq!(&finishing(raw), b, "{raw}"); }
        CHEM_FOCUS_FOR_TEST.set(None);
    }

    /// 2026-11-01: 分野の略語の表は 1 行 1 語。説明 (#)・空行・数字を含む語・1 字の語は読まない
    #[test]
    fn domain_abbreviation_lines() {
        let parsed = parse_abbreviations("\u{feff}# 医学の略語\r\nmRNA\r\n\r\nNSAIDs\r\nHbA1c\r\nX\r\n  DBMS  \r\n");
        assert_eq!(parsed, [("mrna".to_string(), "mRNA".to_string()), ("nsaids".into(), "NSAIDs".into()), ("dbms".into(), "DBMS".into())]);
    }

    /// 2026-10-31: 入力の頭・記号や数字のあとで打った zh・zl などは矢印のまま。後ろを打ち進めても [zh] に戻さない (← こうしん)。
    /// 英字・読めない字のあとの z + h は今までどおり (かなのあとは arrows_after_kana_are_arrows)
    #[test]
    fn arrows_at_the_head_stay_arrows() {
        set_test_words(&["google", "test", "hello", "windows", "home", "game", "sushi", "python", "ken", "anki", "shop", "check", "think", "github", "youtube", "type", "main", "push", "chat", "two", "able", "tests", "login"]);
        for raw in ["zhkousin", "zlsusumu", "zjsita", "a,zhkousin", "1zl2", "zhnoatai"] {
            let tokens = segment_with(raw, STANDARD);
            assert!(tokens.iter().all(|t| t.kind == TokenKind::Romaji), "{raw}: {tokens:?}");
        }
        assert_eq!(show("zh"), "zh");
        assert_eq!(show("xzk"), "xzk");
    }

    /// かなのすぐ後ろ (母音・ん のあと) の zh・zj・zk・zl も矢印の綴り (ローマ字の側の 1 つの区切り)。前は子音の並びの英字 [zl] になり、
    /// 単独では出る矢印が、かなに続けて打つと zl のまま残っていた。表の語がその z を含むときは今までどおり
    #[test]
    fn arrows_after_kana_are_arrows() {
        set_test_words(&["google", "test", "hello", "windows", "home", "game", "sushi", "python", "ken", "anki", "shop", "check", "think", "github", "youtube", "type", "main", "push", "chat", "two", "able", "tests", "login"]);
        let finishing = |raw: &str| { FINISHING.set(true); let shown = show(raw); FINISHING.set(false); shown };
        let arrow = |raw: &str| segment_with(raw, STANDARD).iter().any(|t| t.kind == TokenKind::Romaji && is_arrow_spelling(t.raw.as_bytes()));
        // 打っている途中も、打ち終えたときも、後ろを打ち進めても同じ (どの区切りもローマ字の側)
        for raw in ["migizl", "uezk", "sitazj", "nisizh", "honnzl", "kanzl", "korezhkousin", "ekizlmati", "migizlakarui"] {
            assert_eq!(show(raw), raw, "{raw}");
            assert_eq!(finishing(raw), raw, "{raw} (finishing)");
            assert!(arrow(raw), "{raw}");
        }
        // 矢印は 1 つの区切り (z だけが読めない子音として残らない。母音の抜けの直しの候補にしない)
        let tokens = segment_with("migizl", STANDARD);
        assert_eq!(tokens.last().map(|t| (t.raw.as_str(), t.kind.clone())), Some(("zl", TokenKind::Romaji)));
        assert_eq!(vowel_repairs(&segment_finishing("migizlsusumu"), true), vec![]);
        assert_eq!(vowel_repairs(&segment_finishing("migizkmodoru"), true), vec![]);
        // 矢印の 2 字目が後ろの母音と音になる形 (zk + u) は、z のあとの母音の抜けの候補を今までどおり出す
        assert_eq!(vowel_repairs(&segment_finishing("mikazkuda"), true).iter().map(|&(at, _)| at).collect::<HashSet<_>>(), [5].into_iter().collect());
        // どれかの表の語がその z を含むとき (z で終わる語 + は行・か行、z をまたぐ語) は矢印の綴りにしない (固有名詞の表は区切りの値に入らない)
        set_test_english_names(&["Sanchez", "Suzhou", "Kinzhal"]);
        for raw in ["sanchezha", "sanchezkara", "konosanchezha", "suzhou", "suzhouni", "kinzhalwo"] {
            assert!(!arrow(raw), "{raw}: {}", show(raw));
        }
        // 表に無ければ矢印 (同じ並びを表なしで)
        set_test_english_names(&["Einstein"]);
        assert!(arrow("suzhouni"));
        // 英字の語・読めない字・促音の z のすぐ後ろは今までどおり (矢印にしない)
        for raw in ["githubzl", "xzk", "mizzle", "testzh"] {
            assert!(!arrow(raw), "{raw}: {}", show(raw));
        }
        assert_eq!(show("xzk"), "xzk");
    }

    /// 2026-10-25: 「botで」がうまく打てない。bot は文脈用の表にしか無く、bot + を が ぼ + two になっていた。
    /// 入力の終わりで同点なら、前から始まる英単語 + 助詞 (chat + を) を、かなのあとの英単語 (ちゃ + two) より選ぶ
    #[test]
    fn context_words_and_particles_after_english() {
        set_test_words(&["google", "test", "hello", "windows", "home", "game", "sushi", "python", "ken", "anki", "shop", "check", "think", "github", "youtube", "type", "main", "push", "chat", "two", "able", "tests", "login"]);
        assert_eq!(show("chatwo"), "[chat]wo");
        // 2026-10-28: 社名・製品名の表にしか無い語は、語の切れ目に収まれば 1 語 (頭の英単語 able + ローマ字 ton と同点だった)。語の途中では使わない
        assert_eq!(show("ableton"), "[ableton]");
        assert_eq!(show("korehaabletondesu"), "koreha[ableton]desu");
        assert_eq!(show("abletonnopasokon"), "[ableton]nopasokon");
        // 2026-10-29: 英単語のすぐ後ろの促音は、その子音を足すと表の語になるとき (test + s = tests) だけ 1 点高く。test + って は今のまま
        assert_eq!(show("testssitekara"), "[tests]sitekara");
        assert_eq!(show("testtte"), "[test]tte");
        assert_eq!(show("chattteiu"), "[chat]tteiu");
        assert_eq!(sokuon_repairs("chattteiu"), Vec::<usize>::new());
        assert_eq!(show("shopppoi"), "[shop]ppoi");
        assert_eq!(sokuon_repairs("shopppoi"), Vec::<usize>::new());
        // 2026-10-29: 守っている l・x の小書きから始まる表の英単語が語の切れ目まで届くなら英単語 (の + ぉ + ぎん にしない)。
        // わざと打った のぉ・どぉ・はぁ (文の終わり・次の音が続く・助詞の前でも英単語に届かない) は守る
        assert_eq!(show("konosaitonologingamenn"), "konosaitono[login]gamenn");
        assert_eq!(show("nologin"), "no[login]");
        for raw in ["sounanolo", "dolo", "sorehala", "nolodesu", "dolonaka", "halano"] { assert_eq!(show(raw), raw, "{raw}"); }
        // 2026-10-31: 切れ目の後ろは、次の表の英単語の手前まで読めればよい (同じ入力の後ろに英単語があると、login・linux が
        // の + ぉ + ぎん・ぃ + ぬ + x のままだった。報告の文: …nilinuxnozeizyakuseidecriticalna…)。わざと打った のぉ は今までどおり
        assert_eq!(show("konosaitonologingamenndetestsuru"), "konosaitono[login]gamennde[test]suru");
        assert_eq!(show("nologinnotestwosuru"), "no[login]no[test]wosuru");
        assert_eq!(show("sounanolodetest"), "sounanolode[test]");
        if is_lexicon_word("linux") && is_lexicon_word("critical") {
            assert_eq!(show("nilinuxnozeizyakuseidecriticalnayatu"), "ni[linux]nozeizyakuseide[critical]nayatu");
        }
        assert_eq!(show("chatwosuru"), "[chat]wosuru");
        assert_eq!(show("botwo"), "[bot]wo");
        assert_eq!(show("botwotukuru"), "[bot]wotukuru");
        assert_eq!(show("korehabotwo"), "koreha[bot]wo");
        assert_eq!(show("botde"), "[bot]de");
        // 打っている途中の bot の t は打ちかけ。日本語の ぼたん・没・ぼっち・ボトル・ぼっと は崩さない
        for raw in ["bot", "botan", "botsu", "botu", "botti", "botoru", "bottomu", "botto", "bottosuru"] {
            assert_eq!(show(raw), raw, "{raw}");
        }
        // 英単語のすぐ後ろ・語の途中では使わない
        assert_eq!(show("twobot"), "[two]bot");
    }

    /// 2026-12-26: 文脈用の表の語 (bot) を、助詞でない かな の語の後ろでも英字にする。語が短い語 + 助詞とも読めるとき (botha = bot + は) は、
    /// 日本語の文の中で多く書かれるほうを、入力の終わりで選ぶ
    /// 2026-12-26: 先頭の英単語と、すぐ後ろの日本語の境目。語の終わりの子音を っ と読んで、短いほうの英単語で切らない
    #[test]
    fn leading_english_word_keeps_its_last_consonant() {
        set_test_words(&["google", "test", "hello", "windows", "home", "game", "sushi", "python", "ken", "anki", "shop", "check", "think", "github", "youtube", "type", "main", "push", "chat", "two", "able", "tests", "login"]);
        let done = |raw: &str| segment_finishing(raw).iter().map(|t| if t.kind == TokenKind::English { format!("[{}]", t.raw) } else { t.raw.clone() }).collect::<String>();
        for run in [&show as &dyn Fn(&str) -> String, &done] {
            assert_eq!(run("basketteburu"), "[basket]teburu");
            assert_eq!(run("baskettonegi"), "[basket]tonegi");
            // 短いほうの語で終わる形と、かなだけで読める形は今までどおり
            assert_eq!(run("basksuru"), "[bask]suru");
            assert_eq!(run("basuketto"), "basuketto");
        }
        // 見直すと 2 つ目の英単語がかなに読めて句に見えなくなる列は、見直す前の区切りの句を使う
        let _phrases = set_test_phrases(&["fresh tea"]);
        assert!(has_finishing_phrase("freshteawo"));
        assert_eq!(finishing_phrases("freshteawo").0.iter().filter(|t| t.kind == TokenKind::English).map(|t| t.raw.as_str()).collect::<Vec<_>>(), ["fresh", "tea"]);
        // 見直しを止めた間に落ちても、次の列では見直す
        let _ = std::panic::catch_unwind(|| without_leading_repair(|| panic!("途中で落ちた")));
        assert!(LEADING_REPAIR.get());
    }

    #[test]
    fn context_words_after_kana_words() {
        set_test_words(&["google", "test", "hello", "windows", "home", "game", "sushi", "python", "ken", "anki", "shop", "check", "think", "github", "youtube", "type", "main", "push", "chat", "two", "able", "tests", "login"]);
        let done = |raw: &str| segment_finishing(raw).iter().map(|t| if t.kind == TokenKind::English { format!("[{}]", t.raw) } else { t.raw.clone() }).collect::<String>();
        // 打っている途中と打ち終えたときの両方で
        for run in [&show as &dyn Fn(&str) -> String, &done] {
            // 入力の終わりの は・を
            assert_eq!(run("sorehabotha"), "soreha[bot]ha");
            assert_eq!(run("hirottabotha"), "hirotta[bot]ha");
            assert_eq!(run("numanobotwo"), "numano[bot]wo");
            // い形容詞・動詞・な・から の後ろ
            assert_eq!(run("wabishiibotwonaderu"), "wabishii[bot]wonaderu");
            assert_eq!(run("hirottabotganemuru"), "hirotta[bot]ganemuru");
            assert_eq!(run("sizukanabotgaaru"), "sizukana[bot]gaaru");
            assert_eq!(run("hiroikarabotwonaderu"), "hiroikara[bot]wonaderu");
            // 語が巻き込む音まで日本語の語 (静かな) なら、その音は語に入れない
            assert_eq!(run("sizukanatwomoaru"), "sizukana[two]moaru");
            // 2 字の略語 + 助詞で終わる形と、い形容詞の後ろ
            assert_eq!(run("hiroikarapcha"), "hiroikara[pc]ha");
            assert_eq!(run("numanopcha"), "numano[pc]ha");
            assert_eq!(run("kewashiipchaomoi"), "kewashii[pc]haomoi");
        }
        // 長いほうだけを打ったときは長いほうのまま
        assert_eq!(done("botha"), "[botha]");
        // かな 1 音の後ろと、日本語の語の頭 (ぼたん・ぼっと・没) は今までどおり。最後の t が打ちかけかもしれない形も かな のまま
        for raw in ["akaibotan", "sirobotan", "hirottabotu", "hirottabotto", "hirottabot"] {
            assert_eq!(show(raw), raw, "{raw}");
            assert_eq!(done(raw), raw, "{raw}");
        }
    }

    /// 2026-12-26: 助詞でない かな の後ろで英字にする語の線 (日本語の文の中の回数) と、い形容詞の終わりの い の見分け
    #[test]
    fn words_often_written_in_japanese_text() {
        assert!(written_in_japanese("bot") && written_in_japanese("app"));
        assert!(!written_in_japanese("botha"));
        assert!(sorted_table_count(LATIN_JA, "bot") > sorted_table_count(LATIN_JA, "botha"));
        let tail = |w: &str| adjective_tail(w, w.len() - 1);
        for w in ["wabishii", "kewasii", "hiroi", "numahahiroi"] { assert!(tail(w), "{w}"); }
        for w in ["ki", "nai", "kii", "numani"] { assert!(!tail(w), "{w}"); }
    }

    #[test]
    fn unreadable_joins_the_english_word() {
        set_test_words(&["google", "test", "hello", "windows", "home", "game", "sushi", "python", "ken", "anki", "shop", "check", "think", "github", "youtube", "type", "main", "push", "chat", "two", "able", "tests", "login"]);
        assert_eq!(show("keltype"), "[keltype]");
        assert_eq!(show("korehakeltype"), "koreha[keltype]");
        assert_eq!(show("keltypette"), "[keltype]tte");
    }

    #[test]
    fn latin_mode_words() {
        set_test_words(&["google", "test", "hello", "windows", "home", "game", "sushi", "python", "ken", "anki", "shop", "check", "think", "github", "youtube", "type", "main", "push", "chat", "two", "able", "tests", "login"]);
        assert!(reads_as_romaji("sekai"));
        assert!(!reads_as_romaji("keltype"));
        assert!(!note_latin_word("sekai"));
        assert!(note_latin_word("zxqw"));
        assert!(!session_english("sekai"));
        assert_eq!(show("zxqwnituite"), "[zxqw]nituite");
    }

    #[test]
    fn abbreviations() {
        set_test_words(&["google", "test", "hello", "windows", "home", "game", "sushi", "python", "ken", "anki", "shop", "check", "think", "github", "youtube", "type", "main", "push", "chat", "two", "able", "tests", "login"]);
        assert_eq!(show("ex."), "[ex.]");
        assert_eq!(show("korehaex.wsl"), "koreha[ex.]wsl");
        assert_eq!(show("e.g.kore"), "[e.g.]kore");
        assert_eq!(show("suimin."), "suimin.");
        assert_eq!(show("sorehano."), "sorehano.");
        assert_eq!(show("etc."), "[etc.]");
    }

    #[test]
    fn accented_words() {
        set_test_words(&["google", "test", "hello", "windows", "home", "game", "sushi", "python", "ken", "anki", "shop", "check", "think", "github", "youtube", "type", "main", "push", "chat", "two", "able", "tests", "login"]);
        assert_eq!(show("España"), "[España]");
        assert_eq!(show("kafe.café"), "kafe.[café]");
        assert_eq!(show("caféde"), "[caféde]");
    }

    /// 2026-12-05: 英語の文の中で句読点や / とつながったまま 1 つの語になった並びは、英字の部分ごとに表の表記に (自作の例。表は試験の中で渡す)
    #[test]
    fn canonical_case_parts_inside_punctuated_sentence_words() {
        let table = |w: &str| match w { "graphql" => Some("GraphQL"), "gitlab" => Some("GitLab"), "webassembly" => Some("WebAssembly"), "powershell" => Some("PowerShell"), _ => None };
        let parts = |t: &str| canonical_case_parts_with(t, table, |_| false);
        assert_eq!(parts("graphql/gitlab").as_deref(), Some("GraphQL/GitLab"));
        assert_eq!(parts("(webassembly,").as_deref(), Some("(WebAssembly,"));
        assert_eq!(parts("powershell.").as_deref(), Some("PowerShell."));
        // 句読点の無い語 (表記直しの表の道に任せる)・表に無い語・メール・URL・ファイルの名前・パス・識別子・語の中の ' は替えない
        assert_eq!(parts("gitlab"), None);
        assert_eq!(parts("lemon/orange"), None);
        assert_eq!(parts("gitlab.io"), None);
        assert_eq!(parts("help@gitlab.io"), None);
        assert_eq!(parts("ftp://gitlab"), None);
        assert_eq!(parts("/usr/gitlab"), None);
        assert_eq!(parts("my_gitlab"), None);
        assert_eq!(parts("notes.md"), None);
        assert_eq!(parts("graphql's"), None);
        // 2026-12-05: 英字の語が 2 つ以上の並びでは、ふつうの英単語は表の表記にしない。1 語だけの並びは句読点の無い語と同じく替える (自作の語)
        let table2 = |w: &str| match w { "trevlin" => Some("Trevlin"), "gitlab" => Some("GitLab"), _ => None };
        let parts2 = |t: &str| canonical_case_parts_with(t, table2, |w| w == "trevlin");
        assert_eq!(parts2("blue trevlin, plumbo."), None);
        assert_eq!(parts2("trevlin,").as_deref(), Some("Trevlin,"));
        assert_eq!(parts2("trevlin/gitlab").as_deref(), Some("trevlin/GitLab"));
    }

    #[test]
    fn english_sentence_words() {
        set_test_words(&["google", "test", "hello", "windows", "home", "game", "sushi", "python", "ken", "anki", "shop", "check", "think", "github", "youtube", "type", "main", "push", "chat", "two", "able", "tests", "login"]);
        set_english_sentence(true);
        assert_eq!(show("by"), "[by]");
        assert_eq!(show("we"), "[we]");
        assert_eq!(show("check"), "[check]");
        assert_eq!(show("sarerunoha"), "sarerunoha");
        assert_eq!(show("checkhadouiuimi"), "[check]hadouiuimi");
        set_english_sentence(false);
        assert_eq!(show("we"), "we");
    }

    #[test]
    fn sentence_bias_scores_choices_and_resets_on_japanese() {
        set_english_sentence(false);
        assert_eq!(SENTENCE.get(), 0);
        note_sentence_commit(true, true, false);
        assert_eq!(SENTENCE.get(), 4);
        note_sentence_commit(true, false, true);
        assert_eq!(SENTENCE.get(), 6);
        note_sentence_commit(false, false, false);
        assert_eq!(SENTENCE.get(), -4);
        assert!(!in_english_sentence());
        note_sentence_commit(true, false, true);
        assert_eq!(SENTENCE.get(), 2);
        set_english_sentence(false);
        assert!(!in_english_sentence());
    }

    #[test]
    fn sentence_context_handles_short_words_contractions_and_punctuation() {
        set_test_words(&["google", "test", "hello", "windows", "home", "game", "sushi", "python", "ken", "anki", "shop", "check", "think", "github", "youtube", "type", "main", "push", "chat", "two", "able", "tests", "login"]);
        note_sentence_commit(true, true, false);
        for raw in ["in", "to", "no", "on", "I'm", "we're", "he's", "it's", "we'll", "I'd", "isn't", "home.", "hello!", "home-game", "home 2.5", "home,", "(home)"] {
            assert!(sentence_word(raw, STANDARD), "{raw}");
            assert_eq!(segment(raw), vec![Token { raw: raw.into(), kind: TokenKind::English }], "{raw}");
        }
        for raw in ["sarerunoha", "koreha", "checkhadouiuimi", "home.nihongo", "nihongo!", "'nihongo'", "日本語"] {
            assert!(!sentence_word(raw, STANDARD), "{raw}");
        }
        assert!(sentence_word("hom", STANDARD));
        assert!(sentence_word("qxjv", STANDARD));
        set_english_sentence(true);
        assert!(!sentence_word("qxjv", STANDARD));
        note_sentence_commit(true, true, false);
        FINISHING.set(true);
        assert!(!sentence_word("hom", STANDARD));
        FINISHING.set(false);
        set_english_sentence(false);
        assert_eq!(show("home"), "home");
    }

    #[test]
    fn comma_and_period_after_english_follow_the_sentence_language() {
        set_test_words(&["google", "test", "hello", "windows", "home", "game", "sushi", "python", "ken", "anki", "shop", "check", "think", "github", "youtube", "type", "main", "push", "chat", "two", "able", "tests", "login"]);
        let shown = |raw: &str| segment(raw).iter().map(|t| match t.kind {
            TokenKind::English => format!("[{}]", t.raw),
            TokenKind::Romaji => t.raw.clone(),
        }).collect::<String>();
        note_commit(None);
        set_text_before(Some(("", true)));
        assert_eq!(shown("github, youtube."), "[github][,] [youtube][.]");
        // すぐ後ろに字が続く , は日本語の 、 の打ち方 (英語ならコンマの後ろに空白を入れる)
        assert_eq!(shown("github,youtube."), "[github],[youtube].");
        // 同じ文に日本語があれば 、 。 のまま (明日はhtml、)。後ろに打ち足した日本語でも
        assert_eq!(shown("ashitahagithub,"), "ashitaha[github],");
        assert_eq!(shown("github,youtubegaii."), "[github],[youtube]gaii.");
        // 文が変われば別に決める (日本語の文のあとの英語の文)
        assert_eq!(shown("koreha.hello, github."), "koreha.[hello][,] [github][.]");
        // 前の文字列: 文の始まりまでに日本語があれば日本語の文 (今日はGitHub Actions、)
        set_text_before(Some(("今日はGitHub ", false)));
        assert_eq!(shown("github,"), "[github],");
        set_text_before(Some(("晴れ。", false)));
        assert_eq!(shown("github,"), "[github][,]");
        set_text_before(Some(("I like GitHub ", true)));
        assert_eq!(shown("github,"), "[github][,]");
        // 読めない・届かないときは、確定した文字列から見た状態で
        note_commit(Some("今日は"));
        note_commit(Some("GitHub"));
        set_text_before(None);
        assert_eq!(shown("github,"), "[github],");
        set_text_before(Some(("GitHub ", false)));
        assert_eq!(shown("github,"), "[github],");
        note_commit(Some("です。"));
        set_text_before(None);
        assert_eq!(shown("github,"), "[github][,]");
        note_commit(None);
        set_text_before(None);
        assert_eq!(shown("github,"), "[github][,]");
        // 英語の文に混ざるローマ字で読める語・日本語の語では日本語の文としない
        set_text_before(Some(("", true)));
        assert!(shown("think python, ramen, ken.").starts_with("[think] [python][,] ramen"), "{}", shown("think python, ramen, ken."));
        // 「 」 の中は別の文。英字の語にはさまれた . はピリオド
        assert_eq!(shown("kareha[Hello, github.]toitta."), "kareha[[Hello][,] [github][.]]toitta.");
        assert_eq!(shown("saitohagithub.youtubedesu."), "saitoha[github][.][youtube]desu.");
        // 日本語の文に空白を入れて打っても、は で終わる語があれば日本語の文
        assert_eq!(shown("kyouha github,youtube wo miru."), "kyouha [github],[youtube] wo miru.");
        // メモ: のあとは新しい文
        set_text_before(Some(("メモ: ", true)));
        assert_eq!(shown("github,"), "[github][,]");
        // かなの後ろは今までどおり
        set_text_before(Some(("", true)));
        assert_eq!(shown("sushi,"), "sushi,");
    }

    #[test]
    fn hyphen_after_english() {
        set_test_words(&["google", "test", "hello", "windows", "home", "game", "sushi", "python", "ken", "anki", "shop", "check", "think", "github", "youtube", "type", "main", "push", "chat", "two", "able", "tests", "login"]);
        assert_eq!(show("test-desu"), "[test][-]desu");
        assert_eq!(show("ra-men"), "ra-men");
    }

    #[test]
    fn decimal_point() {
        set_test_words(&["google", "test", "hello", "windows", "home", "game", "sushi", "python", "ken", "anki", "shop", "check", "think", "github", "youtube", "type", "main", "push", "chat", "two", "able", "tests", "login"]);
        assert_eq!(show("python3.12"), "[python]3[.]12");
        assert_eq!(show("kotaeha2."), "kotaeha2.");
        assert_eq!(show("1,000enn"), "1[,]000enn");
        assert_eq!(show("1,00enn"), "1,00enn");
        // 2026-11-26: 数字のすぐ後ろの - と + は半角 (イオンの電荷・範囲・型番)。後ろにかなが続いても長音にしない
        assert_eq!(show("SO42-gahukumu"), "[SO]42[-]gahukumu");
        // (試験の語の表では Fe が 1 語にならないので、記号の所だけ見る)
        assert!(show("Fe3+ga").ends_with("3[+]ga"), "{}", show("Fe3+ga"));
        assert_eq!(show("3-5ji"), "3[-]5ji");
        assert_eq!(show("A4-saizu"), "[A]4[-]saizu");
        // 英字の側に読めた母音で終わる短い語 + - は、後ろが英単語でなければ長音。表の語があるときだけ
        if is_word("a") && is_word("mail") {
            assert_eq!(show("a-2.7kana"), "a-2[.]7kana");
            assert_eq!(show("e-mail"), "[e][-][mail]");
        }
    }

    #[test]
    fn decimal_quantity_units_keep_latin_and_particle_boundaries() {
        for style in [STANDARD, Style { kunrei_nn: true, adaptive: None }] {
            for (raw, expected) in [
                ("2.5molno", "2[.]5[mol]no"), ("2.5mmolwo", "2[.]5[mmol]wo"),
                ("0.25umolni", "0[.]25[umol]ni"), ("3nmolde", "3[nmol]de"),
                ("2.5mLno", "2[.]5[mL]no"), ("2.5mlno", "2[.]5[ml]no"),
                ("5mgwo", "5[mg]wo"), ("10gno", "10[g]no"), ("2kgni", "2[kg]ni"),
                ("5mMno", "5[mM]no"), ("10mmno", "10[mm]no"), ("3cmno", "3[cm]no"),
                ("5 molno", "5 [mol]no"), ("3minna", "3minna"),
                ("2.5mol/Lno", "2[.]5[mol][/][L]no"), ("2.5mol/lno", "2[.]5[mol][/][l]no"),
                ("5mg/mLno", "5[mg][/][mL]no"),
                ("2motto", "2motto"), ("1monowo", "1monowo"),
            ] {
                assert_eq!(show_with(raw, style), expected, "{raw}");
            }
        }
    }

    /// 2026-12-28: 1 字の単位と助詞の頭が 1 つの音節になる所 (しゃ・ひゃ・みゃ・ぎゃ) は、単位と助詞に割らない。ならない組は単位 + 助詞のまま
    #[test]
    fn single_letter_units_do_not_split_a_syllable() {
        set_test_words(&["google", "test", "hello", "windows", "home", "game", "sushi", "python", "ken", "anki", "shop", "check", "think", "github", "youtube", "type", "main", "push", "chat", "two", "able", "tests", "login"]);
        let finishing = |raw: &str| { FINISHING.set(true); let shown = show(raw); FINISHING.set(false); shown };
        for (raw, expected) in [("6sha", "6sha"), ("6shaga", "6shaga"), ("6syano", "6syano"), ("12syawo", "12syawo"), ("7hyakuenn", "7hyakuenn"),
            ("6myakuto", "6myakuto"), ("6gyakuto", "6gyakuto"),
            ("10mha", "10[m]ha"), ("5gha", "5[g]ha"), ("3hha", "3[h]ha"), ("6sga", "6[s]ga"), ("6smo", "6[s]mo"), ("6s", "6[s]"), ("6msha", "6[ms]ha"),
            ("6kgya", "6[kg]ya"), ("10mya", "10mya"), ("6sni", "6[s]ni")] {
            assert_eq!(finishing(raw), expected, "{raw}");
        }
        assert_eq!(show("6sh"), "6[s]h");
        assert_eq!(show("6sha"), "6sha");
    }

    /// 2026-12-28: 短い語＋日本語 と、長い英単語＋残り がぶつかる所。短い語の後ろに長い語の切れ目をまたぐ日本語の語があって、
    /// 値が長い側より高くないときだけ短い語 (ok + らいげつ)。またぐ語が無い所・長い語のほうがよく書かれる所 (ipad) は長い語 (okra + が・pro + の)
    #[test]
    fn short_word_with_japanese_beats_a_longer_word() {
        let wins = |raw: &str, len: usize, long: &[&str]| short_word_wins_with(raw, &raw.to_ascii_lowercase(), 0, len, &local_romaji_suffixes(raw, false),
            |w| long.contains(&w), |_| false);
        assert!(wins("okrasii", 2, &["okra"]));
        assert!(wins("okrashiidesu", 2, &["okra"]) && wins("okraigetu", 2, &["okra"]));
        for (raw, long) in [("okraga", "okra"), ("okrawotukau", "okra"), ("okra", "okra"), ("prono", "pro"), ("okrasii", "okrasii"),
            ("ipadoresuwo", "ipad"), ("usbakariwo", "usb")] {
            assert!(!wins(raw, 2, &[long]), "{raw}");
        }
        // 大文字の所から先は長い語にならない。短い語の表に無い語・利用者が選んだ分野の語には使わない
        assert!(!wins("okRasii", 2, &["okra"]));
        assert!(!wins("exrasii", 2, &["exra"]));
        assert!(!short_word_wins_with("okrasii", "okrasii", 0, 2, &local_romaji_suffixes("okrasii", false), |w| w == "okra", |_| true));
        // 前から始まる長い英単語に含まれる所は、短い語とみない。長い英単語の後ろが読めない所・3 字の語は数えない
        let inside = |raw: &str, i: usize, word: &str| inside_longer_word(raw, i, i + 2, &local_romaji_suffixes(raw, false), |w| w == word);
        assert!(inside("mossipnuru", 4, "mossip") && inside("numamossipnuru", 8, "mossip") && inside("mossip", 4, "mossip"));
        assert!(!inside("mossipnuru", 4, "moss") && !inside("mossiptnuru", 4, "mossip") && !inside("gipnuru", 1, "gip"));
        // 長い語が 2 つあって、片方でも長いほうがよければ長い語
        assert!(!wins("okrasii", 2, &["okra", "okrasii"]));
        assert_eq!(kana_price(""), 0);
        assert!(kana_price("らしい") < kana_price("ら") + kana_price("しい"));
    }

    /// 2026-12-28: 頭だけ大文字の語は、名前の表の語・名前らしい綴りなら、並びの終わりか付属語の前までを英字の 1 語にする
    #[test]
    fn capital_heads_stay_one_word_until_a_particle() {
        set_test_names(&["harunami", "renami", "renako", "minasato", "hinosawa", "negimura", "mukunoki", "aya", "naya", "ama", "hino"]);
        let end = |raw: &str, typing: bool| capital_word_end(&raw.to_ascii_lowercase(), 0, raw.len(), typing, |w| ["emotion", "design"].contains(&w));
        for (raw, word) in [("Renami", "Renami"), ("Renamiwoyobu", "Renami"), ("Renamigaeru", "Renami"), ("Renasato", "Renasato"), ("Renasatono", "Renasato")] {
            assert_eq!(end(raw, false), Some(word.len()), "{raw}");
        }
        // 打ちかけの子音は語に含める
        assert_eq!(end("Renasaton", true), Some(9));
        // 打っている途中の、表の名前 + 付属語の頭 (す〔する〕・ま〔まで〕) は、名前まで。もっと長い名前の頭なら待つ
        for raw in ["Renamisu", "Renamisur", "Renamima", "Renamimad"] { assert_eq!(end(raw, true), Some(6), "{raw}"); }
        assert_ne!(end("Hinosa", true), Some(4));
        // 前からの一覧に無い付属語 (noun_tails.txt) の前も切れ目。な で終わる名前 + の を なの の前で切らない
        for raw in ["Renaminara", "Renamidatta", "Renamikurai", "Renamihodonuru"] { assert_eq!(end(raw, false), Some(6), "{raw}"); }
        assert_eq!(end("Renasanano", false), Some(8));
        // 足した付属語の頭 (ほど の ho) は、その音で終わる名前があるなら、最後まで打つまで切れ目にしない
        set_test_names(&["hinosawa", "renamiho"]);
        assert_ne!(end("Hinosawaho", true), Some(8));
        assert_eq!(end("Hinosawahodo", false), Some(8));
        set_test_names(&["harunami", "renami", "renako", "minasato", "hinosawa", "negimura", "mukunoki", "aya", "naya", "ama", "hino"]);
        // 名前の表に無い綴りは、大文字 1 字 + かな のことがある。大文字と次の字で音にならない並び・読めない所のある英単語は、今までの決まりで決める
        for raw in ["Bnoiro", "Tshatu", "Designwoyobu", "Fe", "Fewo"] { assert_eq!(end(raw, false).filter(|&k| k > 2), None, "{raw}"); }
        // 母音の字 + 語 (A面、頭が濁る O型・A組 も) は大文字 1 字だけ。語の後ろがほかの かな なら、この決まりは使わない
        for raw in ["Amenn", "Amennwonuru", "Ogata", "Ogatawonuru", "Agumi"] { assert_eq!(end(raw, false), Some(1), "{raw}"); }
        assert_ne!(end("Amennuru", false), Some(1));
        // 大文字 1 字か元素記号と付属語だけの綴り (A + や・Na + や) は、名前の表にあっても 1 語にしない。3 字以上の付属語 (A + まで) の途中でも切らない
        for raw in ["Ayawoyobu", "Nayawoyobu", "Amadenuru"] { assert_eq!(end(raw, false), None, "{raw}"); }
        // 後ろに ー が続けば、かなの語の途中
        RUN_BEFORE_HYPHEN.set(true);
        assert_eq!(end("Renami", false), None);
        RUN_BEFORE_HYPHEN.set(false);
    }

    /// 2026-12-29: 頭だけ大文字の、ふつうの語 + 助詞 (Kekka + は) は、語だけを英字に
    #[test]
    fn capital_common_words_split_before_a_particle() {
        // の で終わる名前は多く、は・が で終わる名前は少ない表
        let filler: Vec<String> = ('a'..='z').flat_map(|a| ('a'..='z').map(move |b| format!("renami{a}{b}")).chain([format!("renami{a}no")])).collect();
        set_test_names(&filler.iter().map(String::as_str).chain(["sei", "suruga", "minasato"]).collect::<Vec<_>>());
        with_japanese_names(|names| {
            assert_eq!(names.tail_line("no"), 0);
            assert!(names.tail_line("ha") > 400 && names.tail_line("ga") > 400);
        });
        let end = |raw: &str| capital_word_end(&raw.to_ascii_lowercase(), 0, raw.len(), false, |_| false);
        // 読みの値の表に 語 + 助詞 が 1 語で載っていても、語の前で切る。名前の表の物は 1 語のまま
        for (raw, word) in [("Kekkaha", 5), ("Kekka", 5), ("Suruga", 6), ("Surugaha", 6)] { assert_eq!(end(raw), Some(word), "{raw}"); }
        // 表に無い綴りでも、ふつうの語 + 助詞 (+ 語) に読める物は、語の前で切る
        for raw in ["Muriga", "Murigakaeru"] { assert_eq!(end(raw), Some(4), "{raw}"); }
        // ふつうの語の途中が、短い名前 + 助詞 (せい + か) に見えても切らない
        for (raw, word) in [("Seikakuha", 7), ("Seikaku", 7), ("Seigakaeru", 3)] { assert_eq!(end(raw), Some(word), "{raw}"); }
        // 1 字の英字の後ろ (A + がら) は、全体がふつうの語に読めても、そのままの読み方で比べる
        assert_eq!(end("Agara"), None);
    }

    /// 名前の表 (1 本の文字列) を二分探索で引く口。前から引ける語・続いた 3 字の出やすさ
    #[test]
    fn name_table_finds_names_and_prefixes() {
        let names = NameTable::new(["minasato", "renako", "renami"].into_iter());
        for (key, found) in [("renako", Some("renako")), ("renam", Some("renami")), ("a", Some("minasato")), ("n", Some("renako")), ("renamj", None), ("z", None)] {
            assert_eq!(names.from(key), found, "{key}");
        }
        assert!(names.price("renami") < names.price("zozozo"));
    }

    /// 2026-12-28: かなが日本語の語にならない英単語は、助詞を省いて日本語が続いても英字に。後ろが日本語の語にならない所・かなが語になる綴りは かな のまま
    #[test]
    fn readable_english_words_before_japanese_without_a_particle() {
        let split = |raw: &str| {
            let tokens = kana_morae_ends(raw, 0, usize::MAX - 1).iter().scan(0, |at, (_, end)| { let start = *at; *at = *end; Some(Token { raw: raw[start..*end].to_string(), kind: TokenKind::Romaji }) }).collect::<Vec<_>>();
            promote_readable_words_with(raw, tokens, |w| w == "house", READABLE_WORD_LINE).iter()
                .map(|t| if t.kind == TokenKind::English { format!("[{}]", t.raw) } else { t.raw.clone() }).collect::<String>()
        };
        FINISHING.set(true);
        for (raw, expected) in [("imagekaeru", "[image]kaeru"), ("imagemigaku", "[image]migaku"), ("sokodeimagemigaku", "sokode[image]migaku"),
            ("onlinenuru", "[online]nuru"), ("image", "[image]"), ("imagewokaku", "[image]wokaku"),
            ("sokodemigaku", "sokodemigaku"), ("notemigaku", "notemigaku"), ("hourou", "hourou")] {
            assert_eq!(split(raw), expected, "{raw}");
        }
        FINISHING.set(false);
        // 打っている途中は、語の後ろの 1 音がまだ語にならなくても替えない (行き来させない)
        for raw in ["image", "imagemi", "imagemiga", "imagemigaku"] { assert!(split(raw).starts_with("[image]"), "{raw}"); }
    }

    /// 2026-12-28: c で始まる音のある読める英単語 + すぐ後ろの英単語 は 1 語に。c でも打つ人・c の音が無い語・日本語の語 + 英単語 は分けたまま
    #[test]
    fn c_spelled_words_join_the_next_english_word() {
        let known = |w: &str| ["code", "base", "sketch"].contains(&w);
        let parts = |list: &[(&str, bool)]| list.iter().map(|&(raw, english)| Token { raw: raw.into(), kind: if english { TokenKind::English } else { TokenKind::Romaji } }).collect::<Vec<_>>();
        let join = |list: &[(&str, bool)], types_c: bool| {
            let run: String = list.iter().map(|p| p.0).collect();
            join_c_head_into_english_with(&run, parts(list), known, |_| types_c).iter()
                .map(|t| if t.kind == TokenKind::English { format!("[{}]", t.raw) } else { t.raw.clone() }).collect::<String>()
        };
        assert_eq!(join(&[("co", false), ("de", false), ("sketch", true)], false), "[codesketch]");
        assert_eq!(join(&[("co", false), ("de", false), ("sketch", true), ("wo", false)], false), "[codesketch]wo");
        assert_eq!(join(&[("nu", false), ("ma", false), ("no", false), ("co", false), ("de", false), ("sketch", true)], false), "numano[codesketch]");
        assert_eq!(join(&[("co", false), ("de", false), ("sketch", true)], true), "code[sketch]");
        assert_eq!(join(&[("ko", false), ("de", false), ("sketch", true)], false), "kode[sketch]");
        assert_eq!(join(&[("ba", false), ("se", false), ("sketch", true)], false), "base[sketch]");
        assert_eq!(join(&[("co", false), ("re", false), ("sketch", true)], false), "core[sketch]");
        assert_eq!(join(&[("co", false), ("de", false), ("sketch", true), ("mi", false), ("ru", false)], false), "code[sketch]miru");
        // 打ち方の回数: 記録の無い人・k で打つ人は偽、c でも打つ人は真
        let stats = |k: f64, c: f64| {
            let mut stats = crate::engine::romaji_style::Stats::default();
            stats.groups.insert("ko".into(), [("ko".to_string(), k), ("co".to_string(), c)].into_iter().collect());
            stats
        };
        assert!(!types_c_spelling(&crate::engine::romaji_style::Stats::default(), "co"));
        assert!(!types_c_spelling(&stats(100.0, 1.0), "co") && !types_c_spelling(&stats(100.0, 3.0), "co"));
        assert!(types_c_spelling(&stats(20.0, 5.0), "co") && types_c_spelling(&stats(0.0, 5.0), "co"));
    }

    /// 2026-12-29: 英単語のすぐ後ろに、母音・y で始まる日本語が続く切れ目。語の終わりの子音を後ろの かな に渡さない
    #[test]
    fn words_keep_their_last_consonant_before_a_vowel() {
        let known = |w: &str| ["tripod", "trip", "socket", "sock", "nugget", "ticket", "tick", "goblet", "gobletaketa", "image", "tripode", "eta", "moss", "mossip"].contains(&w);
        let prefix = |w: &str| ["tripod", "socket", "nugget", "ticket", "goblet", "nuggetier"].iter().any(|x| x.starts_with(w));
        let count = |w: &str, _: bool| if known(w) && w != "goblet" && w != "tripode" { 300 } else { 0 };
        let settle = |text: &str, typing: bool| {
            RUN_AT_END.set(typing);
            FINISHING.set(false);
            let tokens: Vec<Token> = text.split('|').map(|t| match t.strip_prefix('[') {
                Some(t) => Token { raw: t.trim_end_matches(']').into(), kind: TokenKind::English },
                None => Token { raw: t.into(), kind: TokenKind::Romaji },
            }).collect();
            let run: String = tokens.iter().map(|t| t.raw.as_str()).collect();
            let out = settle_vowel_boundary_with(&run, tokens, &Settling::default(), known, |w| w == "mossip", prefix, count, |w| w == "tripodese", |w| w == "socketi", |_| false, |_, _| None).iter()
                .map(|t| if t.kind == TokenKind::English { format!("[{}]", t.raw) } else { t.raw.clone() }).collect::<Vec<_>>().join("|");
            RUN_AT_END.set(false);
            out
        };
        // 1 字短い英単語 + かな・全部 かな・長い英字 のどれからでも
        assert_eq!(settle("[trip]|o|di|re|ta", false), "[tripod]|i|re|ta");
        assert_eq!(settle("[sock]|e|tyo|n|da", false), "[socket]|yo|n|da");
        assert_eq!(settle("nu|g|ge|ti|re|ta", false), "[nugget]|i|re|ta");
        assert_eq!(settle("[tripodi]|re|ta", false), "[tripod]|i|re|ta");
        // 日本語の文に英字で出てこない語は、かな の並びからは取り出さない
        assert_eq!(settle("go|b|le|ti|re|ta", false), "go|b|le|ti|re|ta");
        // 正しく分かれている並び・続きが子音で始まる並び・表の英単語 1 つはそのまま
        for same in ["[tripod]|i|re|ta", "[tripod]|no|nu|ma", "[gobletaketa]", "ko|t|chi|i|ku", "nu|ma|no|i|ro"] { assert_eq!(settle(same, false), same); }
        // 表の語 + 英語の語尾 の 1 語は、表に無くても切らない
        assert_eq!(settle("[tripodese]|wo|nu|ru", false), "[tripodese]|wo|nu|ru");
        // 英単語 2 つに割り切れる長い英字は、日本語と混ざっていないので切らない
        assert_eq!(settle("[tripodimage]|wo|nu|ru", false), "[tripodimage]|wo|nu|ru");
        // 表の語のすぐ後ろが助詞なら縮めない。助詞の頭の字を取る読み (お + すぉ) にもしない。覚えさせた語もそのまま
        for same in ["[tripode]|ga|i|re|ru", "[trip]|[ode]|ga|i|re|ru", "[tripodos]|wo|nu|ru", "[tripodos]|wo|hi|ro|ge|ru", "[tick]|[eta]|ga|yu|re|ru", "[socketi]|re|ta"] { assert_eq!(settle(same, false), same); }
        // listed の語は、かな の並びからは取り出すが、今の英字は伸ばさない
        assert_eq!(settle("mo|s|si|pi|re|ta", false), "[mossip]|i|re|ta");
        assert_eq!(settle("[moss]|i|pi|re|ta", false), "[moss]|i|pi|re|ta");
        // 打っている途中で、もっと長い英単語の頭なら待つ
        assert_eq!(settle("[nug]|ge|ti|e", true), "[nug]|ge|ti|e");
    }

    /// 2026-12-30: 終わりが s の英単語と は の間を、しゃ と読まない。しゃ の付く日本語・短い英単語 + 社・を などの続きはそのまま
    #[test]
    fn words_ending_in_s_keep_the_s_before_ha() {
        let known = |w: &str| ["canvas", "canva", "cactus", "compass", "walrus", "tripod", "tripods", "gins", "moss", "maces", "tacos", "ciras"].contains(&w);
        // s + は だけで使う回数は、ほかの引き方では出ない
        assert!(sorted_table_count(LATIN_JA, "campus+") > 0 && sorted_table_count(LATIN_JA, "campus") == 0);
        let count = |w: &str, _: bool| match w { "canvas" => 147, "compass" => 60, "cactus" => 14, "walrus" => 10, "tripod" => 300, "gins" => 1, "moss" => 40, "maces" => 40, "tacos" => 20, "ciras" => 17, _ => 0 };
        let settle = |text: &str, types_c: bool| {
            RUN_AT_END.set(false);
            let tokens: Vec<Token> = text.split('|').map(|t| match t.strip_prefix('[') {
                Some(t) => Token { raw: t.trim_end_matches(']').into(), kind: TokenKind::English },
                None => Token { raw: t.into(), kind: TokenKind::Romaji },
            }).collect();
            let run: String = tokens.iter().map(|t| t.raw.as_str()).collect();
            settle_vowel_boundary_with(&run, tokens, &Settling::default(), known, |_| false, |_| false, count, |_| false, |_| false, |_| types_c, |_, _| None).iter()
                .map(|t| if t.kind == TokenKind::English { format!("[{}]", t.raw) } else { t.raw.clone() }).collect::<Vec<_>>().join("|")
        };
        // 1 字短い英単語 + しゃ・全部 かな のどちらからでも
        assert_eq!(settle("[canva]|sha|nu|ma", false), "[canvas]|ha|nu|ma");
        assert_eq!(settle("nu|ma|no|wa|l|ru|sha", false), "nu|ma|no|[walrus]|ha");
        assert_eq!(settle("co|m|pa|s|sha|nu|ru", false), "[compass]|ha|nu|ru");
        // せ を ce と打つ人は少ないので、かな と読みにくくする。c で打つ人と、ほかの c の綴り (たこ + しゃぶ) では、そこまでしない
        assert_eq!(settle("ma|ce|sha|nu|ru", false), "[maces]|ha|nu|ru");
        for (same, types_c) in [("ma|ce|sha|nu|ru", true), ("nu|ma|no|ta|co|sha|bu", false), ("nu|ma|no|ci|ra|sha", false)] { assert_eq!(settle(same, types_c), same); }
        // 日本語の しゃ・っしゃ、は でない続き、英字 1 語 + 社 (短い方がよく出る) はそのまま
        for same in ["gi|n|sha|ri", "ha|s|sha|no|nu|ma", "nu|ma|no|ki|sha|ga", "[tripod]|sha|no", "[canvas]|wo|nu|ru"] { assert_eq!(settle(same, false), same); }
    }

    /// 2027-01-01: 英単語の終わりの子音と次の語の頭の子音が同じ字の所を、っ と読まない。っ のある日本語と、読みの表にある語はそのまま
    #[test]
    fn words_keep_their_last_consonant_before_the_same_consonant() {
        let known = |w: &str| ["tripod", "trip", "nugget", "nug", "cabinet", "kit", "hut", "tut", "sock", "harvest", "basin"].contains(&w);
        let count = |w: &str, _: bool| match w { "nug" => 1, "nq" | "ib" => 30000, _ if known(w) => 300, _ => 0 };
        let settle = |text: &str, typing: bool, long: bool, table: bool| {
            RUN_AT_END.set(typing);
            FINISHING.set(false);
            RUN_BEFORE_HYPHEN.set(long);
            let tokens: Vec<Token> = text.split('|').map(|t| match t.strip_prefix('[') {
                Some(t) => Token { raw: t.trim_end_matches(']').into(), kind: TokenKind::English },
                None => Token { raw: t.into(), kind: TokenKind::Romaji },
            }).collect();
            let run: String = tokens.iter().map(|t| t.raw.as_str()).collect();
            let out = settle_vowel_boundary_with(&run, tokens, &Settling::default(), known, |_| false, |w| "nuggetier".starts_with(w), count, |w| ["nq", "ib"].contains(&w), |w| w == "socketi", |_| false,
                |kana, at| if table { crate::engine::embedded::small_tsu_cost(kana, at) } else { None }).iter()
                .map(|t| if t.kind == TokenKind::English { format!("[{}]", t.raw) } else { t.raw.clone() }).collect::<Vec<_>>().join("|");
            RUN_AT_END.set(false);
            RUN_BEFORE_HYPHEN.set(false);
            out
        };
        let finished = |text: &str| settle(text, false, false, true);
        // 全部 かな・1 字短い英単語 + かな のどちらからでも
        assert_eq!(finished("nu|g|ge|t|to|ri"), "[nugget]|to|ri");
        assert_eq!(finished("ca|bi|ne|t|to|bi|ra"), "[cabinet]|to|bi|ra");
        assert_eq!(finished("nu|ma|no|ca|bi|ne|t|to|bi|ra"), "nu|ma|no|[cabinet]|to|bi|ra");
        assert_eq!(finished("[trip]|o|d|de|na|o|su"), "[tripod]|de|na|o|su");
        // 2 字の語は、今が英字の所だけ
        assert_eq!(finished("[nqqu]|i|zu|no"), "[nq]|qu|i|zu|no");
        assert_eq!(finished("i|b|ba|ra|no|hu|ne"), "i|b|ba|ra|no|hu|ne");
        // 表が無ければ何もしない
        assert_eq!(settle("nu|g|ge|t|to|ri", false, false, false), "nu|g|ge|t|to|ri");
        // っ をまたぐ読みが、英単語の頭か、その前から始まる (きっと・ふっとばす・つっつきあう)。打っている途中は、その読みの頭までで
        for same in ["ki|t|to", "hu|t|to|ba|su", "nu|ma|wo|hu|t|to|ba|su", "tu|t|tu|ki|a|u", "tu|t|tu|ki|a|u|ha"] { assert_eq!(finished(same), same); }
        assert_eq!(settle("tu|t|tu|ki|a", true, false, true), "tu|t|tu|ki|a");
        // 後ろに 1 音も無い間・もっと長い英単語の頭の間は待つ
        for same in ["ca|bi|ne|t|t", "nu|g|ge|t"] { assert_eq!(settle(same, true, false, true), same); }
        // 正しく分かれている並び・っ のある日本語の続きはそのまま
        for same in ["[nugget]|to|ri", "[harvest]|to|ri", "ho|t|ta", "a|t|ta|me|ru", "nu|ma|wo|ho|t|te|i|ru", "ne|k|ko|wo|hi|ro|t|ta"] { assert_eq!(finished(same), same); }
    }

    /// 同じことを、区切りの全部の段を通して (語の表と回数は本物)
    #[test]
    fn the_same_consonant_twice_through_the_whole_split() {
        set_test_words(&["google", "test", "hello", "windows", "home", "game", "sushi", "python", "ken", "anki", "shop", "check", "think", "github", "youtube", "type", "main", "push", "chat", "two", "able", "tests", "login"]);
        let split = |raw: &str, finishing: bool| {
            FINISHING.set(finishing);
            let shown = show(raw);
            FINISHING.set(false);
            shown
        };
        for finishing in [true, false] {
            assert_eq!(split("petittorinotubasa", finishing), "[petit]torinotubasa");
            assert_eq!(split("numanoepubbanwotukuru", finishing), "numano[epub]banwotukuru");
            // 1 つの列に 2 か所 (母音の前の形も)
            assert_eq!(split("petitiretatoepubireta", finishing), "[petit]iretato[epub]ireta");
            assert_eq!(split("petittorinotubasatonumanoepubbanwotukuru", finishing), "[petit]torinotubasatonumano[epub]banwotukuru");
            for same in ["kittonuma", "huttobasu", "tuttukiau", "nekkowohirotta", "numawohotteiru"] { assert_eq!(split(same, finishing), same); }
        }
    }

    /// 2027-01-02: 助詞＋英字 1 字が 3 字の英単語に見える所 (そこで + b + ぶたい の deb) は、「英字 1 字＋表の語」の方が良いなら分けない
    #[test]
    fn a_letter_before_a_listed_word_is_not_the_end_of_an_english_word() {
        let value = |run: &str, e: usize, open: bool, long: bool| {
            let all = KanaLattice::new(run, 0, run.len(), open).unwrap();
            let c = all.ends.iter().find(|x| x.0 == e).unwrap().1 - 1;
            all.with_letter_word(e, run.as_bytes()[e - 1], open, long).map(|found| found - all.left[c] - all.right[c + 1])
        };
        // 英字 1 字の値は英字ごと
        assert_eq!(value("sokodebbutai", 7, false, false), Some(481));
        assert_eq!(value("kitamoddekki", 7, false, false), Some(600));
        // 表に無い語・英字が違う語 (Dデッキ はあっても Tデッキ は無い)
        assert_eq!(value("sokodebbuki", 7, false, false), None);
        let all = KanaLattice::new("kitamoddekki", 0, 12, false).unwrap();
        assert_eq!(all.with_letter_word(7, b't', false, false), None);
        // 打ちかけは、表の語の頭になっている間。打ち終えなら語の終わりまで要る
        assert_eq!(value("sokodebbu", 7, true, false), Some(481));
        assert_eq!(value("sokodebbu", 7, false, false), None);
        // 長音の手前で切れた並び (が + ー + ど) は、長音の続く語だけ
        assert_eq!(value("numadegga", 7, false, true), Some(577));
        assert_eq!(value("numadegga", 7, false, false), None);
        assert_eq!(value("sokodebbu", 7, false, true), None);
        // 表にある英字は全部、値を持つ
        for (_, form) in LETTER_WORDS.lines().filter_map(|line| line.split_once('\t')) {
            assert!(LETTER_PRICES.iter().any(|x| x.0 == form.as_bytes()[0].to_ascii_lowercase()), "{form}");
        }
        let known = |w: &str| ["deb", "mod", "deg"].contains(&w);
        let settle = |text: &str, typing: bool, long: bool| {
            RUN_AT_END.set(typing);
            RUN_BEFORE_HYPHEN.set(long);
            let tokens = text.split('|').map(|t| Token { raw: t.into(), kind: TokenKind::Romaji }).collect();
            let out = settle_vowel_boundary_with(&text.replace('|', ""), tokens, &Settling::default(), known, |_| false, |_| false, |w, _| if known(w) { 1000 } else { 0 }, |_| false, |_| false, |_| false,
                crate::engine::embedded::small_tsu_cost);
            RUN_AT_END.set(false);
            RUN_BEFORE_HYPHEN.set(false);
            out.iter().map(|t| if t.kind == TokenKind::English { format!("[{}]", t.raw) } else { t.raw.clone() }).collect::<Vec<_>>().join("|")
        };
        for (same, typing, long) in [("so|ko|de|b|bu|ta|i", false, false), ("ki|ta|mo|d|de|k|ki", false, false), ("so|ko|de|b|bu|ta", true, false), ("nu|ma|de|g|ga", false, true)] {
            assert_eq!(settle(same, typing, long), same);
        }
        // 表に無い語の前は、英単語の終わりと読む
        assert_eq!(settle("so|ko|de|b|ba|re|ta", false, false), "so|ko|[deb]|ba|re|ta");
        assert_eq!(settle("ki|ta|mo|d|da|re|ka", false, false), "ki|ta|[mod]|da|re|ka");
    }

    /// 2027-01-02: th・dh で打つ音 (てぃ・でぃ) の途中で、英単語と日本語に分けない。英単語の後ろに ひ・い で始まる日本語が続く所はそのまま
    #[test]
    fn th_and_dh_sounds_are_not_cut_by_an_english_word() {
        let restore = |text: &str, typing: bool, long: bool, kept: &str| {
            RUN_AT_END.set(typing);
            FINISHING.set(!typing);
            RUN_BEFORE_HYPHEN.set(long);
            let tokens: Vec<Token> = text.split('|').map(|t| match t.strip_prefix('[') {
                Some(t) => Token { raw: t.trim_end_matches(']').into(), kind: TokenKind::English },
                None => Token { raw: t.into(), kind: TokenKind::Romaji },
            }).collect();
            let run: String = tokens.iter().map(|t| t.raw.as_str()).collect();
            let out = restore_th_dh_with(&run, tokens, |w| latin_price(w, true, match w { "pod" => 300, "with" => 3000, "this" => 1, "anki" => 3000, _ => 100 }), |w| w == kept).iter()
                .map(|t| if t.kind == TokenKind::English { format!("[{}]", t.raw) } else { t.raw.clone() }).collect::<Vec<_>>().join("|");
            RUN_AT_END.set(false);
            FINISHING.set(false);
            RUN_BEFORE_HYPHEN.set(false);
            out
        };
        for typing in [false, true] {
            assert_eq!(restore("[med]|hi|a|no|nu|ma", typing, false, ""), "me|dhi|a|no|nu|ma");
            assert_eq!(restore("nu|ma|no|[bod]|hi|wo|nu|ru", typing, false, ""), "nu|ma|no|bo|dhi|wo|nu|ru");
            assert_eq!(restore("su|pa|[get]|hi|wo|ni|ru", typing, false, ""), "su|pa|ge|thi|wo|ni|ru");
            assert_eq!(restore("[faith]|i|n|gu", typing, false, ""), "fa|i|thi|n|gu");
            // 前後に っ がある所
            assert_eq!(restore("hu|t|ta|no|[bod]|hi|wo|hi|ro|t|ta", typing, false, ""), "hu|t|ta|no|bo|dhi|wo|hi|ro|t|ta");
            // 2 か所
            assert_eq!(restore("[med]|hi|a|no|[bod]|hi", typing, false, ""), "me|dhi|a|no|bo|dhi");
        }
        // 長い読み (あいでんてぃてぃ) は、その読みの表で
        assert_eq!(restore("a|i|[dent]|hi|thi", false, false, ""), "a|i|de|n|thi|thi");
        // すぐ後ろが長音の所 (わんでぃー) は、長音までの読みで
        assert_eq!(restore("[wand]|hi", false, true, ""), "wa|n|dhi");
        // 英単語 + ひ〜・い〜 の日本語
        for same in ["[pod]|hi|ro|u", "[gadget]|hi|ro|t|ta", "[with]|i|re|ru", "nu|ma|de|[pod]|hi|ro|u"] {
            for typing in [false, true] { assert_eq!(restore(same, typing, false, ""), same); }
        }
        // 英単語が 2 つ並んでいても、境目がその音の中なら まとめて比べる。ほかの所に境目がある並びは英語の句
        assert_eq!(restore("a|i|[dent]|[hit]|hi", false, false, ""), "a|i|de|n|thi|thi");
        assert_eq!(restore("[anki]|[med]|hi|a", false, false, ""), "[anki]|[med]|hi|a");
        // 覚えさせた語・th の後ろの母音をまだ打っていない間
        assert_eq!(restore("[med]|[hi]|a", false, false, "hi"), "[med]|[hi]|a");
        assert_eq!(restore("[med]|hi|a", false, false, "med"), "[med]|hi|a");
        assert_eq!(restore("[this]", true, false, ""), "[this]");
        // 替えるのは、全部を日本語として読んだ方が 250 を超えて良い所だけ
        let tokens = |text: &str| text.split('|').map(|t| Token { raw: t.into(), kind: if t == "med" { TokenKind::English } else { TokenKind::Romaji } }).collect::<Vec<_>>();
        let same = KanaLattice::new("medhia", 0, 6, false).unwrap().with_th_dh(false, false) - kana_region_price("medhia", 3, 6, false);
        for (more, expected) in [(250, "med|hi|a"), (251, "me|dhi|a")] {
            let out = restore_th_dh_with("medhia", tokens("med|hi|a"), |_| same + more, |_| false);
            assert_eq!(out.iter().map(|t| t.raw.as_str()).collect::<Vec<_>>().join("|"), expected, "{more}");
        }
    }

    /// 並びの全部を読んだ表の、切れ目の前と後ろの値は、そこで分けて読んだ値と同じ
    #[test]
    fn the_value_around_a_cut_is_the_same_in_the_whole_reading() {
        for run in ["nekkowohirotteokimasu", "petittorinotubasa", "kinnnoharikonnyaku", "sennennmaenonuma", "numattahasinonegi", "matchawonomukitta"] {
            let whole = KanaLattice::new(run, 0, run.len(), false).unwrap();
            let mut cuts = 0;
            for e in 1..run.len() {
                let (Some(q), Some(rest)) = (whole.place(e), KanaLattice::new(run, e, run.len(), false)) else { continue };
                assert_eq!(whole.after(q, false), rest.after(0, false), "{run} {e}");
                assert_eq!(whole.right[q], rest.whole(), "{run} {e}");
                // っ になる 1 つ目の子音で終わる所は、そこまでを分けて読めない
                let Some(head) = KanaLattice::new(run, 0, e, false) else { assert_eq!(whole.kana[q - 1], 'っ', "{run} {e}"); continue };
                assert_eq!(whole.before(q), head.before(head.left.len() - 1), "{run} {e}");
                assert_eq!(whole.left[q], head.whole(), "{run} {e}");
                cuts += 1;
            }
            assert!(cuts >= 5, "{run} {cuts}");
        }
    }

    /// 覚えておいた読みの値は、表を引き直した値と同じ (覚える数を超えて空にしたあとも)
    #[test]
    fn remembered_readings_are_the_values_in_the_tables() {
        let text: Vec<char> = SMALL_TSU_READINGS.lines().filter(|l| !l.starts_with('#')).step_by(20).filter_map(|l| l.split('\t').next()).flat_map(str::chars).collect();
        assert!(text.len() > 3000);
        for i in [0, 1, 2, 1000, 0, 1, text.len() - 2].into_iter().chain((0..text.len()).step_by(7)).chain([0, 1, 2]) {
            let (values, begun) = readings_from(&text[i..]);
            let head = |l: usize| text[i..text.len().min(i + l)].iter().collect::<String>();
            for l in 1..=6.min(text.len() - i) {
                assert_eq!(values[l - 1], reading_value(&head(l)), "{}", head(l));
                assert_eq!(l <= begun, begins_reading(&head(l)), "{}", head(l));
            }
        }
        for i in 0..text.len() { readings_from(&text[i..]); }
        assert_eq!(readings_from(&text[1000..]).0[0], reading_value(&text[1000].to_string()));
    }

    /// っ をまたぐ読み: 始まりは英単語の頭か前だけ。長音のすぐ手前で切れた並びは、長音の入った読みの頭で見る
    #[test]
    fn readings_that_span_a_small_tsu() {
        let spanned = |run: &str, s: usize, e: usize, open: bool, long: bool| spanned_by_reading(&closed_morae(run, 0, run.len(), open), 0, s, e, open, long);
        assert!(spanned("huttobasu", 0, 3, false, false) && spanned("numahuttobasu", 4, 7, false, false));
        // 読みが英単語の途中から始まる・っ で終わる読みしか無い
        assert!(!spanned("nuggettori", 0, 6, false, false));
        assert!(!spanned("nukittonuma", 0, 5, false, false));
        // 打ちかけ
        assert!(spanned("tuttukia", 0, 3, true, false));
        // ふっがー は長音まで入って 1 つの読み
        assert!(!spanned("hugga", 0, 3, false, false) && spanned("hugga", 0, 3, false, true));
        // 表は読みの順に並び、ほかの 2 つの表と重ならず、どれも っ を含む
        let rows: Vec<(&str, u32)> = SMALL_TSU_READINGS.lines().filter(|l| !l.starts_with('#')).map(|l| l.split_once('\t').unwrap()).map(|(k, v)| (k, v.parse().unwrap())).collect();
        assert!(rows.len() > 20000 && rows.windows(2).all(|p| p[0].0 < p[1].0));
        assert!(rows.iter().all(|(k, v)| k.contains('っ') && *v > 0 && reading_value(k) == 0 && sorted_table_count(SMALL_TSU_READINGS, k) == *v));
    }

    /// 読める英単語の表は語の順に並び、どの語も引ける
    #[test]
    fn readable_english_table_is_sorted_and_searchable() {
        let rows: Vec<(&str, i64)> = READABLE_ENGLISH.lines().filter(|l| !l.starts_with('#')).map(|l| l.split_once('\t').unwrap()).map(|(w, v)| (w, v.parse().unwrap())).collect();
        assert!(rows.len() > 1000 && rows.windows(2).all(|p| p[0].0 < p[1].0));
        for (w, v) in &rows {
            assert!(w.len() >= 4 && w.bytes().all(|b| b.is_ascii_lowercase()) && reads_as_morae(w), "{w}");
            assert_eq!(readable_english_heads(w).last(), Some(&(w.len(), *v)), "{w}");
        }
        for text in ["", "rel", "zzzz", "aaaa", "あいう"] { assert!(readable_english_heads(text).is_empty(), "{text}"); }
    }

    /// 2026-12-28: 表の英単語・名前 + 英語の語尾 (ese・ish) は 1 語の英字に。語尾のあとが助詞でないとき (いし…・えせ…)・全体が かな に読めるときは替えない
    #[test]
    fn english_suffixes_join_the_word_before_them() {
        let romaji = |raw: &str| Token { raw: raw.into(), kind: TokenKind::Romaji };
        let english = |raw: &str| Token { raw: raw.into(), kind: TokenKind::English };
        let known = |w: &str| matches!(w, "mossip" | "grustone" | "name");
        let join = |parts: &[Token]| join_english_suffix_with(&parts.iter().map(|t| t.raw.as_str()).collect::<String>(), parts.to_vec(), known);
        RUN_AT_END.set(false);
        let (e, se, wo) = (romaji("e"), romaji("se"), romaji("wo"));
        assert_eq!(join(&[english("mossip"), e.clone(), se.clone(), wo.clone()]), vec![english("mossipese"), wo.clone()]);
        assert_eq!(join(&[english("mossip"), romaji("i"), romaji("s"), romaji("h")]), vec![english("mossipish")]);
        // e を落とした形。区切りがほかの語に割れていても
        assert_eq!(join(&[english("g"), romaji("ru"), english("stonish"), wo.clone()]), vec![english("grustonish"), wo.clone()]);
        // 頭だけ大文字の列は、頭の 1 字で切れていても、全体が かな に読めても
        assert_eq!(join(&[english("N"), romaji("a"), romaji("me"), se.clone(), wo.clone()]), vec![english("Namese"), wo.clone()]);
        // 語尾の終わりをまたぐ区切り
        assert_eq!(join(&[english("mossip"), romaji("i"), english("smde"), romaji("su")]), vec![english("mossipism"), romaji("de"), romaji("su")]);
        for parts in [vec![english("mossip"), romaji("i"), romaji("shi"), wo.clone()], vec![english("mossip"), e.clone(), se.clone(), romaji("ru")],
            vec![romaji("na"), romaji("me"), se.clone()], vec![english("zumil"), e.clone(), se.clone()]] {
            assert_eq!(join(&parts), parts);
        }
        // 打っている途中の終わりの ish は待つ。を の打ちかけまで来たらつなぐ
        RUN_AT_END.set(true);
        let waiting = vec![english("mossip"), romaji("i"), romaji("s"), romaji("h")];
        let (waited, started) = (join(&waiting), join(&[waiting.clone(), vec![romaji("w")]].concat()));
        assert_eq!(waited, waiting);
        assert_eq!(started, vec![english("mossipish"), romaji("w")]);
    }

    /// 2026-12-28: 数字の直後で助数詞として読める境目の語 (dome = 度目) は英字にしない。助数詞に当たらない語 (piece) と、
    /// 数字の後ろでない所は今までどおり英字
    #[test]
    fn counter_words_after_numbers_stay_kana() {
        set_test_words(&["google", "test", "hello", "windows", "home", "game", "sushi", "python", "ken", "anki", "shop", "check", "think", "github", "youtube", "type", "main", "push", "chat", "two", "able", "tests", "login"]); // piece・dome は、試験の表にいつもある
        let finishing = |raw: &str| { FINISHING.set(true); let shown = show(raw); FINISHING.set(false); shown };
        for (raw, expected) in [("7domeha", "7domeha"), ("7dome", "7dome"), ("12dometo", "12dometo"), ("7dome,", "7dome,"),
            ("7pieceha", "7[piece]ha"), ("domewo", "[dome]wo"), ("dome", "[dome]")] {
            assert_eq!(finishing(raw), expected, "{raw}");
        }
        assert_eq!(show("7domeha"), "7domeha");
        // 数字の後ろだけの見分けは、その並びを区切り終えたら残らない
        assert_eq!(finishing("domeha"), "[dome]ha");
        let (all, counters) = parse_boundary_words("# 説明\nissue\ndome\t助数詞\r\nBad\n\n");
        assert!(all.len() == 2 && all.contains("issue") && all.contains("dome") && counters.len() == 1 && counters.contains("dome"));
    }

    #[test]
    fn pending_unit_does_not_force_an_incomplete_name_when_finishing() {
        assert_eq!(show("2.5mo"), "2[.]5[mo]");
        FINISHING.set(true);
        let finished = show("2.5mo");
        FINISHING.set(false);
        assert_eq!(finished, "2[.]5mo");
    }

    #[test]
    fn learned_lines() {
        let learned = parse_learned("+keltype\n-shine\n+shine\n-api\n");
        assert!(learned.english.contains("keltype"));
        assert!(!learned.english.contains("shine") && learned.kana.contains("shine"));
        assert!(learned.kana.contains("api"));
    }

    #[test]
    fn old_latin_learning_never_overrides_readable_japanese() {
        for word in ["takai", "yasui", "miso", "teriyaki", "sushi", "kirei", "kawaii", "kanji", "sekai", "in", "home", "game"] {
            let learned = parse_learned(&format!("+{word}\n?{word}\n?{word}\n?{word}\n"));
            assert!(!learned.english.contains(word), "{word}");
            assert!(learning_updates(word, word, true).is_empty(), "{word}");
            assert!(learning_updates(word, word, false).is_empty(), "{word}");
        }
    }

    #[test]
    fn automatic_or_candidate_commits_do_not_teach_language_preferences() {
        for word in ["qzxqzx", "kiroqzx"] {
            assert!(learning_updates(word, word, false).is_empty());
            assert_eq!(learning_updates(word, word, true), vec![format!("?{word}")]);
        }
        // 2026-10-24: 頭に読めない並びがある表に無い語は、もともと英字と判定するので覚えない
        assert!(learning_updates("zqxbrand", "zqxbrand", true).is_empty());
        let once = parse_learned("?keltype\n");
        assert!(!once.english.contains("keltype"));
        let twice = parse_learned("?keltype\n?keltype\n");
        assert!(!twice.english.contains("keltype"));
        let three = parse_learned("?keltype\n?keltype\n?keltype\n");
        assert!(three.english.contains("keltype"));
        let corrected = parse_learned("?keltype\n?keltype\n?keltype\n-keltype\n?keltype\n");
        assert!(!corrected.english.contains("keltype"));
        assert!(corrected.kana.contains("keltype"));
    }

    #[test]
    fn japanese_readings_survive_a_legacy_english_learning_file() {
        if std::env::var_os("AZK_TAKAI_FIXTURE").is_none() { return; }
        for word in ["takai", "yasui", "kirei", "miso", "teriyaki", "takainoha"] {
            assert!(segment_finishing(word).iter().all(|token| token.kind == TokenKind::Romaji), "{word}");
        }
        assert!(learned_english("qzxqzx"));
    }

    #[test]
    fn case_table() {
        let table = parse_case_table("# comment\nGitHub\niPhone\nWi-Fi\n");
        assert_eq!(table.get("github").map(String::as_str), Some("GitHub"));
        assert_eq!(table.get("iphone").map(String::as_str), Some("iPhone"));
        assert!(!table.contains_key("wi-fi"));
    }

    #[test]
    fn compound_case_entries() {
        let table = parse_case_table("SuperMario\nMarioKart\nMinecraft\nPowerShell\nAnki\n");
        assert_eq!(table.get("supermario").map(String::as_str), Some("SuperMario"));
        assert!(case_entry_priority("SuperMario"));
        assert!(case_entry_priority("MarioKart"));
        assert!(case_entry_priority("PowerShell"));
        assert!(!case_entry_priority("Anki"));
        assert!(!case_entry_priority("Minecraft"));
        assert!(!case_entry_priority("TeX"));
    }

    #[test]
    fn compound_names_keep_japanese_boundaries() {
        let table = parse_case_table("GoogleChrome\nGoogleChromeTools\nSuperMario\n");
        let tokens = vec![
            Token { raw: "koreha".into(), kind: TokenKind::Romaji },
            Token { raw: "google".into(), kind: TokenKind::English },
            Token { raw: "chrome".into(), kind: TokenKind::English },
            Token { raw: "tools".into(), kind: TokenKind::English },
            Token { raw: "wo".into(), kind: TokenKind::Romaji },
            Token { raw: "super".into(), kind: TokenKind::English },
            Token { raw: "mario".into(), kind: TokenKind::Romaji },
        ];
        let merged = merge_english_names(tokens, |name| table.contains_key(name));
        assert_eq!(merged.iter().map(|t| t.raw.as_str()).collect::<Vec<_>>(),
            ["koreha", "googlechrometools", "wo", "super", "mario"]);
        assert_eq!(merged[4].kind, TokenKind::Romaji);
    }

    #[test]
    fn case_dictionary_probe() {
        let Ok(probes) = std::env::var("AZK_CASE_TEST") else { return };
        for probe in probes.split('|') {
            let (raw, expected) = probe.split_once('=').expect("raw=Canonical probe");
            assert_eq!(canonical_case(raw), Some(expected), "case correction for {raw}");
            let english = segment_finishing(raw);
            assert_eq!(english, vec![Token { raw: raw.into(), kind: TokenKind::English }],
                "name must remain one English token: {raw}");
            assert!(canonical_case(expected).is_none(), "explicit capitals must be preserved");
        }
        // Existing clients can also recognize the registered units without the new numeric rule.
        for unit in ["mol", "mmol", "umol", "nmol", "pmol"] {
            let tokens = segment_run(&format!("{unit}no"), style());
            assert_eq!(tokens.first(), Some(&Token { raw: unit.into(), kind: TokenKind::English }));
            assert!(tokens[1..].iter().all(|t| t.kind == TokenKind::Romaji));
            assert_eq!(tokens[1..].iter().map(|t| t.raw.as_str()).collect::<String>(), "no");
        }
    }

    /// 2026-11-06 (英単語＋する、利用者の報告 releasesuru): サ変の形のすぐ前の english_suru_words.txt の語 (試験では release・commit・delete・save) を英字に。
    /// t で終わる語 (commit) は、つ を t と す に分ける。サ変の形が続かない所と、表に無い語 (tame・made・mat) は今のまま
    #[test]
    fn english_words_before_suru_forms() {
        set_test_words(&["google", "test", "hello", "windows", "home", "game", "sushi", "python", "ken", "anki", "shop", "check", "think", "github", "youtube", "type", "main", "push", "chat", "two", "able", "tests", "login"]);
        let finishing = |raw: &str| { FINISHING.set(true); let shown = show(raw); FINISHING.set(false); shown };
        for (raw, expected) in [
            ("releasesuru", "[release]suru"), ("releasesitakedo", "[release]sitakedo"), ("releasesareta", "[release]sareta"),
            ("releasesurugaumakuikanakattakamo", "[release]surugaumakuikanakattakamo"), ("commitsuru", "[commit]suru"),
            ("commitsureba", "[commit]sureba"), ("deletesimasu", "[delete]simasu"), ("saveshite", "[save]shite"),
            ("kinoureleasesita", "kinou[release]sita"), ("releasesitecommitsuru", "[release]site[commit]suru"),
            // 表に無くても、語＋する の全体がローマ字として読めない英単語の表の語 (試験の表の check・think) は英字に
            ("checksuru", "[check]suru"),
            // 全体がふつうの音節で読める語 (commit + suru = こっみつる) は、左が助詞なら
            ("korewocommitsuru", "korewo[commit]suru"),
        ] {
            assert_eq!(finishing(raw), expected, "{raw}");
            assert_eq!(show(raw), expected, "{raw} (打っている途中)");
        }
        // サ変の形の打ちかけ (releasesu) でも、かなが日本語の語にならない英単語 (READABLE_ENGLISH) は英字のまま
        assert_eq!(show("releasesu"), "[release]su");
        // 全体が読める表の語 (home = ほめ) は、english_suru_words.txt に無ければ替えない (ほめする)
        // 全体がふつうの音節で読める語は、左が切れ目でなければ (和文の語の途中かもしれない) まとめない。全体が読めない語 (release の le) は、どこでも
        assert!(!finishing("kacommitsuru").contains("[commit]"), "{}", finishing("kacommitsuru"));
        for raw in ["tamesita", "madesita", "matsuru", "kesuru", "Releasesuru", "homesuru"] {
            let shown = finishing(raw);
            assert!(["[release]", "[tame]", "[made]", "[mat]", "[home]"].iter().all(|w| !shown.contains(w)), "{raw}: {shown}");
        }
        // 語＋する の全体が読めない表の語は、区切りの途中で英字が割れていても (re|star|tsu|ru の形) 1 語に
        let romaji = |raw: &str| Token { raw: raw.into(), kind: TokenKind::Romaji };
        let english = |raw: &str| Token { raw: raw.into(), kind: TokenKind::English };
        assert_eq!(promote_before_suru("checksuru", vec![romaji("che"), romaji("c"), romaji("k"), romaji("su"), romaji("ru")]),
            vec![english("check"), romaji("su"), romaji("ru")]);
        assert_eq!(promote_before_suru("chectsuru", vec![romaji("che"), romaji("c"), romaji("tsu"), romaji("ru")]),
            vec![romaji("che"), romaji("c"), romaji("tsu"), romaji("ru")]);
    }

    fn show(raw: &str) -> String {
        show_with(raw, STANDARD)
    }

    fn show_with(raw: &str, style: Style) -> String {
        segment_with(raw, style)
            .iter()
            .map(|t| match t.kind {
                TokenKind::English => format!("[{}]", t.raw),
                TokenKind::Romaji => t.raw.clone(),
            })
            .collect()
    }

    /// 2026-10-20: c 行 (ca cu co ce ci) は ふつうの音節。ふだん c 行を使わない人 (音ごとの推定) と訓令式の人にだけ英語のしるし
    #[test]
    fn c_row_spellings_are_japanese_unless_the_typist_never_uses_them() {
        set_english_sentence(false);
        for raw in ["cansokusareteiru", "conoyouni", "shianobacuteria", "syougicomawomotiiru", "simoyocotyou", "sincansen", "kaitaco-do", "tsucawareteiru", "nicennteisareteiru", "fucegu"] {
            assert!(!has_english(&segment_with(raw, STANDARD)), "{raw}: {}", show_with(raw, STANDARD));
            // 入れたて (回数なし) の音ごとの推定でも日本語
            let fresh = Style { kunrei_nn: false, adaptive: Some(adaptive_table(&crate::engine::romaji_style::Stats::default())) };
            assert!(!has_english(&segment_with(raw, fresh)), "{raw}: {}", show_with(raw, fresh));
        }
        // か く こ せ を k・s で打ち続けた人には、c 行は英語のしるし (code・cute は英字のまま)
        let k_typist = crate::engine::romaji_style::count(&"kakukosesikakukose".repeat(30));
        let adaptive = Style { kunrei_nn: false, adaptive: Some(adaptive_table(&k_typist)) };
        for word in ["code", "cute", "come"] {
            if !is_word(word) { continue; }
            assert_eq!(show_with(&format!("korehe{word}desu"), adaptive), format!("korehe[{word}]desu"));
        }
        // 大文字で打った語は、ローマ字として読めても英字 (Ken + を。候補にも打ったとおりの形が先に出る)
        assert_eq!(show_with("Kenwomita", STANDARD), "[Ken]womita");
        // 訓令式の人は今までどおり (c は英語のしるし)
        if is_word("code") {
            assert_eq!(show_with("codewokaku", Style { kunrei_nn: true, adaptive: None }), "[code]wokaku");
        }
    }

    /// 2026-10-20: 英単語のすぐ後ろに空白なしで英単語が続く区切りと、英単語 + 助詞 + 英単語 が同点なら、助詞をはさむほう
    #[test]
    fn particle_between_english_words_wins_a_tie_with_a_longer_word() {
        set_english_sentence(false);
        if is_word("detest") && is_word("test") && is_word("haniword") {
            for style in [STANDARD, Style { kunrei_nn: true, adaptive: None }] {
                FINISHING.set(true);
                assert_eq!(show_with("haniworddetestsita", style), "[haniword]de[test]sita");
                FINISHING.set(false);
            }
        }
        // 英単語が 1 つだけのとき (detest + する) は長い語のまま
        if is_word("detest") {
            assert_eq!(show_with("detestsuru", STANDARD), "[detest]suru");
        }
    }

    /// 2026-10-20: 英字の語 + 数字 のすぐ後ろの小文字 1 字 (GPT4o・Pixel8a) は、入力の終わり・を・で の前でだけ英字
    #[test]
    fn single_letter_after_a_model_number() {
        set_english_sentence(false);
        FINISHING.set(true);
        assert_eq!(show_with("GPT4o", STANDARD), "[GPT]4[o]");
        assert_eq!(show_with("GPT-4o", STANDARD), "[GPT][-]4[o]");
        FINISHING.set(false);
        assert_eq!(show_with("GPT4odekaku", STANDARD), "[GPT]4[o]dekaku");
        assert_eq!(show_with("Pixel8awokatta", STANDARD), "[Pixel]8[a]wokatta");
        // 日本語の語の頭と見分けられないもの・数字のあとの日本語は日本語のまま
        assert_eq!(show_with("GPT4otowokiku", STANDARD), "[GPT]4otowokiku");
        assert_eq!(show_with("AI2tsunodannkai", STANDARD), "[AI]2tsunodannkai");
        // 大文字で終わる表の語 (iOS) は和文の中でも 1 語
        if canonical_case("ios") == Some("iOS") {
            assert_eq!(show_with("sorehaiOSnoapuri", STANDARD), "soreha[iOS]noapuri");
            assert_eq!(show_with("kyougaiOSwo", STANDARD), "kyouga[iOS]wo");
        }
        assert_eq!(show_with("CO2nokyuushuu", STANDARD), "[CO]2nokyuushuu");
        assert_eq!(show_with("dai1kai", STANDARD), "dai1kai");
        // 打っている途中の末尾の 1 字は まだ決めない (お の打ちかけかもしれない)
        assert_eq!(show_with("GPT4o", STANDARD), "[GPT]4o");
    }

    /// 2027-01-02: 打ち終えた区切りの使い回しは、打った列が同じあいだだけ。替わったら新しい列の区切りになる
    #[test]
    fn a_finished_run_follows_the_typed_keys() {
        set_test_words(&["google", "test", "hello", "windows", "home", "game", "sushi", "python", "ken", "anki", "shop", "check", "think", "github", "youtube", "type", "main", "push", "chat", "two", "able", "tests", "login"]);
        let mut run = FinishedRun::default();
        assert!(run.tokens("").is_empty());
        for typed in ["kitttehatnki", "kittehatnki", "kittehatnki", "kittehatanki", "githubnuma", "kittehatnki", ""] {
            assert_eq!(run.tokens(typed), segment_finishing(typed).as_slice(), "{typed}");
            assert_eq!(run.tokens(typed).iter().map(|t| t.raw.as_str()).collect::<String>(), typed);
        }
    }

    /// 2027-01-02: 英字の区切りの中の母音を補うとき、区切り直すのは前後 8 音ずつまで。長い文の中でも、その近くだけのときと同じ候補が出る
    #[test]
    fn vowel_repairs_in_english_look_near_the_spot() {
        set_test_words(&["google", "test", "hello", "windows", "home", "game", "sushi", "python", "ken", "anki", "shop", "check", "think", "github", "youtube", "type", "main", "push", "chat", "two", "able", "tests", "login"]);
        let groups = |raw: &str, shift: usize| vowel_repairs_in_english(raw, &segment_finishing(raw), std::time::Duration::MAX).unwrap().into_iter()
            .map(|group| group.into_iter().map(|(at, vowel)| (at - shift, vowel)).collect::<Vec<_>>()).collect::<Vec<_>>();
        let (head, tail) = ("numanonegiwo".repeat(4), "numanonegiwo".repeat(4));
        let (near, long) = ("negihatnkidesu", format!("{head}negihatnkidesu{tail}"));
        assert_eq!(groups(near, 0).len(), 1);
        assert_eq!(groups(&long, head.len()), groups(near, 0));
        let range = |raw: &str| {
            let tokens = segment_finishing(raw);
            let k = tokens.iter().position(|t| t.kind == TokenKind::English && !known_repair_word(&t.raw)).unwrap();
            let (lo, hi) = english_repair_range(&tokens, k);
            (k - lo, hi - k - 1, tokens.len())
        };
        let (before, after, all) = range(&long);
        assert_eq!((before, after), (8, 8));
        assert!(all > 40, "{all}");
        // 英単語・記号の手前で止まる
        assert!(range(&format!("{head}githubnegihatnkidesu")).0 < 8);
        assert!(range(&format!("negihatnkide,{tail}")).1 < 8);
    }

    /// 2026-10-30: 母音を 1 つ多く打った所の候補は、かなの後ろの母音 1 字の音だけ (英字の語の中・直後・並びの頭は除く)
    #[test]
    fn excess_vowel_spots_are_vowels_after_kana() {
        set_english_sentence(false);
        assert_eq!(excess_vowel_spots(&segment_finishing("motsuuutsukushii")), vec![5, 6, 15]);
        assert_eq!(excess_vowel_spots(&segment_finishing("aoi")), vec![1, 2]);
        assert_eq!(excess_vowel_spots(&segment_finishing("kakikukeko")), Vec::<usize>::new());
        if is_word("github") {
            assert!(excess_vowel_spots(&segment_finishing("githubeiriguchi")).iter().all(|&at| at > 6), "{:?}", excess_vowel_spots(&segment_finishing("githubeiriguchi")));
        }
    }

    /// 2026-10-30: 英語の文の途中 (it's + 空白 で確定したあと) の correct. は、すぐ後ろに字が続いても . のまま。日本語の文の中の 1 語のあとは 。
    #[test]
    fn a_period_ends_an_english_sentence_even_without_a_space() {
        set_english_sentence(false);
        if !is_word("correct") { return; }
        let shown = |raw: &str| segment(raw).iter()
            .map(|t| if t.kind == TokenKind::English { format!("[{}]", t.raw) } else { t.raw.clone() }).collect::<Vec<_>>().join("|");
        // 英語の文脈が無いとき (今までどおり): すぐ後ろに字が続く . は 。 の打ち方
        assert!(!shown("correct.tokanozyohaitta.").starts_with("[correct]|[.]"), "{}", shown("correct.tokanozyohaitta."));
        note_sentence_commit(true, false, true);
        assert!(shown("correct.tokanozyohaitta.").starts_with("[correct]|[.]"), "{}", shown("correct.tokanozyohaitta."));
        assert!(shown("correct.").ends_with("[.]") || shown("correct.") == "[correct.]", "{}", shown("correct."));
        set_english_sentence(false);
        // 日本語の文の中の英単語のあと
        assert!(!shown("korehagithub.").ends_with("[.]"), "{}", shown("korehagithub."));
    }

    /// 2026-10-30: 英語の短縮形は 1 つの英字の語 (Space で確定と空白、英語の文の文脈も続く)。n't の n を ん にしない
    #[test]
    fn contractions_are_one_english_word() {
        set_english_sentence(false);
        if !is_word("it") || !is_word("do") || !is_word("you") { return; }
        let show = |raw: &str| segment_finishing(raw).iter()
            .map(|t| if t.kind == TokenKind::English { format!("[{}]", t.raw) } else { t.raw.clone() }).collect::<Vec<_>>().join("|");
        for word in ["it's", "I'm", "don't", "can't", "you're", "we'll", "I've", "she'd", "doesn't", "won't", "That's", "let's"] {
            assert_eq!(show(word), format!("[{word}]"), "{word}");
        }
        assert_eq!(show("koreit's"), "ko|re|[it's]");
        assert_eq!(show("don'tdesu"), "[don't]|de|su");
        // 打っている途中 (' のあとをまだ打っていない) は今までどおり
        assert!(segment("don'").iter().all(|t| t.raw != "don'"));
        // 短縮形でないもの: 知らない語・' だけ
        assert!(!show("xyz'q").contains("[xyz'q]"));
        assert!(!show("'s").contains("['s]"));
    }

    /// 2026-10-30: 文の終わりの母音を落とした入力 (たべ + t・して + t) で Space を押しても、前のかなを英字の語に取り込まない
    /// (打っている途中の区切りのまま、末尾は読めない子音 1 字)。表の 4 字以上の語・並びの頭や助詞の後ろの語・子音の重なる名前は今までどおり英字
    #[test]
    fn a_trailing_stray_consonant_does_not_pull_kana_into_english() {
        set_english_sentence(false);
        if !is_word("bet") || !is_word("stock") || !is_word("pickup") || !is_word("today") { return; }
        let show = |raw: &str| segment_finishing(raw).iter()
            .map(|t| if t.kind == TokenKind::English { format!("[{}]", t.raw) } else { t.raw.clone() }).collect::<String>();
        assert_eq!(show("tabet"), "tabet");
        assert_eq!(show("sitekurerut"), "sitekurerut");
        assert_eq!(show("tasukar"), "tasukar");
        assert_eq!(show("gyuunyuunostockkiretetay"), "gyuunyuuno[stock]kiretetay");
        assert_eq!(show("ekidepickupsitekurerutotasukar"), "ekide[pickup]sitekurerutotasukar");
        assert_eq!(show("today"), "[today]");
        assert_eq!(show("my"), "[my]");
        assert_eq!(show("watasihamy"), "watasiha[my]");
        assert_eq!(show("korehanec"), "koreha[nec]");
        assert_eq!(show("boxcryptor"), "[boxcryptor]");
        if is_word("github") { assert_eq!(show("korehagithub"), "koreha[github]"); }
        // 末尾が打ちかけでない入力・n で終わる入力は変えない
        assert_eq!(show("tabete"), "tabete");
        assert_eq!(show("pickup"), "[pickup]");
    }

    /// 2026-10-21: かなが日本語の語にならない英単語 (english_boundary_words.txt) は、語の切れ目に収まっているときだけ英語
    #[test]
    fn readable_english_words_at_word_boundaries() {
        set_english_sentence(false);
        if !words().boundary.contains("issue") || !words().boundary.contains("see") { return; }
        for style in [STANDARD, Style { kunrei_nn: true, adaptive: None }] {
            assert_eq!(show_with("githubnoissuewomiru", style), "[github]no[issue]womiru");
            assert_eq!(show_with("githubnoissue", style), "[github]noissue", "打っている途中の末尾はまだ決めない");
            FINISHING.set(true);
            assert_eq!(show_with("githubnoissue", style), "[github]no[issue]");
            // 前が日本語の語の中の音節 (その・二度目 の の・に) なら英字にしない
            if words().boundary.contains("gore") { assert_eq!(show_with("sonogorenobo", style), "sonogorenobo"); }
            if words().boundary.contains("dome") { assert_eq!(show_with("nidomeno", style), "nidomeno"); }
            assert_eq!(show_with("see", style), "[see]");
            FINISHING.set(false);
            assert_eq!(show_with("see", style), "see");
            assert_eq!(show_with("see,", style), "[see],");
            // 語の途中 (前か後ろが助詞でない) は日本語のまま
            assert_eq!(show_with("isseeni", style), "isseeni");
        }
    }

    /// 2026-10-20: english_case.txt の ~ の行 (普通の英単語と同じ綴りの名前) は別の表。いつも直す表には入れない
    #[test]
    fn other_case_form_offers_the_form_not_shown() {
        // 2026-12-05 (#20): 自作の表 (trevlin はふつうの英単語で、和文につながるときだけ Trevlin。zentrix は製品名だけの語)
        let ordinary = |w: &str| w == "trevlin";
        let context = |w: &str| (w == "trevlin").then(|| "Trevlin".to_string());
        assert_eq!(other_case_form_with("trevlin", "Trevlin", ordinary, context).as_deref(), Some("trevlin"));
        assert_eq!(other_case_form_with("trevlin", "trevlin", ordinary, context).as_deref(), Some("Trevlin"));
        // 製品名だけの語の小文字の形・表に無い語・大文字を交ぜて打った語は出さない
        assert_eq!(other_case_form_with("zentrix", "ZenTrix", ordinary, context), None);
        assert_eq!(other_case_form_with("plumbo", "plumbo", ordinary, context), None);
        assert_eq!(other_case_form_with("Trevlin", "Trevlin", ordinary, context), None);
        // 数字のすぐ後ろの語は、数字を除いた部分で決めて数字を付け直す。数字だけの並びは無い
        assert_eq!(other_case_form_with("5trevlin", "5trevlin", ordinary, context).as_deref(), Some("5Trevlin"));
        assert_eq!(other_case_form_with("5trevlin", "5Trevlin", ordinary, context).as_deref(), Some("5trevlin"));
        assert_eq!(other_case_form_with("8317", "8317", ordinary, context), None);
    }

    /// 2026-12-29: 回数から足した略語は、大文字にするだけで、打ち間違いの直しでは英単語に数えない
    #[test]
    fn case_only_abbreviations_are_not_words_for_repairs() {
        assert!(case_only_abbreviation("nhk", "NHK"));
        assert!(case_only_abbreviation("atm", "ATM"));
        assert!(!case_only_abbreviation("vpn", "VPN"));
        assert!(!case_only_abbreviation("zoom", "Zoom"));
        assert!(!case_only_abbreviation("windows", "Windows"));
    }

    /// 2026-12-29: 打ち間違いの直しの採点には、回数から足した略語を小文字のまま渡す
    #[test]
    fn repairs_are_scored_with_abbreviations_as_typed() {
        let form = |w: &str| match w { "nhk" => Some("NHK"), "atm" => Some("ATM"), _ => None };
        assert_eq!(reading_for_scoring_with("NHKでみる", "nhkdemiru", form), "nhkでみる");
        assert_eq!(reading_for_scoring_with("えきのATMとNHK", "ekinoatmtonhk", form), "えきのatmとnhk");
        // 自分で大文字にした語・ほかの決まりで大文字になった語・長い語の一部は替えない
        assert_eq!(reading_for_scoring_with("NHKでみる", "NHKdemiru", form), "NHKでみる");
        assert_eq!(reading_for_scoring_with("VPNとATMs", "vpntoatms", form), "VPNとATMs");
        assert_eq!(reading_for_scoring_with("", "", form), "");
    }

    #[test]
    fn japanese_context_case_table_is_separate() {
        let text = "# 説明\n~Windows\nGitHub\n~Zoom\n~two words\n";
        let context = parse_japanese_context_case(text);
        assert_eq!(context.get("windows").map(String::as_str), Some("Windows"));
        assert_eq!(context.get("zoom").map(String::as_str), Some("Zoom"));
        assert!(!context.contains_key("github"));
        let always = parse_case_table(text);
        assert_eq!(always.get("github").map(String::as_str), Some("GitHub"));
        assert!(!always.contains_key("windows"));
    }

    /// 日本語の文をローマ字に直したもので、1 文字ずつ打った途中の状態も含めて
    /// 英語と誤判定される箇所を数える (AZK_WORDS_DIR と AZK_ROMAJI_TEST を指定したときだけ)
    #[test]
    fn false_positives_on_prompts() {
        let (Ok(_), Ok(path)) = (std::env::var("AZK_WORDS_DIR"), std::env::var("AZK_ROMAJI_TEST")) else { return };
        let text = std::fs::read_to_string(path).unwrap();
        let (mut lines, mut final_hits, mut prefix_hits, mut finished_hits) = (0, 0, 0, 0);
        let mut examples = vec![];
        for line in text.lines() {
            lines += 1;
            let tokens = segment(line);
            FINISHING.set(true);
            let finished = segment(line);
            FINISHING.set(false);
            if has_english(&finished) { finished_hits += 1; }
            if has_english(&tokens) {
                final_hits += 1;
                if examples.len() < 40 {
                    let shown: String = tokens.iter().map(|t| if t.kind == TokenKind::English { format!("[{}]", t.raw) } else { t.raw.clone() }).collect();
                    examples.push(shown);
                }
            }
            for k in 1..line.len() {
                let prefix = segment(&line[..k]);
                if has_english(&prefix) {
                    prefix_hits += 1;
                    if examples.len() < 40 {
                        let words: Vec<&str> = prefix.iter().filter(|t| t.kind == TokenKind::English).map(|t| t.raw.as_str()).collect();
                        examples.push(format!("prefix line={lines} end={k} words={words:?}"));
                    }
                    break;
                }
            }
        }
        let report = format!("lines={lines} final_english={final_hits} any_prefix_english={prefix_hits} finished_english={finished_hits}\n{}", examples.join("\n"));
        let out = std::env::var("AZK_FP_OUT").map(std::path::PathBuf::from).unwrap_or_else(|_| std::env::temp_dir().join("auto_english_fp.txt"));
        std::fs::write(out, report).unwrap();
        // 打ち終えた文が英語と判定されたら失敗 (途中の誤判定は数だけ報告する)
        assert_eq!(final_hits, 0, "英語と誤判定した文がある: {}", examples.join(" / "));
        assert_eq!(finished_hits, 0, "確定時に英語と誤判定した文がある");
    }

    /// 2026-10-14: 英単語の後ろの , . の判定を、Sonnet に作らせた判定に困りそうな文で試す (AZK_PUNCT_CASES を指定したときだけ)。
    /// 入力は 1 行 1 件の「番号\t前の文字列\t打つ列」。前を読めるアプリ (readable) と読めないアプリ (terminal: 前の文字列を
    /// 確定した履歴として渡す) の 2 通りで区切り、英字の語を \u{1}…\u{2} で囲んだ形を書き出す
    #[test]
    fn dev_punctuation_cases() {
        let (Ok(_), Ok(path), Ok(out)) = (std::env::var("AZK_WORDS_DIR"), std::env::var("AZK_PUNCT_CASES"), std::env::var("AZK_PUNCT_OUT")) else { return };
        let text = std::fs::read_to_string(path).unwrap();
        let mut report = String::new();
        for line in text.lines() {
            let mut fields = line.split('\t');
            let (Some(id), Some(before), Some(raw)) = (fields.next(), fields.next(), fields.next()) else { continue };
            for mode in ["readable", "terminal"] {
                note_commit(None);
                if mode == "readable" {
                    set_text_before(Some((before, true)));
                } else {
                    if !before.is_empty() { note_commit(Some(before)); }
                    set_text_before(None);
                }
                // 英字の語は \u{1}…\u{2} で囲む ([ ] は 「 」 を打つ列に出てくるため)
                let shown: String = segment(raw).iter().map(|t| if t.kind == TokenKind::English { format!("\u{1}{}\u{2}", t.raw) } else { t.raw.clone() }).collect();
                report.push_str(&format!("{id}\t{mode}\t{shown}\n"));
            }
        }
        note_commit(None);
        set_text_before(Some(("", true)));
        std::fs::write(out, report).unwrap();
    }

    /// 音ごとの推定 (romaji_style = auto) と今までの方式を比べる (AZK_WORDS_DIR と AZK_REPLAY_DIR を指定したときだけ)。
    /// 日本語の文を 4 通りの打ち方 (訓令式＋nn・ヘボン式＋n・混ぜた 2 通り) に直し、1 行ずつ「判定してから数える」順に流す。
    /// 誤検出 (打ち終えた文・打っている途中) と、最後の回数での英単語の検出率を、方式ごとに書き出す
    #[test]
    fn adaptive_replay() {
        use crate::engine::romaji_style::{count, simulate, Stats};
        let (Ok(_), Ok(dir)) = (std::env::var("AZK_WORDS_DIR"), std::env::var("AZK_REPLAY_DIR")) else { return };
        let dir = std::path::Path::new(&dir);
        let base = std::fs::read_to_string(dir.join("romaji_test_kunrei.txt")).unwrap();
        // 打ち方: 音 → 綴り (sokuon は次の音の頭の子音を重ねる)
        let profiles: Vec<(&str, Vec<(&str, &str)>)> = vec![
            ("kunrei_nn", vec![]),
            ("hepburn_n", vec![("si", "shi"), ("ti", "chi"), ("tu", "tsu"), ("zi", "ji"), ("hu", "fu"), ("sya", "sh"), ("tya", "ch"), ("zya", "j"), ("n", "n")]),
            ("mix_si_chi_fu_ja_n", vec![("ti", "chi"), ("zi", "ji"), ("hu", "fu"), ("tya", "ch"), ("zya", "j"), ("n", "n")]),
            ("mix_shi_ti_tsu_nn", vec![("si", "shi"), ("tu", "tsu"), ("sya", "sh")]),
            // 前半は訓令式＋nn、後半はヘボン式＋n (打ち方を変えた人・家族で使う PC)。忘却で追いつけるか
            ("switch_kunrei_to_hepburn", vec![("si", "shi"), ("ti", "chi"), ("tu", "tsu"), ("zi", "ji"), ("hu", "fu"), ("sya", "sh"), ("tya", "ch"), ("zya", "j"), ("n", "n")]),
            // 2026-10-20: か く こ せ し を c で打つ人 (ca cu co ce ci)。半分だけ c で打つ人 (写経の文の組のように混ぜる人) も
            ("c_row", vec![("ka", "ca"), ("ku", "cu"), ("ko", "co"), ("se", "ce"), ("si", "ci")]),
            ("c_row_half", vec![("ka", "ca|ka"), ("ku", "cu|ku"), ("ko", "co|ko"), ("se", "ce|se"), ("si", "ci|si")]),
        ];
        let reromanize = |line: &str, choice: &[(&str, &str)]| -> String {
            let units = simulate(line);
            let mut keys: Vec<String> = units.iter().map(|u| u.keys.clone()).collect();
            // "ca|ka" は 1 回ごとに交互に使う
            let mut turn = 0usize;
            for (k, unit) in units.iter().enumerate() {
                let mut pick = |g: &str| choice.iter().find(|(c, _)| *c == g).map(|(_, v)| {
                    turn += 1;
                    let options: Vec<&str> = v.split('|').collect();
                    options[turn % options.len()]
                });
                let new = match unit.kana.as_str() {
                    "か" => pick("ka").map(|v| v.to_string()),
                    "く" => pick("ku").map(|v| v.to_string()),
                    "こ" => pick("ko").map(|v| v.to_string()),
                    "せ" => pick("se").map(|v| v.to_string()),
                    "し" => pick("si").map(|v| v.to_string()),
                    "ち" => pick("ti").map(|v| v.to_string()),
                    "つ" => pick("tu").map(|v| v.to_string()),
                    "じ" => pick("zi").map(|v| v.to_string()),
                    "ふ" => pick("hu").map(|v| v.to_string()),
                    "しゃ" | "しゅ" | "しょ" => pick("sya").map(|v| format!("{v}{}", &unit.keys[unit.keys.len() - 1..])),
                    "ちゃ" | "ちゅ" | "ちょ" => pick("tya").map(|v| format!("{v}{}", &unit.keys[unit.keys.len() - 1..])),
                    "じゃ" | "じゅ" | "じょ" => pick("zya").map(|v| format!("{v}{}", &unit.keys[unit.keys.len() - 1..])),
                    "ん" if unit.keys == "nn" => {
                        let next_consonant = units.get(k + 1).and_then(|u| u.keys.chars().next()).is_some_and(|c| c.is_ascii_alphabetic() && !"aiueoyn".contains(c));
                        pick("n").filter(|_| next_consonant).map(|v| v.to_string())
                    }
                    _ => None,
                };
                if let Some(new) = new {
                    keys[k] = new;
                }
            }
            // 促音の重ねは次の音の頭に合わせる (っち = tchi)
            for k in 0..units.len() {
                if units[k].kana == "っ" && units[k].keys.len() == 1 && k + 1 < units.len() {
                    let first = keys[k + 1].chars().next().unwrap_or('t');
                    keys[k] = if keys[k + 1].starts_with("ch") { "t".into() } else { first.to_string() };
                }
            }
            keys.concat()
        };
        let scowl = std::fs::read_to_string(std::path::Path::new(&std::env::var("AZK_WORDS_DIR").unwrap()).join("english_words_scowl.txt")).unwrap();
        let probes: Vec<String> = scowl
            .lines()
            .map(|w| w.trim())
            .filter(|w| (4..=9).contains(&w.len()) && w.chars().all(|c| c.is_ascii_lowercase()))
            .filter(|w| ["shi", "chi", "tsu", "ji", "sh", "ch", "j", "f"].iter().any(|s| w.contains(s)) || w.as_bytes().windows(2).any(|p| p[0] == b'n' && !b"aiueoyn".contains(&p[1])))
            .map(|w| w.to_string())
            .collect();
        let english_rate = |style: Style| -> f64 {
            let hit = probes.iter().filter(|w| has_english(&segment_with(&format!("korehe{w}"), style))).count();
            hit as f64 / probes.len() as f64
        };
        // 2026-10-20: c で始まる音 (ca co cu ce ci。ch・ck は除く) を含む英単語 (code・cute・cake)。c 行の綴りを日本語として読むようにしたため
        let c_probes: Vec<String> = scowl.lines().map(|w| w.trim())
            .filter(|w| (3..=9).contains(&w.len()) && w.chars().all(|c| c.is_ascii_lowercase()))
            .filter(|w| w.as_bytes().windows(2).any(|p| p[0] == b'c' && b"aiueo".contains(&p[1])))
            .map(|w| w.to_string()).collect();
        let c_rate = |style: Style| -> f64 {
            let hit = c_probes.iter().filter(|w| has_english(&segment_with(&format!("korehe{w}"), style))).count();
            hit as f64 / c_probes.len() as f64
        };
        let mut report = format!("probes={} (shi chi tsu j sh ch f や n+子音 を含む英単語 4〜9 文字、korehe+語)、c_probes={} (ca co cu ce ci を含む英単語 3〜9 文字)\n", probes.len(), c_probes.len());
        // AZK_REPLAY_LIMITS: 例外を当てる語の長さの上限を、方式によらず固定して比べる (カンマ区切り。0 = ふだんどおり)
        let limits: Vec<usize> = std::env::var("AZK_REPLAY_LIMITS").map(|s| s.split(',').map(|x| x.parse().unwrap()).collect()).unwrap_or(vec![0]);
        for limit in limits {
        EXCEPTION_MAX_LEN.set((limit > 0).then_some(limit));
        report += &format!("\n######## 例外を当てる語の長さの上限 = {}\n", if limit == 0 { "ふだんどおり (auto は 3、ほかはなし)".to_string() } else { limit.to_string() });
        // 2026-10-21: AZK_REPLAY_EVERY=N で N 行に 1 行だけ判定する (回数はすべての行で数える。全部だと数時間かかる)。AZK_REPLAY_PROFILES で打ち方を選ぶ (カンマ区切り)
        let every: usize = std::env::var("AZK_REPLAY_EVERY").ok().and_then(|s| s.parse().ok()).unwrap_or(1).max(1);
        let selected: Option<Vec<String>> = std::env::var("AZK_REPLAY_PROFILES").ok().filter(|s| !s.is_empty()).map(|s| s.split(',').map(str::to_string).collect());
        report += &format!("判定する行: {every} 行に 1 行\n");
        for (name, choice) in &profiles {
            if selected.as_ref().is_some_and(|names| !names.iter().any(|n| n == name)) { continue; }
            let started = std::time::Instant::now();
            let half = base.lines().count() / 2;
            let lines: Vec<String> = base
                .lines()
                .enumerate()
                .map(|(k, l)| if name.starts_with("switch") && k < half { l.to_string() } else { reromanize(l, choice) })
                .collect();
            let (mut fin_late, mut late_examples) = (0usize, vec![]);
            let mut stats = Stats::default();
            // 1 日に 20 行打つとみなす
            let mut stats_day = 0.0;
            let (mut fin, mut pre) = (vec![0usize; 3], vec![0usize; 3]);
            let mut examples = vec![];
            let mut pre_examples: Vec<String> = vec![];
            // 2026-10-25: AZK_REPLAY_FP_DUMP を指定したら、打ち終えた文の誤検出を方式ごとにすべて書き出す (fp_<打ち方>.txt。どの語で外れたかを見る)
            let mut fp_dump = String::new();
            for (index, line) in lines.iter().enumerate() {
                let styles = [STANDARD, Style { kunrei_nn: true, adaptive: None }, Style { kunrei_nn: false, adaptive: Some(adaptive_table(&stats)) }];
                for (s, style) in styles.iter().enumerate() {
                    if index % every != 0 { break; }
                    let tokens = segment_with(line, *style);
                    if has_english(&tokens) {
                        fin[s] += 1;
                        if std::env::var("AZK_REPLAY_FP_DUMP").is_ok() {
                            fp_dump += &format!("{}\t{}\n", ["standard", "kunrei_nn", "auto"][s], tokens.iter().map(|t| if t.kind == TokenKind::English { format!("[{}]", t.raw) } else { t.raw.clone() }).collect::<String>());
                        }
                        if s == 2 && name.starts_with("switch") && index >= half + 300 {
                            fin_late += 1;
                            if late_examples.len() < 5 {
                                late_examples.push(line.clone());
                            }
                        }
                        if s == 2 && examples.len() < 15 {
                            examples.push(tokens.iter().map(|t| if t.kind == TokenKind::English { format!("[{}]", t.raw) } else { t.raw.clone() }).collect::<String>());
                        }
                    }
                    if let Some(k) = (1..line.len()).find(|&k| has_english(&segment_with(&line[..k], *style))) {
                        pre[s] += 1;
                        if s == 2 && pre_examples.len() < 10 {
                            pre_examples.push(segment_with(&line[..k], *style).iter().map(|t| if t.kind == TokenKind::English { format!("[{}]", t.raw) } else { t.raw.clone() }).collect::<String>());
                        }
                    }
                }
                // 1 行 = 1 日とみなして忘却も効かせる (本番の record と同じ足し方)
                stats.add_with_decay(&count(line), stats_day);
                stats_day += 1.0 / 20.0;
            }
            if name.starts_with("switch") {
                report += &format!("\n(切り替えから 300 行より後の auto の誤検出: {fin_late} {:?})", late_examples);
            }
            let table = adaptive_table(&stats);
            let penalties: Vec<String> = ADAPTIVE.iter().zip(table.iter()).filter(|(_, p)| **p > 0).map(|((s, _, _), p)| format!("{s}={:.2}", *p as f64 / 100.0)).collect();
            let adaptive = Style { kunrei_nn: false, adaptive: Some(table) };
            if let Ok(dump) = std::env::var("AZK_REPLAY_DUMP") {
                let missed: Vec<String> = probes.iter().filter(|w| !has_english(&segment_with(&format!("korehe{w}"), adaptive))).map(|w| {
                    let shown: String = segment_with(&format!("korehe{w}"), adaptive).iter().map(|t| if t.kind == TokenKind::English { format!("[{}]", t.raw) } else { t.raw.clone() }).collect();
                    format!("{w}\t{shown}")
                }).collect();
                std::fs::write(format!("{dump}_{name}.txt"), missed.join("\n")).unwrap();
            }
            let shown_examples: Vec<String> = examples.iter().cloned().chain(pre_examples.iter().map(|e| format!("(途中) {e}"))).collect();
            report += &format!(
                "\n== {name} ({} 行、{:.0} 秒)\n誤検出 打ち終えた文: standard={} kunrei_nn={} auto={}\n誤検出 途中で一度でも: standard={} kunrei_nn={} auto={}\n英単語の検出率: standard={:.3} kunrei_nn={:.3} auto={:.3}\nc を含む英単語の検出率: standard={:.3} kunrei_nn={:.3} auto={:.3}\n最後の加点: {}\n{}\n",
                lines.len(), started.elapsed().as_secs_f64(), fin[0], fin[1], fin[2], pre[0], pre[1], pre[2],
                english_rate(STANDARD), english_rate(Style { kunrei_nn: true, adaptive: None }), english_rate(adaptive),
                c_rate(STANDARD), c_rate(Style { kunrei_nn: true, adaptive: None }), c_rate(adaptive),
                penalties.join(" "), shown_examples.join("\n")
            );
            let cases = ["anpanmantyoko", "tenpura", "sinbun", "shinbun", "shinbunwoyomu", "sinnbunnwoyomu", "kanpeki", "sanpo", "senpai", "konbini", "tanpopo", "shinkansen", "chanto", "kinjo", "jinja", "shopni", "chromedekensaku", "ankiwosuru", "fontwokaeru", "shellde", "pushsita", "branchwokiru", "jsondekaku", "functionwokaku", "checkshite"];
            let shown: Vec<String> = cases.iter().map(|c| segment_with(c, adaptive).iter().map(|t| if t.kind == TokenKind::English { format!("[{}]", t.raw) } else { t.raw.clone() }).collect::<String>()).collect();
            let shown_k: Vec<String> = cases.iter().map(|c| segment_with(c, Style { kunrei_nn: true, adaptive: None }).iter().map(|t| if t.kind == TokenKind::English { format!("[{}]", t.raw) } else { t.raw.clone() }).collect::<String>()).collect();
            report += &format!("例 auto: {}\n例 kunrei_nn: {}\n", shown.join(" "), shown_k.join(" "));
            // 2026-10-24: 打ち方 1 つごとに書き出す (PC が眠って止まっても、終わった打ち方の結果は残す)
            std::fs::write(dir.join("adaptive_replay.txt"), &report).unwrap();
            if std::env::var("AZK_REPLAY_FP_DUMP").is_ok() {
                std::fs::write(dir.join(format!("fp_{name}.txt")), &fp_dump).unwrap();
            }
        }
        }
        EXCEPTION_MAX_LEN.set(None);
        std::fs::write(dir.join("adaptive_replay.txt"), report).unwrap();
    }

    /// 単語リスト (1 行 1 語、タブの後ろは無視) のうち、ローマ字として最後まで読める語を書き出す (AZK_READABLE_IN / AZK_READABLE_OUT)
    #[test]
    fn dump_readable() {
        let (Ok(input), Ok(output)) = (std::env::var("AZK_READABLE_IN"), std::env::var("AZK_READABLE_OUT")) else { return };
        let style = STANDARD;
        let text = std::fs::read_to_string(input).unwrap();
        let mut out = String::new();
        for line in text.lines() {
            let word = line.split('\t').next().unwrap_or("");
            let (tokens, flags) = segment_run_raw(word, style);
            if !word.is_empty() && tokens.iter().all(|t| t.kind == TokenKind::Romaji) && !flags.iter().any(|f| *f) {
                out += line;
                out.push('\n');
            }
        }
        std::fs::write(output, out).unwrap();
    }

    #[test]
    fn debug_adaptive() {
        let (Ok(_), Ok(text)) = (std::env::var("AZK_WORDS_DIR"), std::env::var("AZK_DEBUG_ADAPTIVE")) else { return };
        let kunrei = crate::engine::romaji_style::count(&"sitatukatteziyuunisyabettannmonohutatu".repeat(400));
        let a = Style { kunrei_nn: false, adaptive: Some(adaptive_table(&kunrei)) };
        let mut out = String::new();
        for line in text.split('|') {
            let (raw, flags) = segment_run_raw(line, a);
            out += &format!("{line}: final={} raw={:?} flags={:?}\n", show_with(line, a), raw.iter().map(|t| format!("{}{}", if t.kind == TokenKind::English { "E:" } else { "" }, t.raw)).collect::<Vec<_>>(), flags);
        }
        std::fs::write(std::env::temp_dir().join("debug_adaptive.txt"), out).unwrap();
    }

    /// 2026-12-03: 並びの頭の母音だけの かな + 子音で終わる英字のかたまり + 助詞 は、頭の母音も英字に (uuid・oauth)。頭が子音の音節 (guid の gu・usoid の uso)、
    /// 英字のかたまりが無い読める並び (うい・いお・あいお・いであ) は今までどおり
    #[test]
    fn vowel_head_joins_the_following_latin_chunk() {
        set_test_words(&["google", "test", "hello"]);
        set_english_sentence(false);
        assert_eq!(show("uuidwotukau"), "[uuid]wotukau");
        assert!(show("oauthdekakuninsuru").starts_with("[oauth]de"), "{}", show("oauthdekakuninsuru"));
        for raw in ["guidwotukau", "usoidesu"] {
            assert!(!show(raw).starts_with('['), "{raw}: {}", show(raw));
        }
        for raw in ["uiwokaizensuru", "iowokaizensuru", "aiowotukau", "ideawodasu"] {
            assert!(!show(raw).contains('['), "{raw}: {}", show(raw));
        }
        // 頭のかたまりだけを見る (表を引かない純粋な形)
        let t = |raw: &str, kind| Token { raw: raw.into(), kind };
        let out = extend_vowel_head("uuidwo", vec![t("u", TokenKind::Romaji), t("u", TokenKind::Romaji), t("id", TokenKind::English), t("wo", TokenKind::Romaji)]);
        assert_eq!(out.iter().map(|x| (x.raw.as_str(), x.kind == TokenKind::English)).collect::<Vec<_>>(), vec![("uuid", true), ("wo", false)]);
        let kept = extend_vowel_head("uiwo", vec![t("u", TokenKind::Romaji), t("i", TokenKind::Romaji), t("wo", TokenKind::Romaji)]);
        assert_eq!(kept.len(), 3);
    }

    /// 2026-12-03 (まとめ役 01:30): 助詞のすぐ後ろの母音だけの かな も頭とみる (この uuid)。な のすぐ後ろ (ランダムな uuid) は VOWEL_HEAD_AFTER_NA しだい
    /// (入れる形・入れない形の両方を見る)。打ち落としの形 (kanojowoo + it + dekita、置いて の e の打ち落とし) は、どちらでも正しくないまま形だけ替わる
    #[test]
    fn vowel_head_after_a_particle() {
        set_test_words(&["google", "test", "hello"]);
        set_english_sentence(false);
        assert_eq!(show("konouuidwotukau"), "kono[uuid]wotukau");
        let t = |raw: &str, kind| Token { raw: raw.into(), kind };
        let r = |raw: &str| t(raw, TokenKind::Romaji);
        let shown = |v: Vec<Token>| v.iter().map(|x| if x.kind == TokenKind::English { format!("[{}]", x.raw) } else { x.raw.clone() }).collect::<String>();
        let na = || vec![r("ra"), r("n"), r("da"), r("mu"), r("na"), r("u"), r("u"), t("id", TokenKind::English), r("wo"), r("sa")];
        assert_eq!(shown(extend_vowel_head_with("randamunauuidwosa", na(), true, true)), "randamuna[uuid]wosa", "な を入れる形");
        assert_eq!(shown(extend_vowel_head_with("randamunauuidwosa", na(), true, false)), "randamunauu[id]wosa", "な を入れない形");
        let typo = || vec![r("ka"), r("no"), r("jo"), r("wo"), r("o"), t("it", TokenKind::English), r("de"), r("ki")];
        assert_eq!(shown(extend_vowel_head_with("kanojowooitdeki", typo(), true, true)), "kanojowo[oit]deki", "打ち落としの形は形だけ替わる");
        assert_eq!(shown(extend_vowel_head_with("kanojowooitdeki", typo(), false, true)), "kanojowoo[it]deki", "頭だけの決まりでは今のまま");
        // 助詞の後ろでも、英字のかたまりのあとが助詞でなければ今のまま (sorewou + id + kesu)
        let mid = vec![r("so"), r("re"), r("wo"), r("u"), t("id", TokenKind::English), r("ke"), r("su")];
        assert_eq!(shown(extend_vowel_head_with("sorewouidkesu", mid, true, true)), "sorewou[id]kesu");
        // 5 字以上の英字のかたまりは、前の母音を取り込まない (kinou の u は 昨日 の う。助詞の後ろでも頭でも)
        let long = || vec![r("ki"), r("no"), r("u"), t("dynabook", TokenKind::English), r("wo")];
        assert_eq!(shown(extend_vowel_head_with("kinoudynabookwo", long(), true, true)), "kinou[dynabook]wo");
        assert_eq!(shown(extend_vowel_head_with("udynabookwo", long().split_off(2), true, true)), "u[dynabook]wo");
    }

    /// 2026-12-11: 並びの頭の母音 1 字 + 表の英単語 (長さを問わない)、読める英単語 + 読めない英単語 は、頭の かな も英字に。
    /// 頭が 3 字の母音 (あおい + screen)・頭が表の語でない かな・後ろが名前・後ろが助詞でない・並びの頭でない は今のまま
    #[test]
    fn head_kana_joins_the_following_english_word() {
        let t = |raw: &str, kind| Token { raw: raw.into(), kind };
        let r = |raw: &str| t(raw, TokenKind::Romaji);
        let e = |raw: &str| t(raw, TokenKind::English);
        let shown = |v: Vec<Token>| v.iter().map(|x| if x.kind == TokenKind::English { format!("[{}]", x.raw) } else { x.raw.clone() }).collect::<String>();
        let lexicon = |w: &str| ["wallet", "reader", "name", "space", "base", "class", "screen", "python", "sore"].contains(&w);
        let name = |w: &str| w == "python";
        let common = |w: &str| w == "sore";
        let join = |run: &str, tokens: Vec<Token>| shown(join_head_into_english_with(run, tokens, true, true, lexicon, name, common));
        // (一) 母音 1 字 + 5 字以上の表の語
        assert_eq!(join("ewalletdeharau", vec![r("e"), e("wallet"), r("de"), r("ha"), r("ra"), r("u")]), "[ewallet]deharau");
        assert_eq!(join("ereaderniireru", vec![r("e"), e("reader"), r("ni"), r("i"), r("re"), r("ru")]), "[ereader]niireru");
        assert_eq!(join("ewallet", vec![r("e"), e("wallet")]), "[ewallet]");
        // (二) 読める英単語 + 読めない英単語
        assert_eq!(join("namespacegaaru", vec![r("na"), r("me"), e("space"), r("ga"), r("a"), r("ru")]), "[namespace]gaaru");
        assert_eq!(join("baseclasssuru", vec![r("ba"), r("se"), e("class"), r("su"), r("ru")]), "[baseclass]suru");
        assert_eq!(join("baseclassdake", vec![r("ba"), r("se"), e("class"), r("da"), r("ke")]), "[baseclass]dake");
        // 頭が 3 字の母音 (あおい + screen) は今のまま (4 字までのかたまりは extend_vowel_head の決まり)
        assert_eq!(join("aoiscreenda", vec![r("a"), r("o"), r("i"), e("screen"), r("da")]), "aoi[screen]da");
        // 母音 1 字 + 母音で始まる英単語 (あい + con が a + icon に区切られた形) は今のまま
        let lexicon2 = |w: &str| lexicon(w) || w == "icon";
        assert_eq!(shown(join_head_into_english_with("aiconde", vec![r("a"), e("icon"), r("de")], true, true, lexicon2, name, common)), "a[icon]de");
        // 頭が表の語でない かな (きのう + space)・後ろが名前 (それ + python・え + python) は今のまま
        assert_eq!(join("kinouspacegaaru", vec![r("ki"), r("no"), r("u"), e("space"), r("ga"), r("a"), r("ru")]), "kinou[space]gaaru");
        assert_eq!(join("sorepythonda", vec![r("so"), r("re"), e("python"), r("da")]), "sore[python]da");
        assert_eq!(join("epythonda", vec![r("e"), e("python"), r("da")]), "e[python]da");
        // 英単語のあとが助詞・する などでない (ra)、後ろが表に無い・読める並び は今のまま
        assert_eq!(join("ewalletrasii", vec![r("e"), e("wallet"), r("ra"), r("si"), r("i")]), "e[wallet]rasii");
        assert_eq!(join("ezwalletwo", vec![r("e"), e("zwallet"), r("wo")]), "e[zwallet]wo");
        assert_eq!(join("homenamega", vec![r("ho"), r("me"), e("name"), r("ga")]), "home[name]ga");
        // 並びの頭でない (かな + の + 母音 1 字) は今のまま
        assert_eq!(join("konoewalletwo", vec![r("ko"), r("no"), r("e"), e("wallet"), r("wo")]), "konoe[wallet]wo");
        // 大文字を交ぜて打った頭は今のまま
        assert_eq!(join("Namespacega", vec![r("Na"), r("me"), e("space"), r("ga")]), "Name[space]ga");
        // (一)・(二) を切ったときは今のまま
        let off = |run: &str, tokens: Vec<Token>, vowel, word| shown(join_head_into_english_with(run, tokens, vowel, word, lexicon, name, common));
        assert_eq!(off("ewallet", vec![r("e"), e("wallet")], false, true), "e[wallet]");
        assert_eq!(off("namespacega", vec![r("na"), r("me"), e("space"), r("ga")], true, false), "name[space]ga");
        // 頭の読みが日本語としてよく使う語 (それ) なら、後ろが名前でない表の英単語でもつながない
        let lexicon3 = |w: &str| lexicon(w) || w == "link";
        assert_eq!(shown(join_head_into_english_with("sorelinkga", vec![r("so"), r("re"), e("link"), r("ga")], true, true, lexicon3, name, common)), "sore[link]ga");
        assert_eq!(shown(join_head_into_english_with("sorelinkga", vec![r("so"), r("re"), e("link"), r("ga")], true, true, lexicon3, name, |_: &str| false)), "[sorelink]ga");
    }

    /// 2026-12-11: 頭の読みが日本語としてよく使う語かは、主辞書の読みの値の表 (japanese_reading_values.txt) で見る (表の線と決まりの線は -9.0)
    #[test]
    fn common_japanese_readings_from_the_main_dictionary() {
        assert_eq!(romaji_reading("matte").as_deref(), Some("まって"));
        assert_eq!(romaji_reading("kanpai").as_deref(), Some("かんぱい"));
        assert_eq!(romaji_reading("san").as_deref(), Some("さん"));
        assert_eq!(romaji_reading("lq"), None);
        for w in ["sore", "are", "made", "kite", "mou", "nai"] {
            assert!(common_japanese_romaji(w, COMMON_READING_LINE), "{w}");
        }
        for w in ["time", "base", "name", "zzz"] {
            assert!(!common_japanese_romaji(w, COMMON_READING_LINE), "{w}");
        }
    }

    /// 2026-12-11: 助詞のすぐ後ろの頭で、助詞と頭の母音をつないだ読みが日本語のよく使う語 (もう) なら頭とみない
    #[test]
    fn vowel_head_after_a_particle_skips_common_words() {
        let t = |raw: &str, kind| Token { raw: raw.into(), kind };
        let r = |raw: &str| t(raw, TokenKind::Romaji);
        let shown = |v: Vec<Token>| v.iter().map(|x| if x.kind == TokenKind::English { format!("[{}]", x.raw) } else { x.raw.clone() }).collect::<String>();
        let tokens = || vec![r("mo"), r("u"), t("lint", TokenKind::English), r("si"), r("ta")];
        assert_eq!(shown(extend_vowel_head_checked("moulintsita", tokens(), true, true, |w| w == "mou")), "mou[lint]sita");
        assert_eq!(shown(extend_vowel_head_checked("moulintsita", tokens(), true, true, |_| false)), "mo[ulint]sita");
        // 助詞と母音の読みが語でなければ今までどおり (この + uu + id)
        let kono = vec![r("ko"), r("no"), r("u"), r("u"), t("id", TokenKind::English), r("wo")];
        assert_eq!(shown(extend_vowel_head_checked("konouuidwo", kono.clone(), true, true, |w| w == "mou")), "kono[uuid]wo");
        // 本物の表で: もう (mo + u) は止まり、のうう (no + uu) は語でないので今までどおり。打ち落としの形 (を + お + it、置いて の e の打ち落とし) は、
        // をお (主辞書の値 -8.7) で止まり、oit が it に替わる (どちらも正しくないまま、表に無い英字のかたまりが表の語に替わる)
        assert_eq!(shown(extend_vowel_head("moulintsita", tokens())), "mou[lint]sita");
        assert_eq!(shown(extend_vowel_head("konouuidwo", kono)), "kono[uuid]wo");
        let typo = vec![r("ka"), r("no"), r("jo"), r("wo"), r("o"), t("it", TokenKind::English), r("de"), r("ki")];
        assert_eq!(shown(extend_vowel_head("kanojowooitdeki", typo)), "kanojowoo[it]deki");
    }

    /// 2026-12-04 (a/anchor、案 C の確かめ): 打鍵ごとの揺れの数。AZK_DEBUG_FLIPS の 1 行 1 文の打鍵を頭から 1 字ずつ区切り、
    /// 前の打鍵で かな と見せ、後ろに かな の区切りが続いていた字 (今の語より前) が、次の打鍵で英字に替わった打鍵を数える (英字 → かな も別に数える)。
    /// 書き出すのは数と行番号だけ (文は書かない)。AZK_DEBUG_STANDARD があればヘボン式・n 1 つの人、無ければ訓令式・nn の人。AZK_DEBUG_FINISHING_LAST で
    /// 最後の打鍵を打ち終えの区切りにする
    #[test]
    fn debug_flips() {
        let Ok(path) = std::env::var("AZK_DEBUG_FLIPS") else { return };
        let k = Style { kunrei_nn: std::env::var("AZK_DEBUG_STANDARD").is_err(), adaptive: None };
        let finishing_last = std::env::var_os("AZK_DEBUG_FINISHING_LAST").is_some();
        let text = std::fs::read_to_string(&path).unwrap();
        // 字ごとの (英字か) と、かな の区切りのうち後ろに かな の区切りが続くものの字
        let marks = |raw: &str| -> (Vec<bool>, Vec<bool>) {
            let tokens = english_punctuation(segment_with(raw, k));
            let mut english = vec![];
            let mut settled = vec![];
            for (t, token) in tokens.iter().enumerate() {
                let followed = tokens.get(t + 1).is_some_and(|n| n.kind == TokenKind::Romaji) && t + 1 < tokens.len() - 1;
                for _ in token.raw.chars() {
                    english.push(token.kind == TokenKind::English);
                    settled.push(token.kind == TokenKind::Romaji && followed);
                }
            }
            (english, settled)
        };
        let (mut lines, mut flipped_lines, mut j2e, mut e2j) = (0usize, vec![], 0usize, 0usize);
        for (number, line) in text.lines().enumerate() {
            let line = line.trim();
            if line.is_empty() || line.starts_with('#') || !line.is_ascii() { continue; }
            lines += 1;
            let mut previous: Option<(Vec<bool>, Vec<bool>)> = None;
            let mut flipped = false;
            for end in 1..=line.len() {
                if !line.is_char_boundary(end) { continue; }
                SENTENCE.set(0);
                if finishing_last && end == line.len() { FINISHING.set(true); }
                let now = marks(&line[..end]);
                FINISHING.set(false);
                if let Some((english, settled)) = &previous {
                    for c in 0..english.len().min(now.0.len()) {
                        if settled[c] && !english[c] && now.0[c] { j2e += 1; flipped = true; break; }
                    }
                    for c in 0..english.len().min(now.0.len()).saturating_sub(3) {
                        if english[c] && !now.0[c] { e2j += 1; break; }
                    }
                }
                previous = Some(now);
            }
            if flipped { flipped_lines.push(number + 1); }
        }
        let out = format!("lines {lines}\nj2e_steps {j2e}\ne2j_steps {e2j}\nflipped_lines {}\nline_numbers {}\n",
            flipped_lines.len(), flipped_lines.iter().map(|n| n.to_string()).collect::<Vec<_>>().join(","));
        std::fs::write(std::env::temp_dir().join("debug_flips.txt"), out).unwrap();
    }

    #[test]
    fn debug_sentence() {
        let Ok(text) = std::env::var("AZK_DEBUG_SENTENCE") else { return };
        let k = Style { kunrei_nn: std::env::var("AZK_DEBUG_STANDARD").is_err(), adaptive: None };
        // 2026-12-03: 英文の途中の強さ (SENTENCE、0〜6) を置いてから区切る (AZK_DEBUG_SENTENCE_STRENGTH)。英字と判定した語を空白で確定したあとは 2、
        // それを 2 回続けたあとは 4 (note_sentence_commit)
        let strength: i8 = std::env::var("AZK_DEBUG_SENTENCE_STRENGTH").ok().and_then(|v| v.parse().ok()).unwrap_or(0);
        let mut out = String::new();
        for line in text.split('|') {
            for (index, c) in line.char_indices() {
                let len = index + c.len_utf8();
                SENTENCE.set(strength);
                out += &format!("{}\n", show_with(&line[..len], k));
            }
            if std::env::var_os("AZK_DEBUG_FINISHING").is_some() {
                SENTENCE.set(strength);
                FINISHING.set(true);
                let shown = show_with(line, k);
                FINISHING.set(false);
                out += &format!("finish: {shown}\n");
            }
        }
        SENTENCE.set(0);
        std::fs::write(std::env::temp_dir().join("debug_sentence.txt"), out).unwrap();
    }

    /// 2026-12-03: 英字の語を空白で確定したあと (英文の途中) に、英単語 + を + 動詞 を打っていて、末尾が打ちかけの子音
    /// (…するk) の間だけ並び全体が英字になり、母音を打つとかなに戻っていた。末尾の打ちかけは打ちかけとして読み、英単語のあとのローマ字が
    /// 日本語として読めれば (を + 動詞)、英文の途中でも並び全体を英字にしない
    #[test]
    fn pending_consonant_after_english_word_and_particle_in_an_english_sentence() {
        set_test_words(&["google", "test", "hello", "windows", "home", "game", "sushi", "python", "ken", "anki", "shop", "check", "think", "github", "youtube", "type", "main", "push", "chat", "two", "able", "tests", "login"]);
        // 英単語のあとを 1 字ずつ打っている途中も、英文の途中でない区切り (強さ 0) と同じ
        for (raw, word) in [("gamewokaisisuruk", "game"), ("shopwosagasuk", "shop"), ("githubwomiteoit", "github")] {
            for end in word.len() + 1..=raw.len() {
                let typed = &raw[..end];
                set_english_sentence(false);
                let plain = show(typed);
                for strength in [2, 4, 6] {
                    SENTENCE.set(strength);
                    let shown = show(typed);
                    assert_ne!(shown, format!("[{typed}]"), "{typed} (強さ {strength}) が全部英字");
                    assert_eq!(shown, plain, "{typed} (強さ {strength})");
                }
            }
        }
        set_english_sentence(false);
    }

    /// 2026-10-24: 単語表に無い語で、頭にローマ字として読めない並びがあるもの (dynabook の dy) は、語の切れ目までを 1 語の英字に
    #[test]
    fn unknown_words_with_unreadable_head() {
        set_test_words(&["google", "test", "hello", "windows", "home", "game", "sushi", "python", "ken", "anki", "shop", "check", "think", "github", "youtube", "type", "main", "push", "chat", "two", "able", "tests", "login"]);
        assert_eq!(show("dynabook"), "[dynabook]");
        // 2026-10-25: 入力の頭の って・っそ の打ちかけは、重ねで始まる語 (ttedit) の頭でも英字にしない。重ねのあとが読めないもの (ffm・llv) は別
        for w in ["tte", "tted", "sso", "jja", "ppoi"] { assert!(leading_sokuon_kana(w), "{w}"); }
        for w in ["tt", "ffm", "llv", "nna", "aat", "ttx"] { assert!(!leading_sokuon_kana(w), "{w}"); }
        assert_eq!(show("korehadynabookdesu"), "koreha[dynabook]desu"); // これ + had + yな にしない
        assert_eq!(show("kinoudynabookwokatta"), "kinou[dynabook]wokatta"); // kino + udynabook にしない (母音の音節は含めない)
        assert_eq!(show("kinoukarapytorch"), "kinoukara[pytorch]"); // 読めない並び pyt が英単語の頭 (python) になるので ra は含めない
        assert_eq!(show("dynabooksaikou"), "[dynabook]saikou"); // 読めない文字のすぐ後ろで残りが日本語として読める所で切る
        assert_eq!(show("korehadyn"), "koreha[dyn]"); // 打っている途中も英字
        assert_eq!(show("korehady"), "korehady"); // dy はまだ dya などの打ちかけ
        assert_eq!(show("kyndrylnokaisya"), "[kyndryl]nokaisya");
        assert_eq!(show("lynx"), "[lynx]");
        assert_eq!(show("mozcwotsukau"), "[mozc]wotsukau"); // 並びの頭なら読める音節 mo も含める
        // 読めない文字を含まない日本語・母音の無い並び・助詞が続く子音の並びは今までどおり
        assert_eq!(show("kyouhaiitenkidesune"), "kyouhaiitenkidesune");
        assert_eq!(show("tsmc"), "tsmc");
        assert_eq!(show("dmmade"), "[dm]made");
        // 2026-11-27: かな + 1 字の英字 + 助詞 (書いた + y + が) で、前の音節を巻き込んで tay にしない。y は読めない字のまま。読める形 (やつ) は今までどおり
        assert_eq!(show("kaitaygaookii"), "kaitaygaookii");
        assert_eq!(show("kakuninsitakgaseisuu"), "kakuninsitakgaseisuu");
        assert_eq!(show("kaitayatu"), "kaitayatu");
        // 並びの頭のかなの語 + 1 字 + 助詞 (inu + x + no) も語にしない
        assert_eq!(show("inuxnokangaeru"), "inuxnokangaeru");
    }

    /// 2026-12-04 (a/anchor、案 C): 表に無い語の決まりは、並びの後ろの読めない字 (打ちかけの子音・x・後ろの英単語) のせいで、
    /// 前の 助詞 + 英単語 + して を飲み込まない。前は語の切れ目を「並びの終わりまで読み切れるか」で決め、末尾の x を打つと
    /// 並びの頭から終わりまでが 1 語の英字になっていた (打ち進めると前の かな が急に英字に替わる)
    #[test]
    fn unknown_word_stops_at_particles_before_a_far_unreadable_letter() {
        set_test_words(&["google", "test", "hello", "windows", "home", "game", "sushi", "python", "ken", "anki", "shop", "check", "think", "github", "youtube", "type", "main", "push", "chat", "two", "able", "tests", "login"]);
        // (test + したら は、表の tests + ひたら と打ち合うので、この試験では する時 で見る。tests の件は段 0 から同じ)
        for (typed, head) in [("oldwotestsurutokibo", "[old]wo[test]surutoki"), ("oldwotestsurutokibox", "[old]wo[test]surutoki"),
                              ("barwochecksitekarafix", "[bar]wo[check]sitekara")] {
            let shown = show(typed);
            assert!(shown.starts_with(head), "{typed} → {shown}");
        }
        // 点の前の並びも同じ (点つきの語の決まりが、点の前の並びを入力の終わりのつもりで区切り直していた)
        let shown = show("memo.oldwotestsurutokibox.zi");
        assert!(shown.contains("[old]wo[test]surutoki"), "{shown}");
        // 略語の形 (母音の無い 2〜4 字) のすぐ後ろの、英字の語の後ろによく来る かな (交換・画像) は、略語と 1 語にしない
        assert_eq!(show("dlkoukan"), "[dl]koukan");
        assert_eq!(show("hdgazou"), "[hd]gazou");
        // 表に無い語は今までどおり 1 語 (読めない字のすぐ後ろで残りが日本語として読める所・助詞の手前で切る)
        assert_eq!(show("dynabook"), "[dynabook]");
        assert_eq!(show("kyndrylnokaisya"), "[kyndryl]nokaisya");
        assert_eq!(show("mozcwotsukau"), "[mozc]wotsukau");
        // 英字の語のすぐ後ろの略語 + 助詞 + 読める かな は、略語の終わりの字と助詞で 1 音 (s + ha = しゃ) になっても略語で切る
        assert_eq!(show("googleoshahayai"), "[google][os]hahayai");
    }

    /// 2026-12-04 (a/anchor の段 3): 1 字伸ばすと別の表の英単語になる所 (fan + g = fang で、後ろが ぐっず から うっず に替わる) は、
    /// 伸ばさない形と、日本語の文の中の回数 (latin_ja_counts.txt) と後ろのかな 2 音の英字の語の後ろでの回数 (after_latin.txt) で比べる
    #[test]
    fn extension_compares_counts_in_japanese_text() {
        // 語の表はほかの試験と同じ 1 つ (最初に決めた物) のまま。この試験の語は known で渡す
        let known = |w: &str| ["car", "cart", "fan", "fang", "pin", "pink", "test"].contains(&w);
        let extension_score = |lower: &str, i: usize, k: usize| extension_score_with(lower, i, k, known, false);
        // 短い語のほうが和文によく出て、後ろの かな の頭も英字の語の後ろによく来る
        assert!(extension_score("fanguzzu", 0, 4).is_some_and(|s| s > 0.0));
        assert!(sorted_table_count(LATIN_JA, "fan") > sorted_table_count(LATIN_JA, "fang"));
        // 伸ばした語 (cart) のほうが和文によく出ても、後ろの かな の頭 (たい と あい) の差で短い語が勝つ
        assert!(sorted_table_count(LATIN_JA, "cart") > sorted_table_count(LATIN_JA, "car"));
        assert!(extension_score("cartaiya", 0, 4).is_some_and(|s| s > 0.0));
        // 伸ばした語 (pink) のほうが和文によく出て、後ろの かな の差では覆らない
        assert!(extension_score("pinkiro", 0, 4).is_some_and(|s| s <= 0.0));
        // 当たらない形: 後ろが子音 (fang + t)・1 字短い形が表に無い (test の tes)
        assert_eq!(extension_score("fangtest", 0, 4), None);
        assert_eq!(extension_score("testabc", 0, 4), None);
        // 段 3b: すぐ後ろが子音でも、伸ばした字と 2 字の音節になる所 (build + しよう と builds + ひよう) を比べる。段 3 では当たらない
        let known_b = |w: &str| ["build", "builds", "test", "tests", "new", "news"].contains(&w);
        let broad = |lower: &str, i: usize, k: usize| extension_score_with(lower, i, k, known_b, true);
        assert_eq!(extension_score_with("buildshiyou", 0, 6, known_b, false), None);
        assert!(broad("buildshiyou", 0, 6).is_some_and(|s| s > 0.0));
        assert!(broad("testshiyou", 0, 5).is_some_and(|s| s > 0.0));
        // 伸ばした語 (news) のほうが和文によく出て、後ろの はい が しゃい よりずっと英字の語の後ろに来るので、伸ばした形のまま
        assert!(broad("newshaiiyo", 0, 4).is_some_and(|s| s <= 0.0));
    }

    /// 2026-12-04 (a/anchor、案 C の錨): 英文の途中 (強さ 2・4) でも、表の英単語 + を + 読める かな (動詞) は、並び全体を英字にしない。
    /// 打っている途中の末尾の子音 (…さがしt) でも、打ち終えたときでも
    #[test]
    fn english_sentence_keeps_word_particle_and_verb_as_kana() {
        set_test_words(&["google", "test", "hello", "windows", "home", "game", "sushi", "python", "ken", "anki", "shop", "check", "think", "github", "youtube", "type", "main", "push", "chat", "two", "able", "tests", "login"]);
        for strength in [2, 4] {
            SENTENCE.set(strength);
            assert!(!sentence_word("shopwosagashit", STANDARD), "{strength}");
            FINISHING.set(true);
            assert!(!sentence_word("shopwosagashit", STANDARD), "{strength} finishing");
            FINISHING.set(false);
        }
        SENTENCE.set(0);
        assert!(japanese_anchor_in("shopwosagasu", false));
        // 左が並びの頭からの表の英単語でなければ錨にしない (空白なしの英語の句の to など)
        assert!(!japanese_anchor_in("callmetokobe", false));
    }

    #[test]
    fn detection() {
        set_test_words(&["google", "test", "hello", "windows", "home", "game", "sushi", "python", "ken", "anki", "shop", "check", "think", "github", "youtube", "type", "main", "push", "chat", "two", "able", "tests", "login"]);
        assert_eq!(show("ashitahagoogledesagasu"), "ashitaha[google]desagasu");
        assert_eq!(show("testdesu"), "[test]desu");
        assert_eq!(show("hello"), "[hello]");
        assert_eq!(show("windowsnokoushin"), "[windows]nokoushin");
        assert_eq!(show("home"), "home"); // ローマ字として読めるので日本語 (ほめ)
        assert_eq!(show("sushi"), "sushi");
        assert_eq!(show("game"), "game");
        assert_eq!(show("goog"), "goog"); // まだローマ字として読める (ごおg)
        assert_eq!(show("googl"), "[googl]"); // 読めなくなったので英語の打ちかけ
        assert_eq!(show("kensaku"), "kensaku");
        assert_eq!(show("python"), "[python]");
        assert_eq!(show("gakkou"), "gakkou");
        assert_eq!(show("konnnichiha"), "konnnichiha");
        assert_eq!(show("xtu"), "xtu"); // 英単語でなければローマ字に回す
        assert_eq!(show("metcha"), "metcha"); // めっちゃ
        assert_eq!(show("PCha"), "[PC]ha");
        assert_eq!(show("github"), "[github]"); // gi・thu・b より英語
        assert_eq!(show("githubnopush"), "[github]nopush");
        assert_eq!(show("youtubedemiru"), "[youtube]demiru"); // ようつべ ではなく
        assert_eq!(show("youtu"), "youtu"); // 大文字は英字のまま
        assert_eq!(show("LINEmo"), "[LINE]mo");
        assert_eq!(show("Googleha"), "[Google]ha");
        // 訓令式・ん=nn の人
        let k = Style { kunrei_nn: true, adaptive: None };
        assert_eq!(show_with("annki", k), "annki"); // 暗記
        assert_eq!(show_with("anki", k), "[anki]"); // Anki
        assert_eq!(show_with("ankiwohiraku", k), "[anki]wohiraku");
        assert_eq!(show_with("shopni", k), "[shop]ni");
        assert_eq!(show_with("sitteiru", k), "sitteiru");
        assert_eq!(show_with("home", k), "home");
        assert_eq!(show("anki"), "anki"); // 標準の人には暗記
        // Space を押した時点で n が 1 つだけ残っていたら英語のしるし (nn と打つ人だけ)
        // (単語表は 1 回しか設定できないので、表にある ken で確かめる)
        let finishing = |raw: &str, style: Style| {
            FINISHING.set(true);
            let shown = show_with(raw, style);
            FINISHING.set(false);
            shown
        };
        assert_eq!(show_with("ken", k), "ken"); // 打っている途中は けn
        assert_eq!(finishing("ken", k), "[ken]");
        assert_eq!(finishing("kenn", k), "kenn"); // けん
        assert_eq!(finishing("kon", k), "kon"); // 英単語でなければ こん
        assert_eq!(finishing("korehaken", k), "koreha[ken]");
        assert_eq!(finishing("ken", STANDARD), "ken"); // n 1 つで ん と打つ人には けん
        // n で終わる英単語 + n + 母音 (nn と打つ人の mainni = main + に。まいんい は日本語の語にならない)
        assert_eq!(show_with("mainni", k), "[main]ni");
        assert_eq!(show_with("mainnni", k), "mainnni"); // まいんに
        assert_eq!(show_with("mainni", STANDARD), "mainni"); // n 1 つで ん と打つ人には まいんに
        // 2026-11-23: ん をまたぐ 3 音 (英単語の最後の音 + ん + 後ろの母音) が日本語の語の頭としてよく出るなら、表にあっても n_split を当てない
        // (ken + に の け・ん・い = 権威、titan + に の た・ん・い = 単位。main + に の い・ん・い は少ないので英語のまま)
        assert!(n_straddles_japanese_head("korehakenni", 6, 9));
        assert_eq!(show_with("korehakenni", k), "korehakenni");
        assert!(n_straddles_japanese_head("matitannide", 2, 7)); // 町単位で (ま + titan + に + で にしない)
        assert!(!n_straddles_japanese_head("korehemainni", 6, 10));
        assert!(!n_straddles_japanese_head("mainni", 0, 4));
        // 略語の後ろのピリオドは英字のまま
        assert_eq!(show("etc..."), "[etc...]");
        assert_eq!(show("etc."), "[etc.]");
        // 音ごとの推定 (auto): まだ打っていない人は標準と同じ
        let fresh = Style { kunrei_nn: false, adaptive: Some(adaptive_table(&crate::engine::romaji_style::Stats::default())) };
        assert_eq!(show_with("shinbun", fresh), "shinbun");
        assert_eq!(show_with("anki", fresh), "anki");
        // 訓令式・nn だけを 200 回ずつ打った人
        let kunrei = crate::engine::romaji_style::count(&"sitatukatteziyuunisyabettannmonohutatu".repeat(40));
        let a = Style { kunrei_nn: false, adaptive: Some(adaptive_table(&kunrei)) };
        assert_eq!(show_with("annki", a), "annki");
        assert_eq!(show_with("shopni", a), "[shop]ni");
        assert_eq!(show_with("sitteiru", a), "sitteiru");
        assert_eq!(show_with("tenpura", a), "tenpura"); // ten + pura (3 文字以下は例外で日本語)
        // ヘボン式・n 1 つの人には、同じ綴りは日本語
        let hepburn = crate::engine::romaji_style::count(&"shitatsukatteshinbunwojiyuunishabettanmonofutatsu".repeat(40));
        let h = Style { kunrei_nn: false, adaptive: Some(adaptive_table(&hepburn)) };
        assert_eq!(show_with("shinbunwoyomu", h), "shinbunwoyomu");
        assert_eq!(show_with("chanto", h), "chanto");
    }
}

#[cfg(test)]
mod phrase_tests {
    use super::*;

    /// 小さな英語の次の語の表 (語, -ln P * 1000) と組 (前, 後, 点)。組が無いときの係数は 3000
    struct Fake { words: Vec<(&'static str, u32)>, pairs: Vec<(&'static str, &'static str, u32)> }

    impl PhraseTable for Fake {
        fn find(&self, word: &str) -> Option<usize> { self.words.iter().position(|(w, _)| *w == word) }
        fn uni(&self, id: usize) -> u32 { self.words[id].1 }
        fn mult(&self, _: usize) -> u32 { 3000 }
        fn successors(&self, id: usize) -> HashMap<usize, u32> {
            self.pairs.iter().filter(|(a, _, _)| *a == self.words[id].0).filter_map(|(_, b, c)| Some((self.find(b)?, *c))).collect()
        }
    }

    fn table() -> Fake {
        Fake {
            words: vec![("see", 8000), ("you", 6000), ("tomorrow", 9000), ("so", 6000), ("no", 7000), ("bag", 11000), ("level", 10000), ("seven", 10000),
                        ("week", 10000), ("end", 9000), ("weekend", 9000), ("plans", 11000), ("xs", 13108), ("peed", 13150), ("about", 9000), ("the", 3000)],
            pairs: vec![("see", "you", 3000), ("you", "tomorrow", 5000), ("level", "seven", 6000), ("week", "end", 6000), ("weekend", "plans", 4000),
                        ("end", "plans", 9000), ("xs", "peed", 1000), ("about", "the", 2000)],
        }
    }

    fn tokens(shape: &str) -> Vec<Token> {
        shape.split('|').map(|t| match t.strip_prefix('[').and_then(|t| t.strip_suffix(']')) {
            Some(w) => Token { raw: w.into(), kind: TokenKind::English },
            None => Token { raw: t.into(), kind: TokenKind::Romaji },
        }).collect()
    }

    /// 2026-12-18 (英字の読み直しの前向き): 英字の語のすぐ前の かな に読んだ表の英単語は、2 語の表で強く結びつき、左が切れ目のときだけ英字に
    #[test]
    fn a_word_read_as_kana_before_english_joins_only_when_the_pair_is_strong() {
        let t = Fake {
            words: vec![("home", 10000), ("gym", 10444), ("tile", 9000), ("art", 8486), ("windows", 9000), ("edition", 9932), ("made", 7071)],
            pairs: vec![("home", "gym", 7303), ("tile", "art", 7101), ("windows", "home", 7104), ("home", "edition", 7957), ("made", "art", 5000),
                        ("tile", "gym", 10444)],
        };
        let known = |w: &str| ["home", "gym", "tile", "art", "windows", "edition", "made"].contains(&w);
        let show = |run: &str, shape: &str| join_before_english_by_lift_with(run, tokens(shape), &t, 693, known).iter()
            .map(|t| if t.kind == TokenKind::English { format!("[{}]", t.raw) } else { t.raw.clone() }).collect::<Vec<_>>().join("|");
        assert_eq!(show("homegym", "ho|me|[gym]"), "[home]|[gym]");
        assert_eq!(show("homegymnokigu", "ho|me|[gym]|no|ki|gu"), "[home]|[gym]|no|ki|gu");
        assert_eq!(show("anehatileartgatokui", "a|ne|ha|ti|le|[art]|ga|to|ku|i"), "a|ne|ha|[tile]|[art]|ga|to|ku|i");
        // 1 つの錨から 2 語まで。英字の語のすぐ後ろも左の切れ目
        assert_eq!(show("windowshomeedition", "[windows]|ho|me|[edition]"), "[windows]|[home]|[edition]");
        // 左が切れ目でない (かなの語の途中)・結びつきが線より弱い (tile + gym)・組が表に無い・助詞と助動詞だけで読める (made = まで) なら替えない
        for (run, shape) in [("ahomegym", "a|ho|me|[gym]"), ("tilegym", "ti|le|[gym]"), ("homeart", "ho|me|[art]"), ("madeart", "ma|de|[art]")] {
            assert_eq!(show(run, shape), shape, "{run}");
        }
        // 線を上げれば home + gym (lift 23) も当たらない
        assert_eq!(join_before_english_by_lift_with("homegym", tokens("ho|me|[gym]"), &t, 4000, known).len(), 3);
    }

    fn words(run: &str, shape: &str) -> Option<Vec<String>> {
        let known = |w: &str| ["see", "you", "tomorrow", "bag", "level", "seven", "week", "end", "weekend", "plans", "about", "the"].contains(&w);
        phrase_words(run, &tokens(shape), &table(), &known, &known, None)
    }

    /// 2026-12-24: 並びの全体を見るとき。表に無い並びは、前の語の続く語が 500 個以上なら採る。語に切り直すのは、日本語として読むより 3 以上安いときだけ
    #[test]
    fn a_whole_run_is_split_when_it_is_cheaper_than_japanese() {
        let known = |w: &str| ["the", "velvet", "crab", "see", "you"].contains(&w);
        let split = |next: usize, run: &str, shape: &str, japanese: Option<&dyn Fn(&str) -> Option<f64>>| {
            let mut t = table();
            t.words.extend([("velvet", 9000), ("crab", 9000)]);
            t.pairs.push(("velvet", "crab", 5000));
            for i in 0..next {
                let word: &'static str = format!("#{i}").leak();
                t.words.push((word, 20000));
                t.pairs.push(("the", word, 9000));
            }
            phrase_words(run, &tokens(shape), &t, &known, &known, japanese).map(|words| words.join(" "))
        };
        let (dear, cheap): (&dyn Fn(&str) -> Option<f64>, &dyn Fn(&str) -> Option<f64>) = (&|_| Some(40.0), &|_| Some(1.0));
        let (words, broken) = ("[the]|[velvet]|[crab]", "the|ve|l|[vetcrab]");
        // 全部が英単語なら、日本語の値段は見ない。かなに混ざった句の一部 (japanese なし) では、前と同じく表に無い並びを採らない
        assert_eq!([(499, Some(dear)), (500, Some(cheap)), (500, None)].map(|(next, japanese)| split(next, "thevelvetcrab", words, japanese)), [None, Some("the velvet crab".into()), None]);
        assert_eq!([(499, Some(dear)), (500, Some(dear)), (500, Some(cheap)), (500, None)].map(|(next, japanese)| split(next, "thevelvetcrab", broken, japanese)),
                   [None, Some("the velvet crab".into()), None, None]);
        // see you は 11.0 (8 + 3)
        let see = |shape: &str, cost: Option<f64>| split(0, "seeyou", shape, Some(&|_| cost));
        assert_eq!([Some(14.0), Some(13.9), None].map(|cost| see("se|e|yo|u", cost)), [Some("see you".into()), None, None]);
        assert_eq!([Some(14.0), Some(13.9), None].map(|cost| see("se|e|y|[ou]", cost)), [Some("see you".into()), None, Some("see you".into())]);
        assert_eq!(split(0, "seeyou", "se|e|yo|u", None), None);
    }

    /// 2026-12-06: mixed_phrase の試し。区切りの関数は表 (打った並び → 区切りの形) で差し替え、表に無い並びはローマ字 1 つ
    fn mixed(run: &str, shape: &str) -> Option<(String, Vec<usize>)> {
        let known = |w: &str| ["see", "you", "tomorrow", "bag", "level", "seven", "week", "end", "weekend", "plans", "about", "the"].contains(&w);
        let segment_fn = |text: &str| -> Vec<Token> {
            let shapes = [("seeyoutomorrow", "[see]|[you]|[tomorrow]"), ("tomorrowwo", "[tomorrow]|wo"), ("seeyou", "[see]|[you]"), ("wo", "wo"),
                          ("yuubeno", "yu|u|be|no"), ("weekendplans", "[weekend]|[plans]"), ("dewa", "de|wa")];
            shapes.iter().find(|(raw, _)| *raw == text).map(|(_, shape)| tokens(shape)).unwrap_or_else(|| tokens(text))
        };
        mixed_phrase(run, &tokens(shape), &table(), &known, &known, &segment_fn).map(|(toks, spaces)| {
            let mut shown = String::new();
            let mut at = 0;
            for t in &toks {
                if spaces.contains(&at) { shown.push(' '); }
                shown += &if t.kind == TokenKind::English { format!("[{}]", t.raw) } else { t.raw.clone() };
                at += t.raw.len();
            }
            (shown, spaces)
        })
    }

    #[test]
    fn splits_english_phrases_mixed_with_japanese() {
        // 手 A: 区切りが崩れていない並びは、かなに挟まれた英字の語のまとまりだけを句として分ける (前に日本語・後ろに助詞)
        assert_eq!(mixed("yuubenoseeyoutomorrow", "yu|u|be|no|[see]|[you]|[tomorrow]"),
                   Some(("yuubeno[see] [you] [tomorrow]".into(), vec![10, 13])));
        assert_eq!(mixed("weekendplanswo", "[weekend]|[plans]|wo"), Some(("[weekend] [plans]wo".into(), vec![7])));
        // 表の 1 語だけのまとまり・2 語の並びが表に無いまとまりは分けない (今の決め方のまま)
        assert_eq!(mixed("sonobag", "so|no|[bag]"), None);
        assert_eq!(mixed("sevenlevelwo", "[seven]|[level]|wo"), None);
        // 手 B: 崩れた並び (表に無い英字の語 [row] がある) は、[英語の句][助詞で始まる日本語] に切る
        assert_eq!(mixed("seeyoutomorrowwo", "se|e|yo|u|to|mo|r|[row]|wo"), Some(("[see] [you] [tomorrow]wo".into(), vec![3, 6])));
        // 崩れの元 (表に無い英字の語) が句の所の外にしか無ければ採らない (打ちかけの末尾の崩れで日本語を英語にしない)
        assert_eq!(mixed("seeyoutomorrowwo", "se|e|yo|u|to|mo|r|ro|w|[wo]"), None);
        // 手 A: 英字のまとまりが 2 つあるか、前後が助詞でなければ見ない
        assert_eq!(mixed("seeyoutobag", "[see]|[you]|to|[bag]"), None);
        assert_eq!(mixed("aseeyoutomorrow", "a|[see]|[you]|[tomorrow]"), None);
        // (上の並びでは seeyou + tomorrowwo の切り方も句になるが、後ろの tomorrowwo の区切りが [tomorrow]|wo と英字を含むので採らず、切り方は 1 つ)
        // 前の日本語 (助詞で終わる) + 句 + 後ろの日本語
        assert_eq!(mixed("yuubenoweekendplansdewa", "yu|u|be|no|we|e|ke|n|[dplans]|de|wa"), Some(("yu|u|be|no[weekend] [plans]de|wa".replace('|', ""), vec![14])));
        // かなが無い並び (英語だけ) はここでは見ない
        assert_eq!(mixed("seeyoutomorrow", "[see]|[you]|[tomorrow]"), None);
    }

    #[test]
    fn splits_a_run_whose_current_segmentation_is_broken() {
        // 今の区切りに表に無い英字 [w] がある → 次の語の表で see you tomorrow
        assert_eq!(words("seeyoutomorrow", "se|e|yo|u|to|mo|r|ro|[w]"), Some(vec!["see".into(), "you".into(), "tomorrow".into()]));
        // 英字の語のすぐ前の子音 1 字 (a|bo|u|t|[the] の t) も崩れ (っ になる重ねはローマ字の前だけ)
        assert_eq!(words("aboutthe", "a|bo|u|t|[the]"), Some(vec!["about".into(), "the".into()]));
    }

    #[test]
    fn leaves_runs_that_mix_kana_and_english_words() {
        // その bag (so|no|[bag]) は崩れていないので分けない (仕事 20 の打鍵の組で日本語を英語にしていた形)
        assert_eq!(words("sonobag", "so|no|[bag]"), None);
    }

    #[test]
    fn keeps_the_current_boundaries_of_english_words() {
        // 全部表の英単語なら切り直さない (level|seven を levels|even にしない)。並びが表に無ければ空白を入れない
        assert_eq!(words("levelseven", "[level]|[seven]"), Some(vec!["level".into(), "seven".into()]));
        assert_eq!(words("sevenlevel", "[seven]|[level]"), None);
    }

    #[test]
    fn keeps_compounds_together() {
        // つないだ 1 語の点が 2 語に切った点以下なら 1 語 (weekend)
        let fake = table();
        let mut pair = |a: usize, b: usize| fake.successors(a).get(&b).copied();
        let known = |_: &str| false;
        let merged = merged_phrase(vec!["week".into(), "end".into(), "plans".into()], &HashSet::new(), &fake, &mut pair, &known, &known);
        assert_eq!(merged, Some(vec!["weekend".into(), "plans".into()]));
        // 今の区切りで 7 字以上の表の英単語の中 (ここでは位置 3) は切らない
        let seeyou = |w: &str| w == "seeyou";
        let merged = merged_phrase(vec!["see".into(), "you".into(), "tomorrow".into()], &HashSet::from([3]), &fake, &mut pair, &seeyou, &known);
        assert_eq!(merged, Some(vec!["seeyou".into(), "tomorrow".into()]));
    }

    #[test]
    fn rejects_rare_words_and_unseen_pairs() {
        // めったに出ない語 (xs・peed) を含む切り方は採らない
        assert_eq!(words("xspeed", "[xspeed]"), None);
        // 表に無い 2 語の並び (tomorrow see) を含む切り方は採らない
        assert_eq!(words("tomorrowsee", "to|mo|r|ro|[wsee]"), None);
    }

    /// 2026-11-11: 製品名の表の綴り (aftereffects) は、語ごとの英字の区切りにして表記の大文字小文字に (After|Effects、空白は 5)。
    /// かなの語のすぐ後ろ・前でも当て、語の途中・大文字を交ぜた綴り・表の語の一部だけ・Backspace で戻した並びには当てない
    #[test]
    fn product_names_get_their_spaces_and_case() {
        set_test_products(&["After Effects", "DaVinci Resolve", "Windows 11", "Premiere Pro"]);
        let tok = |parts: &[(&str, bool)]| parts.iter().map(|&(r, e)| Token { raw: r.into(), kind: if e { TokenKind::English } else { TokenKind::Romaji } }).collect::<Vec<_>>();
        let shown = |(t, s, m, _): (Vec<Token>, Vec<usize>, bool, Vec<(String, String)>)| (t.iter().map(|t| t.raw.clone()).collect::<Vec<_>>().join("|"), s, m);
        assert_eq!(shown(product_phrases("aftereffects", tok(&[("aftereffects", true)]))), ("After|Effects".into(), vec![5], true));
        // かなの語に続く・かなの語が続く (aftereffectsde = After Effects + で、wa + davinciresolve)
        assert_eq!(shown(product_phrases("aftereffectsde", tok(&[("aftereffects", true), ("de", false)]))), ("After|Effects|de".into(), vec![5], true));
        assert_eq!(shown(product_phrases("wadavinciresolve", tok(&[("wa", false), ("davinciresolve", true)]))), ("wa|DaVinci|Resolve".into(), vec![9], true));
        // 数字の入る版の名 (windows11)
        assert_eq!(shown(product_phrases("windows11", tok(&[("windows", true), ("11", false)]))), ("Windows|11".into(), vec![7], true));
        // 表の語の一部だけ (premiere)・語の途中から (xaftereffects)・大文字を交ぜた綴り (AfterEffects) には当てない
        assert!(!product_phrases("premiere", tok(&[("premiere", true)])).2);
        assert!(!product_phrases("xaftereffects", tok(&[("x", true), ("aftereffects", true)])).2);
        assert!(!product_phrases("AfterEffects", tok(&[("AfterEffects", true)])).2);
        // 確定の直後の Backspace で戻した並びには当てない
        decline_phrase("aftereffects");
        assert!(!product_phrases("aftereffects", tok(&[("aftereffects", true)])).2);
        DECLINED_PHRASES.with(|d| d.borrow_mut().clear());
        // 2026-11-19: Backspace で戻す形は打った綴り (小文字)、覚えるのは当てた綴りそのもの (かなが続く aftereffectsde・数字の入る windows11 も)
        let pieces = product_phrases("aftereffectsde", tok(&[("aftereffects", true), ("de", false)])).3;
        assert_eq!(pieces, vec![("aftereffects".to_string(), "After Effects".to_string())]);
        assert_eq!(undo_for_spaces("After Effectsで", "aftereffectsde", &[5], &pieces), ("aftereffectsで".to_string(), vec!["aftereffects".to_string()]));
        let pieces = product_phrases("windows11", tok(&[("windows", true), ("11", false)])).3;
        assert_eq!(undo_for_spaces("Windows 11", "windows11", &[7], &pieces), ("windows11".to_string(), vec!["windows11".to_string()]));
        for (piece, _) in &pieces { decline_phrase(piece); }
        assert!(!product_phrases("windows11", tok(&[("windows", true), ("11", false)])).2);
        DECLINED_PHRASES.with(|d| d.borrow_mut().clear());
        // 英語の句 (製品名でない) は前のまま: 空白を抜いた形と、空白を含む英字の並び
        assert_eq!(undo_for_spaces("see you tomorrow", "seeyoutomorrow", &[3, 6], &[]), ("seeyoutomorrow".to_string(), vec!["seeyoutomorrow".to_string()]));
        TEST_PRODUCTS.with(|t| *t.borrow_mut() = None);
    }

    #[test]
    fn phrase_runs_are_the_letter_runs_around_the_spaces() {
        assert_eq!(phrase_runs("seeyoutomorrow,matane", &[3, 6]), vec!["seeyoutomorrow".to_string()]);
        assert_eq!(phrase_runs("ab", &[]), Vec::<String>::new());
    }
}

#[cfg(test)]
mod probe_tests {
    use super::*;

    /// 2026-11-08 (仕事 12): 英語の句の分け方を、配布物の表 (AZK_WORDS_DIR・AZK_NEXT_WORDS_DIR) で書き出す (AZK_PHRASE_PROBE を指定したときだけ。
    /// 1 行 1 入力、結果は <path>.out.tsv に 入力<TAB>分けた語 (空白区切り。分けなければ -))。t12/eval12.py の決め方と同じになるかを確かめる
    #[test]
    fn phrase_probe() {
        let Ok(path) = std::env::var("AZK_PHRASE_PROBE") else { return };
        let mut out = String::new();
        for raw in std::fs::read_to_string(&path).unwrap().lines().map(str::trim).filter(|l| !l.is_empty()) {
            let (tokens, spaces) = segment_finishing_with_spaces(raw);
            let shown = if spaces.is_empty() {
                "-".to_string()
            } else {
                let mut text = String::new();
                for (at, c) in raw.char_indices() {
                    if spaces.contains(&at) { text.push(' '); }
                    text.push(c);
                }
                text
            };
            let _ = tokens;
            out.push_str(&format!("{raw}\t{shown}\n"));
        }
        std::fs::write(format!("{path}.out.tsv"), out).unwrap();
    }

    /// 2026-12-06: 打ち終えの区切り (英語の句の空白つき、segment_finishing_with_spaces) を書き出す (AZK_PHRASE_TOKEN_PROBE に 1 行 1 入力。
    /// 結果は <path>.out.tsv に 入力<TAB>区切り (英字の語は [ ]、空白の位置に空白、語の間は |))。AZK_PHRASE_MIXED=0 で前の形
    #[test]
    fn phrase_token_probe() {
        let Ok(path) = std::env::var("AZK_PHRASE_TOKEN_PROBE") else { return };
        let mut out = String::new();
        for raw in std::fs::read_to_string(&path).unwrap().lines().map(|l| l.split('\t').next().unwrap_or("").trim()).filter(|l| !l.is_empty() && !l.starts_with('#')) {
            let (tokens, spaces) = segment_finishing_with_spaces(raw);
            let (mut shown, mut at) = (vec![], 0);
            for t in &tokens {
                let space = if spaces.contains(&at) { " " } else { "" };
                shown.push(match t.kind { TokenKind::English => format!("{space}[{}]", t.raw), TokenKind::Romaji => format!("{space}{}", t.raw) });
                at += t.raw.len();
            }
            out.push_str(&format!("{raw}\t{}\n", shown.join("|")));
        }
        std::fs::write(format!("{path}.out.tsv"), out).unwrap();
    }

    /// 2026-10-20: 試験用の打鍵の組を、配布物の表 (AZK_WORDS_DIR) で区切って書き出す (AZK_SEGMENT_PROBE を指定したときだけ。1 行 1 入力)
    /// 2026-12-05 (a/caseparts の測り): 入力ごとに、打ち終えの区切りの英字の語のうち、前の表記の直し (canonical_case・english_name_case) が当たらず
    /// canonical_case_parts で替わる語を書き出す (AZK_CASE_PARTS_PROBE に 1 行 1 入力。<path>.out.tsv に 強さ<TAB>行<TAB>語<TAB>直した形、
    /// 強さごとの終わりに #<TAB>強さ<TAB>words<TAB>英字の語の数)。英文の強さ 0 (ふつう) と 2 (直前が英語) の両方で
    #[test]
    fn case_parts_probe() {
        let Ok(path) = std::env::var("AZK_CASE_PARTS_PROBE") else { return };
        let lines: Vec<String> = std::fs::read_to_string(&path).unwrap().lines().map(|l| l.split('\t').next().unwrap_or("").trim().to_string()).collect();
        let mut out = String::new();
        for strength in [0, 2] {
            SENTENCE.set(strength);
            let mut words = 0;
            for (n, raw) in lines.iter().enumerate() {
                if raw.is_empty() || raw.starts_with('#') { continue; }
                for t in segment_finishing(raw).iter().filter(|t| t.kind == TokenKind::English) {
                    words += 1;
                    let before = canonical_case(&t.raw).map(str::to_string).or_else(|| english_name_case(&t.raw));
                    if before.is_none() {
                        if let Some(form) = canonical_case_parts(&t.raw) { out.push_str(&format!("{strength}\t{}\t{}\t{form}\n", n + 1, t.raw)); }
                    }
                }
            }
            out.push_str(&format!("#\t{strength}\twords\t{words}\n"));
        }
        SENTENCE.set(0);
        std::fs::write(format!("{path}.out.tsv"), out).unwrap();
    }

    /// 2026-12-05 (#20): 小文字の語ごとに、単独で打ったときと和文につながるときに入れる形と、一覧の 2〜3 番に出すもう一方の形 (other_case_form)。
    /// AZK_CASE_ALT_PROBE=<語の一覧> → <語の一覧>.out.tsv (語<TAB>単独の形<TAB>単独のもう一方<TAB>和文の形<TAB>和文のもう一方。無いは -)
    #[test]
    fn case_alternates_probe() {
        let Ok(path) = std::env::var("AZK_CASE_ALT_PROBE") else { return };
        let mut out = String::new();
        for w in std::fs::read_to_string(&path).unwrap().lines().map(str::trim) {
            if w.is_empty() || w.starts_with('#') || !w.bytes().all(|b| b.is_ascii_lowercase()) { continue; }
            let alone = canonical_case(w).map(str::to_string).or_else(|| english_name_case(w)).unwrap_or_else(|| w.to_string());
            let glued = canonical_case(w).map(str::to_string).or_else(|| japanese_context_case(w).map(str::to_string))
                .or_else(|| english_name_case(w)).unwrap_or_else(|| w.to_string());
            let dash = |o: Option<String>| o.unwrap_or_else(|| "-".into());
            out.push_str(&format!("{w}\t{alone}\t{}\t{glued}\t{}\n", dash(other_case_form(w, &alone)), dash(other_case_form(w, &glued))));
        }
        std::fs::write(format!("{path}.out.tsv"), out).unwrap();
    }

    /// 2026-12-30: 途中で 1 度手が止まり、そのあと続きを打った形。AZK_RESTING_ON_PROBE に 列<TAB>止まる所 (字数)。結果は <path>.on.tsv に
    /// 列<TAB>止まる所<TAB>止まって見せたか (0・1)<TAB>止まらずに打った区切りと違う打鍵の数<TAB>止まらずに打ち終えた区切り<TAB>止まってから打ち終えた区切り (同じなら =)
    #[test]
    fn resting_then_typing_probe() {
        let Ok(path) = std::env::var("AZK_RESTING_ON_PROBE") else { return };
        let show = |tokens: &[Token]| tokens.iter().map(|t| if t.kind == TokenKind::English { format!("[{}]", t.raw) } else { t.raw.clone() }).collect::<Vec<_>>().join("|");
        let mut out = String::new();
        for line in std::fs::read_to_string(&path).unwrap().lines() {
            let mut columns = line.split('\t');
            let (Some(raw), Some(Ok(stop))) = (columns.next(), columns.next().map(str::parse::<usize>)) else { continue };
            let shown = raw.get(..stop).and_then(shown_phrase);
            let differs = (stop + 1..=raw.len()).filter(|end| raw.is_char_boundary(*end))
                .filter(|end| segment_shown(&raw[..*end], shown.as_ref()) != segment(&raw[..*end])).count();
            let (plain, held) = (show(&segment(raw)), show(&segment_shown(raw, shown.as_ref())));
            out += &format!("{raw}\t{stop}\t{}\t{differs}\t{plain}\t{}\n", u8::from(shown.is_some()), if held == plain { "=" } else { &held });
        }
        std::fs::write(format!("{path}.on.tsv"), out).unwrap();
    }

    /// 2026-12-30: 手が止まったときに見せる形。AZK_RESTING_PROBE に 1 行 1 列。結果は <path>.rest<AZK_RESTING_LABEL>.tsv に
    /// 列<TAB>打っている途中の区切り<TAB>手が止まったときの区切り (同じなら =)<TAB>打ち終えの区切り (途中と同じなら =)<TAB>当たった決まり (resting_word_signs の順に 0 か 1。
    /// 見せた 1 語があるときだけ)<TAB>手が止まったときの計算の時間 (マイクロ秒)。最後の行は # と時間の中央・95%・99%・最大
    #[test]
    fn resting_word_probe() {
        let Ok(path) = std::env::var("AZK_RESTING_PROBE") else { return };
        let label = std::env::var("AZK_RESTING_LABEL").unwrap_or_default();
        let show = |tokens: &[Token]| tokens.iter().map(|t| if t.kind == TokenKind::English { format!("[{}]", t.raw) } else { t.raw.clone() }).collect::<Vec<_>>().join("|");
        let _ = shown_phrase("warmupdesu");
        let (mut out, mut times) = (String::new(), vec![]);
        for raw in std::fs::read_to_string(&path).unwrap().lines().map(|l| l.split('\t').next().unwrap_or("").trim()).filter(|l| !l.is_empty()) {
            let typing = segment(raw);
            let started = std::time::Instant::now();
            let shown = shown_phrase(raw);
            let took = started.elapsed().as_secs_f64() * 1e6;
            times.push(took);
            let (plain, rest, finished) = (show(&typing), show(&segment_shown(raw, shown.as_ref())), show(&segment_finishing(raw)));
            let phrase = kana_first(|| finishing_phrases(raw)).2.is_some();
            let signs = shown.as_ref().and_then(|shown| shown.tokens.last()).filter(|_| !phrase)
                .map(|t| resting_signs(&t.raw, t.raw.len() == raw.len()).iter().map(|sign| if *sign { '1' } else { '0' }).collect::<String>()).unwrap_or_default();
            let same = |text: String| if text == plain { "=".to_string() } else { text };
            out += &format!("{raw}\t{plain}\t{}\t{}\t{signs}\t{took:.0}\n", same(rest), same(finished));
        }
        times.sort_by(f64::total_cmp);
        let at = |q: f64| times.get(((times.len() as f64 - 1.0) * q) as usize).copied().unwrap_or(0.0);
        out += &format!("#\t{:.0}\t{:.0}\t{:.0}\t{:.0}\n", at(0.5), at(0.95), at(0.99), at(1.0));
        std::fs::write(format!("{path}.rest{label}.tsv"), out).unwrap();
        println!("lines {}", times.len());
    }

    #[test]
    fn segmentation_probe() {
        let Ok(path) = std::env::var("AZK_SEGMENT_PROBE") else { return };
        let show = |tokens: &[Token]| tokens.iter().map(|t| match t.kind {
            TokenKind::English => format!("[{}]", t.raw),
            TokenKind::Romaji => t.raw.clone(),
        }).collect::<Vec<_>>().join("|");
        let mut out = String::new();
        for raw in std::fs::read_to_string(&path).unwrap().lines().map(str::trim).filter(|l| !l.is_empty() && !l.starts_with('#')) {
            let (raw, expected) = raw.split_once('\t').unwrap_or((raw, ""));
            let typing = show(&segment(raw));
            let finishing = show(&segment_finishing(raw));
            let ok = expected.is_empty() || finishing == expected;
            out.push_str(&format!("{}\t{raw}\ttyping={typing}\tfinishing={finishing}\texpected={expected}\n", if ok { "OK" } else { "NG" }));
        }
        std::fs::write(format!("{path}.out.tsv"), out).unwrap();
    }

    /// 2026-10-28: 母音の抜けを直す候補 (vowel_repairs) を書き出す (AZK_REPAIR_PROBE に 1 行 1 入力。結果は <path>.out.tsv に 入力<TAB>位置:母音 …)
    /// 2026-11-04 (仕事 20): 3 列目に英字の区切りの中の候補 (vowel_repairs_in_english。組は ; で区切る)、4 列目にその時間 (マイクロ秒)
    #[test]
    fn vowel_repair_probe() {
        let Ok(path) = std::env::var("AZK_REPAIR_PROBE") else { return };
        let mut out = String::new();
        for raw in std::fs::read_to_string(&path).unwrap().lines().map(str::trim).filter(|l| !l.is_empty() && !l.starts_with('#')) {
            let raw = raw.split('\t').next().unwrap();
            let repairs: Vec<String> = vowel_repairs(&segment_finishing(raw), true).iter().map(|(p, v)| format!("{p}:{v}")).collect();
            let started = std::time::Instant::now();
            let groups = vowel_repairs_in_english(raw, &segment_finishing(raw), std::time::Duration::MAX).unwrap();
            let micros = started.elapsed().as_micros();
            let groups: Vec<String> = groups.iter().map(|g| g.iter().map(|(p, v)| format!("{p}:{v}")).collect::<Vec<_>>().join(" ")).collect();
            out.push_str(&format!("{raw}\t{}\t{}\t{micros}\n", repairs.join(" "), groups.join(";")));
        }
        std::fs::write(format!("{path}.out.tsv"), out).unwrap();
    }

    /// 2026-12-23: 打っている途中のどこかで手が止まり、英語の句を見せたとき (shown_phrase)、打ち終えた区切りがそれで替わるか
    /// (AZK_SHOWN_PHRASE_PROBE に 1 行 1 入力。結果は <path>.out.tsv に 行の番号 (1 から)<TAB>句を見せた途中の数<TAB>打ち終えの区切りが替わる途中の数<TAB>
    /// 打ち終えの句の空白の数 (Space)<TAB>句を 1 回見る時間の最大 (マイクロ秒)<TAB>Enter での空白の数<TAB>句を見せた途中の位置。入力の字は書かない。替わらない・句の無い行は書かず、終わりに #<TAB>行の数<TAB>途中の数<TAB>平均の時間<TAB>見せた句を持って続きを打った 1 回の区切りの時間の平均<TAB>最大<TAB>同じ列のふつうの区切りの平均)
    #[test]
    fn shown_phrase_probe() {
        let Ok(path) = std::env::var("AZK_SHOWN_PHRASE_PROBE") else { return };
        let (mut out, mut lines, mut stops, mut total) = (String::new(), 0, 0u64, 0.0);
        let timed = |f: &dyn Fn() -> Vec<Token>| { let started = std::time::Instant::now(); std::hint::black_box(f()); started.elapsed().as_secs_f64() * 1e6 };
        let mut held: Vec<(f64, f64)> = vec![];
        for (n, raw) in std::fs::read_to_string(&path).unwrap().lines().map(|l| l.split('\t').next().unwrap_or("").trim()).enumerate() {
            if raw.is_empty() || raw.starts_with('#') { continue; }
            lines += 1;
            // 見える形 (どの字が英字か)
            let look = |tokens: &[Token]| tokens.iter().flat_map(|t| vec![t.kind == TokenKind::English; t.raw.len()]).collect::<Vec<bool>>();
            let plain = look(&segment(raw));
            let (mut shown, mut changed, mut slowest, mut spots) = (0, 0, 0.0f64, vec![]);
            for at in (1..=raw.len()).filter(|&at| raw.is_char_boundary(at)) {
                stops += 1;
                if !may_have_phrase(&raw[..at]) { continue; }
                let started = std::time::Instant::now();
                let phrase = shown_phrase(&raw[..at]);
                let took = started.elapsed().as_secs_f64() * 1e6;
                total += took;
                slowest = slowest.max(took);
                let Some(phrase) = phrase else { continue };
                shown += 1;
                spots.push(at.to_string());
                if at < raw.len() {
                    let next = &raw[..=at];
                    held.push((timed(&|| segment_shown(next, Some(&phrase))), timed(&|| segment(next))));
                    if look(&segment_shown(raw, Some(&phrase))) != plain { changed += 1; }
                }
            }
            let spaces = segment_finishing_with_spaces(raw).1.len();
            if shown + changed + spaces > 0 { out += &format!("{}\t{shown}\t{changed}\t{spaces}\t{slowest:.0}\t{}\t{}\n", n + 1,
                kana_first(|| segment_finishing_with_spaces(raw).1.len()), spots.join(",")); }
        }
        let mean = |pick: fn(&(f64, f64)) -> f64| held.iter().map(pick).sum::<f64>() / held.len().max(1) as f64;
        out += &format!("#\t{lines}\t{stops}\t{:.0}\t{:.0}\t{:.0}\t{:.0}\n", total / stops.max(1) as f64, mean(|t| t.0), held.iter().map(|t| t.0).fold(0.0, f64::max), mean(|t| t.1));
        std::fs::write(format!("{path}.out.tsv"), out).unwrap();
    }

    /// 2026-10-24: 打鍵ごとの区切りの時間 (AZK_SEGMENT_TIMING に 1 行 1 入力。1 字打つたびに頭からその字までを segment で区切り、最後に segment_finishing。
    /// 結果は <path>.timing<AZK_TIMING_LABEL>.tsv。AZK_NO_UNKNOWN_RULE で表に無い語の規則の前と比べる)
    #[test]
    fn segmentation_timing() {
        let Ok(path) = std::env::var("AZK_SEGMENT_TIMING") else { return };
        let label = std::env::var("AZK_TIMING_LABEL").unwrap_or_default();
        let _ = segment_finishing("warmupdesu");
        let micros = |f: &dyn Fn()| { let t = std::time::Instant::now(); f(); t.elapsed().as_secs_f64() * 1e6 };
        let (mut out, mut keys, mut finishing) = (String::new(), vec![], vec![]);
        for raw in std::fs::read_to_string(&path).unwrap().lines().map(str::trim).filter(|l| !l.is_empty() && !l.starts_with('#')) {
            let times: Vec<f64> = raw.char_indices().map(|(at, c)| micros(&|| { std::hint::black_box(segment(&raw[..at + c.len_utf8()])); })).collect();
            let fin = micros(&|| { std::hint::black_box(segment_finishing(raw)); });
            let max = times.iter().cloned().fold(0.0, f64::max);
            out += &format!("{}\t{:.0}\t{:.0}\t{:.0}\t{raw}\n", raw.len(), times.iter().sum::<f64>() / times.len() as f64, max, fin);
            keys.extend(times);
            finishing.push(fin);
        }
        let summary = |v: &mut Vec<f64>| {
            v.sort_by(|a, b| a.partial_cmp(b).unwrap());
            let at = |q: f64| v[((v.len() - 1) as f64 * q) as usize];
            format!("n={} mean={:.0} p50={:.0} p90={:.0} p99={:.0} max={:.0}", v.len(), v.iter().sum::<f64>() / v.len() as f64, at(0.5), at(0.9), at(0.99), at(1.0))
        };
        let head = format!("# 規則={} 打鍵ごと(µs): {}\n# 打ち終え(µs): {}\n# 長さ\t平均\t最大\t打ち終え\t入力\n",
            if unknown_word_rule() { "あり" } else { "なし" }, summary(&mut keys), summary(&mut finishing));
        std::fs::write(format!("{path}.timing{label}.tsv"), head + &out).unwrap();
    }
}
