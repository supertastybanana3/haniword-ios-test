//! キーボードの拡張 (Swift) から呼ぶ C の関数。宣言は include/haniword_english.h。
//!
//! 呼び方は Windows 版の IME 本体 (crates/client/src/engine/composition.rs) と同じ流れ:
//! - 入力を始めるとき: `hw_english_begin` (キャレットの前の字。英単語の後ろの , . を 、。にするかの判定に使う)
//! - 字を打つたび: 打った文字の列 (打ったキーそのまま) を `hw_english_plan` に渡し、返った組み立て方で入力中の文字列を入れ直す
//!   (Windows 版の apply_auto_english。英字はそのまま (.direct)、ローマ字はローマ字かな変換 (.roman2kana) で入れる)
//! - BackSpace: `hw_english_backspace` で打った文字の列の残す長さを決める
//! - 確定したとき: `hw_english_did_commit` (学習・文の英語らしさ・今の文に日本語があるか)
//!
//! 文字列はみな UTF-8。返した文字列は `hw_english_free` で放す。判定の中で panic しても、キーボードは落とさずに「入れ直さない」を返す。

use std::cell::Cell;
use std::ffi::{c_char, CStr, CString};
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::OnceLock;

use crate::engine::auto_english::{self, TokenKind};

/// 表を読み終えたか (読み終えるまでは判定しない。キーボードを開いた直後の打鍵を待たせないため)
static READY: AtomicBool = AtomicBool::new(false);
/// 表を読む糸を起こしたか (1 つのプロセスで 1 回)
static STARTED: AtomicBool = AtomicBool::new(false);

thread_local! {
    /// 入力を始めたときのキャレットの直前の字 (数字の間の . , の判定。Windows 版の comp.char_before)
    static CHAR_BEFORE: Cell<Option<char>> = const { Cell::new(None) };
}

pub(crate) unsafe fn text_arg<'a>(p: *const c_char) -> Option<&'a str> {
    if p.is_null() {
        return None;
    }
    CStr::from_ptr(p).to_str().ok()
}

pub(crate) fn guarded<T>(fallback: T, f: impl FnOnce() -> T) -> T {
    catch_unwind(AssertUnwindSafe(f)).unwrap_or(fallback)
}

/// 表の置き場 (拡張の bundle の中) と、学習を書く置き場 (NULL なら書かない) を渡し、裏で表を読み始める。キーボードを開くたびに呼んでよい
///
/// # Safety
/// 引数は NULL か、NUL で終わる UTF-8 の文字列
#[no_mangle]
pub unsafe extern "C" fn hw_english_init(resource_dir: *const c_char, data_dir: *const c_char, enabled: bool) {
    let resource_dir = text_arg(resource_dir).map(PathBuf::from);
    let data_dir = text_arg(data_dir).map(PathBuf::from);
    guarded((), || {
        if let Some(dir) = &data_dir {
            let _ = std::fs::create_dir_all(dir);
        }
        crate::platform::set_resource_dir(resource_dir);
        shared::set_app_data_dir(data_dir);
        shared::set_auto_english(enabled);
    });
    if STARTED.swap(true, Ordering::AcqRel) {
        return;
    }
    let _ = std::thread::Builder::new().name("haniword-english-load".into()).spawn(|| {
        let ok = catch_unwind(|| {
            // 表を読む (英単語の表・名前の表・英字 1 字＋語の表・社名の表) のは最初の判定のとき。ここで 1 回通しておく
            let _ = auto_english::segment("ipadwotsukau");
            let _ = auto_english::segment_finishing_with_spaces("pythondekaku");
            let _ = auto_english::canonical_case("ipad");
            let _ = auto_english::english_name_case("einstein");
            let _ = auto_english::initial_word_case("j", "ri-gu");
            // かなの並びの割合の表と、かなの打ち方の表 (つなげて打った英語の句を分けるときに引く)
            let _ = crate::engine::embedded::japanese_cost("kaku");
        });
        if ok.is_ok() {
            READY.store(true, Ordering::Release);
        }
        // 英語の句を分ける次の語の表 (next_words/next_en.hwn) も、キーボードを開いたときに裏で開いておく (打ち終えのときに待たせない)
        let _ = catch_unwind(|| crate::engine::next_word::spell_tables().len());
    });
}

/// 表を読み終えたか
#[no_mangle]
pub extern "C" fn hw_english_ready() -> bool {
    READY.load(Ordering::Acquire)
}

/// 入力を始めるときに、キャレットの前の文字列 (後ろの 40 字ほど) を渡す。reached_start は入力欄の頭まで届いたか。読めなければ NULL
///
/// # Safety
/// text は NULL か、NUL で終わる UTF-8 の文字列
#[no_mangle]
pub unsafe extern "C" fn hw_english_begin(text_before: *const c_char, reached_start: bool) {
    let before = text_arg(text_before).map(str::to_string);
    guarded((), || {
        CHAR_BEFORE.set(before.as_deref().and_then(|t| t.chars().last()));
        auto_english::set_text_before(before.as_deref().map(|t| (t, reached_start)));
        crate::lanes::reset();
    });
}

/// 入力を始めたときのキャレットの直前の字
pub(crate) fn char_before() -> Option<char> {
    CHAR_BEFORE.get()
}

/// 入れ直す 1 切れ
#[derive(Debug, Clone, PartialEq)]
pub enum Piece {
    /// そのまま入れる (英字・語の間の空白・数字の間の . ,)
    Direct(String),
    /// ローマ字かな変換で入れる
    Roman(String),
}

/// 打った文字の列からの組み立て方
#[derive(Debug, Clone, PartialEq)]
pub struct Plan {
    /// 英字の語が入っているか (次の打鍵の english_active)
    pub english: bool,
    pub pieces: Vec<Piece>,
    /// 小文字で打って英字のまま入れた語の (入れた形, 大文字小文字のもう一方の形)。候補の一覧の 2〜3 番に、頭の候補のその語を替えた形を出す
    /// (Windows 版の Composition::case_alternates。c6dcf49)
    pub case_alternates: Vec<(String, String)>,
}

/// Windows 版の apply_auto_english (composition.rs) の組み立て方の部分。ipc に入れる代わりに切れを並べて返す。
/// 英字の語も無く、前の打鍵でも英字が無かったら None (入れ直さない)
pub fn insertion_plan(typed: &str, finishing: bool, english_active: bool, char_before: Option<char>) -> Option<Plan> {
    use auto_english::segment_finishing_with_spaces;
    // 打ち終えたときは、空白なしで打った英語の句の語の切れ目 (打った列のバイトの位置) に半角の空白を入れる。
    // 打っている途中も、製品名の表の綴り (aftereffects) は表記 (After Effects) にして見せる
    let (tokens, spaces) = if finishing { segment_finishing_with_spaces(typed) } else { auto_english::segment_with_products(typed) };
    plan_from_tokens(typed, tokens, spaces, english_active, char_before, &[])
}

/// 区切った列からの組み立て方。ranges: 打った列の中の位置と、そこから始まる英字の語の代わりに入れる字 (韓国語・中国語の範囲。lanes.rs)
pub(crate) fn plan_from_tokens(typed: &str, tokens: Vec<auto_english::Token>, spaces: Vec<usize>, english_active: bool, char_before: Option<char>,
    ranges: &[(usize, String)]) -> Option<Plan> {
    use auto_english::{canonical_case, has_english, runs};
    let english = has_english(&tokens);
    if !english && !english_active {
        return None;
    }
    let mut pieces = vec![];
    if tokens.is_empty() {
        return Some(Plan { english: false, pieces, case_alternates: vec![] });
    }
    let all_runs = runs(&tokens);
    // 数字の間の . , は英字のまま入れる (ローマ字の表だと 。 、 に戻る)。区切りが打った列とずれていれば使わない
    let marks = if auto_english::number_punctuation() && all_runs.iter().map(|(t, _)| t.len()).sum::<usize>() == typed.len() {
        number_marks_in_typed(typed, char_before)
    } else {
        vec![]
    };
    let mut case_alternates = vec![];
    let mut offset = 0;
    for (k, (text, kind)) in all_runs.iter().cloned().enumerate() {
        let start = offset;
        offset += text.len();
        if let Some((_, shown)) = ranges.iter().find(|(at, _)| *at == start) {
            pieces.push(Piece::Direct(shown.clone()));
            continue;
        }
        match kind {
            TokenKind::English => {
                // 決まった表記に直す (github → GitHub)。普通の英単語と同じ綴りの名前 (windows・zoom) は、和文にすき間なくつながっているときだけ
                // すぐ前が数字 (半角・全角) なら、単位の表の語は単位の形 (数字 + gb → GB・mah → mAh) にし、和文につながるときだけ直す表の形は当てない
                // (Windows 版の composition.rs の english_run_forms と同じ。2d03ffa)
                let digit = |c: char| c.is_ascii_digit() || ('０'..='９').contains(&c);
                let after_number = k > 0 && all_runs[k - 1].1 == TokenKind::Romaji && all_runs[k - 1].0.chars().next_back().is_some_and(digit);
                // 数字＋半角の空白 1 つのすぐ後ろ (3 zoom) も、和文につながるときだけ直す表の形は当てずに打ったまま (単位の形は空白なしのときだけ)
                let after_number_space = k > 0 && all_runs[k - 1].1 == TokenKind::Romaji && {
                    let mut before = all_runs[k - 1].0.chars().rev();
                    before.next() == Some(' ') && before.next().is_some_and(digit)
                };
                let glued = glued_to_japanese(&all_runs, k) && !after_number && !after_number_space;
                let unit = after_number.then(|| auto_english::unit_case_after_number(&text)).flatten();
                let fixed = unit.or_else(|| canonical_case(&text)).or_else(|| glued.then(|| auto_english::japanese_context_case(&text)).flatten())
                    // 英字 1 字＋語 (jri-gu → Jリーグ・xziku → x軸) の字は、表の多い形に
                    .or_else(|| all_runs.get(k + 1).filter(|(_, kind)| *kind == TokenKind::Romaji)
                        .and_then(|(after, _)| auto_english::initial_word_case(&text, after)));
                // 英語の固有名詞の表 (einstein → Einstein) も
                let fixed = fixed.map(str::to_string).or_else(|| auto_english::english_name_case(&text))
                    // 英語の文の中で句読点や / とつながったまま 1 つの語になった並び (graphql/gitlab・powershell.) は、英字の部分ごとに表の表記に
                    // (Windows 版の composition.rs と同じ。52e5c89・9007a45)
                    .or_else(|| auto_english::canonical_case_parts(&text));
                // かなのすぐ後ろの . に続く、小文字で打った拡張子 (siryou.pdf) は直さずに渡す
                let kana_dot = k > 0 && all_runs[k - 1].1 == TokenKind::Romaji && auto_english::kana_dot_extension(&all_runs[k - 1].0, &text);
                let fixed = if kana_dot { None } else { fixed };
                let typed_run = text.clone();
                let text = match auto_english::case_fix_enabled().then_some(fixed).flatten() {
                    Some(fixed) => fixed,
                    None => text,
                };
                // 表の表記と打ったままの形の、一覧の 2〜3 番に出すもう一方 (表記直しがオンで、拡張子の形でないとき。Windows 版 c6dcf49)。
                // 単位の形にした語 (数字のすぐ後ろの単位) は出さない (単位は決まった形。2d03ffa)
                if auto_english::case_fix_enabled() && !kana_dot && unit.is_none() {
                    if let Some(other) = auto_english::other_case_form(&typed_run, &text) {
                        case_alternates.push((text.clone(), other));
                    }
                }
                pieces.push(Piece::Direct(text));
                // 英語の句の語の切れ目 (次も英字の語) なら、続けて半角の空白
                if spaces.contains(&offset) && all_runs.get(k + 1).is_some_and(|(_, kind)| *kind == TokenKind::English) {
                    pieces.push(Piece::Direct(" ".to_string()));
                }
            }
            TokenKind::Romaji => {
                // ローマ字の並びの終わりの n 1 つのすぐ後ろに英字の語が来るなら ん にする (henAB = へん + AB)
                let before_english = all_runs.get(k + 1).is_some_and(|(_, kind)| *kind == TokenKind::English);
                let text = if before_english && text.ends_with('n') && !text.ends_with("nn")
                    && text.bytes().all(|b| b.is_ascii_lowercase()) { format!("{text}n") } else { text };
                let mut piece_start = 0;
                for &at in marks.iter().filter(|&&at| at >= start && at < start + text.len()) {
                    let at = at - start;
                    if at > piece_start {
                        pieces.push(Piece::Roman(roman_piece_form(&text[piece_start..at])));
                    }
                    pieces.push(Piece::Direct(text[at..at + 1].to_string()));
                    piece_start = at + 1;
                }
                if piece_start < text.len() {
                    pieces.push(Piece::Roman(roman_piece_form(&text[piece_start..])));
                }
            }
        }
    }
    Some(Plan { english, pieces, case_alternates })
}

/// 記号の全角・半角の設定 (Windows 版の composition.rs の SymbolForms)
pub struct SymbolForms {
    /// 全角にする記号 (半角の字)
    pub full: Vec<char>,
    /// ¥ キーで ¥ を入れる (false なら \\)
    pub yen: bool,
}

fn symbol_forms() -> &'static SymbolForms {
    static FORMS: OnceLock<SymbolForms> = OnceLock::new();
    FORMS.get_or_init(|| {
        let input = shared::AppConfig::read_or_default().input;
        SymbolForms {
            full: input.fullwidth_symbols.chars().filter(|c| shared::CONFIGURABLE_SYMBOLS.contains(*c)).collect(),
            yen: input.yen_key != "backslash",
        }
    })
}

/// 英数字は半角にする。記号は設定 (fullwidth_symbols) で記号ごとに全角か半角か、￥ は yen_key で ¥ か \\ か。
/// ローマ字表で日本語の記号になるもの (。、・「」ー〜) はそのまま。Windows 版の composition.rs の apply_character_form_with と同じ
pub fn apply_character_form_with(text: &str, forms: &SymbolForms) -> String {
    let full = |c: char| forms.full.contains(&c);
    text.chars()
        .map(|c| match c {
            '＼' => if full('\\') { '＼' } else { '\\' },
            '￥' => match (forms.yen, full('\\')) {
                (true, true) => '￥',
                (true, false) => '¥',
                (false, true) => '＼',
                (false, false) => '\\',
            },
            '”' | '“' => if full('"') { c } else { '"' },
            '’' | '‘' => if full('\'') { c } else { '\'' },
            '\u{FF01}'..='\u{FF5E}' => {
                let half = char::from_u32(c as u32 - 0xFEE0).unwrap_or(c);
                if half.is_ascii_alphanumeric() || !full(half) { half } else { c }
            }
            _ => c,
        })
        .collect()
}

/// 1 字を、Windows 版がかなの入力中に記号を打ったときの形に (全角にしてから設定の形に)。
/// iPad では明示のキーがある / \\ [ ] はそのまま (Windows 版の ・ ￥ 「 」 にしない)
fn widened_symbol(c: char) -> String {
    if c.is_ascii_alphanumeric() || matches!(c, '/' | '\\' | '[' | ']') || !c.is_ascii_punctuation() {
        return c.to_string();
    }
    crate::engine::full_width::to_fullwidth(&c.to_string(), false)
}

/// iPad の日本語の面・数字と記号の面のキーで打った字の形。設定で選べる記号 (! ? ( ) @ など) だけを、
/// Windows 版でかなの入力中に打ったときと同じ形にする (! ? ~ は全角、ほかは半角)。、。ー「」〜 など、キーが入れる日本語の記号・英数字はそのまま
pub fn key_symbol_form(text: &str) -> String {
    let widened: String = text.chars()
        .map(|c| if shared::CONFIGURABLE_SYMBOLS.contains(c) { widened_symbol(c) } else { c.to_string() })
        .collect();
    apply_character_form_with(&widened, symbol_forms())
}

/// ローマ字として入れ直す切れの記号を、日本語の入力の形に (. → 。、, → 、、- → ー、! → ！ など。Windows 版の to_fullwidth と apply_character_form)。
/// 英字・数字はそのまま (iPad の変換器のローマ字かな変換に渡す)
pub fn roman_piece_form(text: &str) -> String {
    let widened: String = text.chars().map(widened_symbol).collect();
    apply_character_form_with(&widened, symbol_forms())
}

/// 打った列に、数字の間の . , (小数点・桁区切り) か数字の前の - があるか (設定 number_punctuation がオンのとき)
pub fn has_number_marks(typed: &str, char_before: Option<char>) -> bool {
    auto_english::number_punctuation() && !number_marks_in_typed(typed, char_before).is_empty()
}

/// 数字に続けて数字を打ったとき、読みの最後の 。 、 を小数点・桁区切りに直すなら、入れる字 ("." か ",")。
/// Windows 版の composition.rs の number_mark_fix と同じ (前の数字は全角でもよい。入れるのはいつも半角)
pub fn number_mark_fix(reading: &str, char_before: Option<char>) -> Option<&'static str> {
    let chars: Vec<char> = reading.chars().collect();
    let (&mark, rest) = chars.split_last()?;
    if !matches!(mark, '。' | '、' | '．' | '，' | '.' | ',') {
        return None;
    }
    let digit_before = match rest.last() {
        Some(c) => c.is_ascii_digit(),
        None => char_before.is_some_and(is_number_digit),
    };
    digit_before.then_some(if matches!(mark, '。' | '．' | '.') { "." } else { "," })
}

/// runs の k 番目 (英字) のすぐ前か後ろが、すき間なくローマ字の字 (日本語) か (windows + no・zoom + de)。Windows 版の composition.rs と同じ
fn glued_to_japanese(runs: &[(String, TokenKind)], k: usize) -> bool {
    let romaji_letter = |run: Option<&(String, TokenKind)>, at_end: bool| run.is_some_and(|(text, kind)| *kind == TokenKind::Romaji
        && if at_end { text.chars().last() } else { text.chars().next() }.is_some_and(|c| c.is_ascii_alphabetic()));
    romaji_letter(k.checked_sub(1).and_then(|i| runs.get(i)), true) || romaji_letter(runs.get(k + 1), false)
}

/// 打った文字の列から読みを組み直すとき、数字の間の . , (小数点・桁区切り) と数字の前の - として英字のまま入れる位置 (バイト)。
/// Windows 版の composition.rs の number_marks_in_typed と同じ
fn number_marks_in_typed(typed: &str, char_before: Option<char>) -> Vec<usize> {
    let b = typed.as_bytes();
    (0..b.len()).filter(|&i| {
        let mark = b[i];
        if mark == b'-' {
            let before = if i == 0 { char_before.map_or(true, |c| !japanese_letter(c) && c != 'ー') } else { b[i - 1].is_ascii_punctuation() || b[i - 1] == b' ' };
            return before && b.get(i + 1).is_some_and(|c| c.is_ascii_digit());
        }
        if mark != b'.' && mark != b',' { return false; }
        let before = if i == 0 { char_before.is_some_and(is_number_digit) } else { b[i - 1].is_ascii_digit() };
        let after = b[i + 1..].iter().take_while(|c| c.is_ascii_digit()).count();
        before && after > 0 && (mark == b'.' || after == 3 || (after < 3 && i + 1 + after == b.len()))
    }).collect()
}

fn is_number_digit(c: char) -> bool {
    c.is_ascii_digit() || ('０'..='９').contains(&c)
}

fn japanese_letter(c: char) -> bool {
    ('\u{3041}'..='\u{30ff}').contains(&c) || ('\u{3400}'..='\u{9fff}').contains(&c) || ('\u{f900}'..='\u{faff}').contains(&c)
        || ('\u{ff66}'..='\u{ff9f}').contains(&c) || c == '々'
}

/// 組み立て方を 1 行ずつの文字列にする。頭の行は "english=0" か "english=1"、続く行は "D" (そのまま入れる) か "R" (ローマ字かな変換) の後ろに字
pub fn encode_plan(plan: &Plan) -> String {
    let mut out = format!("english={}", u8::from(plan.english));
    for piece in &plan.pieces {
        let (tag, text) = match piece {
            Piece::Direct(text) => ('D', text),
            Piece::Roman(text) => ('R', text),
        };
        out.push('\n');
        out.push(tag);
        out.push_str(text);
    }
    // 大文字小文字のもう一方の形: "C" + 入れた形 + タブ + もう一方の形
    for (shown, other) in &plan.case_alternates {
        if !shown.contains(['\n', '\t']) && !other.contains(['\n', '\t']) {
            out.push_str(&format!("\nC{shown}\t{other}"));
        }
    }
    out
}

/// 打った文字の列 (typed) からの組み立て方。NULL = 入れ直さない (英字が無い・表をまだ読んでいない・判定できない)。
/// finishing は打ち終えたとき (次候補・変換) の区切り、english_active は前の打鍵で英字が入っていたか
///
/// # Safety
/// typed は NUL で終わる UTF-8 の文字列。返り値は hw_english_free で放す
#[no_mangle]
pub unsafe extern "C" fn hw_english_plan(typed: *const c_char, finishing: bool, english_active: bool) -> *mut c_char {
    let Some(typed) = text_arg(typed) else { return std::ptr::null_mut() };
    if !READY.load(Ordering::Acquire) || !auto_english::enabled() || typed.contains(['\n', '\r', '\0']) {
        return std::ptr::null_mut();
    }
    guarded(std::ptr::null_mut(), || {
        let char_before = CHAR_BEFORE.get();
        // 数字の間の . , (小数点・桁区切り) があれば、英字が無くても入れ直す (Windows 版は 。 、 を打ったあとの数字で直す: number_mark_fix・fix_thousands_comma)
        let numbers = has_number_marks(typed, char_before);
        match insertion_plan(typed, finishing, english_active || numbers, char_before) {
            // 数字の間の印で入れ直したときも、次の打鍵で入れ直すように「入れ直している」と返す (1,234 のあとの 5 で 1、2345 に戻す)
            Some(mut plan) => {
                plan.english |= numbers;
                CString::new(encode_plan(&plan)).map_or(std::ptr::null_mut(), CString::into_raw)
            }
            None => std::ptr::null_mut(),
        }
    })
}

/// 次候補 (Space) を押して打ち終えるときの組み立て方。Windows 版の Convert のときの決まり (composition.rs) と同じく、
/// 英語の文の中・入力中の文字列の最後がローマ字の打ちかけの英字 (とだy)・空白なしで打った英語の句・ん を n 1 つで止めた (nn と打つ人)
/// ときだけ、打ち終えたときの区切りで組み直す。ほかは NULL (組み直さない)。pending_latin_end は入力中の文字列の最後の字が英字か
///
/// # Safety
/// typed は NUL で終わる UTF-8 の文字列。返り値は hw_english_free で放す
#[no_mangle]
pub unsafe extern "C" fn hw_english_finish_plan(typed: *const c_char, english_active: bool, pending_latin_end: bool) -> *mut c_char {
    let Some(typed) = text_arg(typed) else { return std::ptr::null_mut() };
    if !READY.load(Ordering::Acquire) || !auto_english::enabled() || typed.is_empty() || typed.contains(['\n', '\r', '\0']) {
        return std::ptr::null_mut();
    }
    guarded(std::ptr::null_mut(), || {
        if !finishing_applies(typed, pending_latin_end) {
            return std::ptr::null_mut();
        }
        let char_before = CHAR_BEFORE.get();
        match insertion_plan(typed, true, english_active, char_before) {
            Some(plan) => CString::new(encode_plan(&plan)).map_or(std::ptr::null_mut(), CString::into_raw),
            None => std::ptr::null_mut(),
        }
    })
}

pub fn finishing_applies(typed: &str, pending_latin_end: bool) -> bool {
    auto_english::in_english_sentence() || pending_latin_end
        || !auto_english::segment_finishing_with_spaces(typed).1.is_empty()
        || (auto_english::spelling().nn && typed.ends_with('n') && !typed.ends_with("nn"))
}

/// BackSpace のあとに打った文字の列のうち残すバイト数。-1 なら打った文字の列とかなの対応が崩れる (以後この入力では判定しない)。
/// english_active (英字が入っている) なら最後の 1 単位 (英字 1 字 / ローマ字 1 音節) を消し、呼び出し側が組み立て直す。
/// そうでなければ変換器がかなを 1 字消すのに合わせ、最後のローマ字の音節が 2 字以下 (と tsu shi chi) なら消し、ほかは -1。Windows 版と同じ
///
/// # Safety
/// typed は NUL で終わる UTF-8 の文字列
#[no_mangle]
pub unsafe extern "C" fn hw_english_backspace(typed: *const c_char, english_active: bool) -> isize {
    let Some(typed) = text_arg(typed) else { return -1 };
    if !READY.load(Ordering::Acquire) {
        return -1;
    }
    guarded(-1, || backspace_keep(typed, english_active).map_or(-1, |keep| keep as isize))
}

pub fn backspace_keep(typed: &str, english_active: bool) -> Option<usize> {
    let tokens = auto_english::segment(typed);
    let Some(last) = tokens.last() else { return Some(0) };
    if english_active {
        let remove = match last.kind {
            TokenKind::English => last.raw.chars().last().map(|c| c.len_utf8()).unwrap_or(0),
            TokenKind::Romaji => last.raw.len(),
        };
        return Some(typed.len().saturating_sub(remove));
    }
    if last.raw.len() <= 2 || last.raw == "tsu" || last.raw == "shi" || last.raw == "chi" {
        Some(typed.len().saturating_sub(last.raw.len()))
    } else {
        None
    }
}

/// 確定したとき。typed は打った文字の列 (対応が崩れていれば NULL)、committed は確定した字、explicit_latin は利用者が英字の候補を選んだか、
/// learn は利用者の選びによる確定か (キーボードを閉じた・ほかの欄に移ったなどの確定では覚えない)。
/// reading は確定の前の入力中の字 (英字の打ち分けで英字に決まった所は英字のまま)、english_active は英字に決まった所があったか。
/// reading が NULL でなければ、ローマ字の打ち方 (し を si と打つか ci と打つかなど) を音ごとに数える
///
/// # Safety
/// 文字列は NULL か、NUL で終わる UTF-8 の文字列
#[no_mangle]
pub unsafe extern "C" fn hw_english_did_commit(typed: *const c_char, committed: *const c_char, reading: *const c_char, english_active: bool, explicit_latin: bool, learn: bool, spaced: bool) {
    let typed = text_arg(typed).map(str::to_string);
    let reading = text_arg(reading).map(str::to_string);
    let committed = text_arg(committed).map(str::to_string);
    if !READY.load(Ordering::Acquire) {
        return;
    }
    guarded((), || {
        let Some(committed) = committed.filter(|c| !c.is_empty()) else { return };
        if learn {
            if let Some(typed) = typed.filter(|t| !t.is_empty()) {
                auto_english::learn_from_commit(&typed, &committed, explicit_latin);
                // 英字を選んだ確定は、ローマ字として打った列ではないので数えない
                if let Some(reading) = reading.filter(|_| !explicit_latin) {
                    count_romaji_style(&typed, &reading, english_active);
                }
            }
        }
        let latin = latin_context_input(&committed);
        auto_english::note_sentence_commit(latin, explicit_latin, spaced);
        auto_english::note_commit(Some(&committed));
    });
}

/// 確定した入力のローマ字の打ち方を、音ごとに数えて書く (Windows 版の record_romaji_style)。打鍵から作ったかなが読みと合うときだけ数える
fn count_romaji_style(typed: &str, reading: &str, english_active: bool) {
    if crate::engine::direct_field::private_field() {
        return;
    }
    let tokens = english_active.then(|| auto_english::segment(typed));
    crate::engine::romaji_style::record(&crate::engine::romaji_style::count_commit(typed, reading, tokens.as_deref()));
}

/// 今の入力欄が覚えない欄か (ユーザー名・ワンタイムコードなど。真のあいだは英字の打ち分けの学習をファイルに書かない)
#[no_mangle]
pub extern "C" fn hw_english_set_private_field(on: bool) {
    crate::engine::direct_field::set_private_field(on);
}

/// 入力欄が変わった (今の文に日本語があるかを忘れる)
#[no_mangle]
pub extern "C" fn hw_english_forget_context() {
    guarded((), || {
        auto_english::note_commit(None);
        auto_english::set_english_sentence(false);
    });
}

/// 英語の文脈の字か (英字の語、英語の文の中の数字・記号)。Windows 版の composition.rs の latin_context_input
fn latin_context_input(text: &str) -> bool {
    latin_commit_text(text) || (auto_english::in_english_sentence() && !text.is_empty()
        && text.chars().all(|c| c.is_ascii() && !c.is_ascii_control())
        && text.chars().any(|c| c.is_ascii_digit() || c.is_ascii_punctuation()))
}

/// 入力中の字が英字だけで、打った列も英字の語だけか (Windows 版の english_only)。typed が None なら打った列が使えない
pub fn english_only(reading: &str, typed: Option<&str>) -> bool {
    if reading.is_empty() || !latin_context_input(reading) {
        return false;
    }
    match typed.filter(|t| !t.is_empty()) {
        Some(typed) => {
            let tokens = auto_english::segment(typed);
            !tokens.is_empty() && tokens.iter().all(|t| t.kind == TokenKind::English || !t.raw.chars().any(|c| c.is_ascii_alphabetic()))
        }
        None => reading.chars().count() >= 2,
    }
}

/// 空白 (次候補) を押したとき、変換に回さず確定して半角の空白を入れるか (英字だけを打っている。Windows 版の english_only_at_boundary)。
/// 最後がローマ字の打ちかけ (my・today) でも、打ち終えた区切りで全体が英単語なら同じ。ん を n 1 つで止めた (run・kon) は変換に回す
pub fn english_only_at_boundary(reading: &str, typed: Option<&str>) -> bool {
    let finishing_english = || match typed {
        None => true,
        Some(typed) => auto_english::segment_finishing(typed).iter()
            .all(|t| t.kind == TokenKind::English || !t.raw.chars().any(|c| c.is_ascii_alphabetic())),
    };
    if english_only(reading, typed) {
        return finishing_english();
    }
    let Some(typed) = typed.filter(|t| !t.is_empty()) else { return false };
    let nn_single = auto_english::spelling().nn && typed.ends_with('n') && !typed.ends_with("nn");
    let pending_latin = reading.chars().last().is_some_and(|c| c.is_ascii_alphabetic());
    !nn_single && pending_latin && finishing_english() && !auto_english::segment_finishing(typed).is_empty()
}

/// 空白で確定して半角の空白を入れるか (english_only_at_boundary)。typed が NULL なら打った列が使えない
///
/// # Safety
/// reading は NUL で終わる UTF-8 の文字列、typed は NULL か NUL で終わる UTF-8 の文字列
#[no_mangle]
pub unsafe extern "C" fn hw_english_only_at_boundary(reading: *const c_char, typed: *const c_char) -> bool {
    let Some(reading) = text_arg(reading) else { return false };
    let typed = text_arg(typed);
    if !READY.load(Ordering::Acquire) || !auto_english::enabled() {
        return false;
    }
    guarded(false, || english_only_at_boundary(reading, typed))
}

/// ん を nn と打つ人か (覚えた打ち方から)。n 1 つで終えた Enter を、見えているとおり n のまま確定するかに使う (Windows 版の enter_reading)
#[no_mangle]
pub extern "C" fn hw_english_types_nn() -> bool {
    guarded(false, || auto_english::spelling().nn)
}

/// 打った列をローマ字として読んだかな (英字になった所の「かな」「カタカナ」の候補。Windows 版の無変換・F6・F7 の代わり)。
/// ローマ字として最後まで読めないとき (英字が残る) は None
pub fn kana_form(typed: &str) -> Option<String> {
    let units = crate::engine::romaji_style::simulate(&roman_piece_form(typed));
    if units.iter().any(|u| u.pending && u.kana.chars().any(|c| c.is_ascii_alphabetic())) {
        return None;
    }
    let kana: String = units.iter().map(|u| u.kana.as_str()).collect();
    (!kana.is_empty() && !kana.chars().any(|c| c.is_ascii_alphabetic())).then_some(kana)
}

/// 打った列のかな (kana_form)。読めなければ NULL。返り値は hw_english_free で放す
///
/// # Safety
/// typed は NUL で終わる UTF-8 の文字列
#[no_mangle]
pub unsafe extern "C" fn hw_english_kana_form(typed: *const c_char) -> *mut c_char {
    let Some(typed) = text_arg(typed) else { return std::ptr::null_mut() };
    guarded(std::ptr::null_mut(), || match kana_form(typed) {
        Some(kana) => CString::new(kana).map_or(std::ptr::null_mut(), CString::into_raw),
        None => std::ptr::null_mut(),
    })
}

/// 確定した字が英字 (と ASCII の記号) だけか。Windows 版の latin_commit_text (記号の全角・半角の設定は見ない)
fn latin_commit_text(text: &str) -> bool {
    let latin_letter = |c: char| c.is_alphabetic() && (c.is_ascii() || ('\u{00c0}'..='\u{024f}').contains(&c));
    !text.is_empty() && text.chars().all(|c| (c.is_ascii() && !c.is_ascii_control()) || latin_letter(c)) && text.chars().any(latin_letter)
}

/// 英字の語が、英単語の表・社名と製品名の表・文脈の表・覚えた英字の語のどれかにあるか (打ち間違いの候補で、英字に決まった所に 1 字足すかを決める)
///
/// # Safety
/// word は NUL で終わる UTF-8 の文字列
#[no_mangle]
pub unsafe extern "C" fn hw_english_known_word(word: *const c_char) -> bool {
    let Some(word) = text_arg(word) else { return false };
    guarded(false, || auto_english::known_latin_word(word))
}

/// 打ち終えの区切りで空白を入れて確定した text (打った列 raw) を、確定の直後の「取り消す」で空白なしに戻すとき、
/// この IME の間は分けない英字の並び (英語の句の並び・製品名の綴り。小文字)。1 行に 1 つ。空白を入れていなければ NULL。返り値は hw_english_free で放す
/// (Windows 版の composition.rs の UndoAutocorrect と同じく undo_for_spaces で決める)
///
/// # Safety
/// text・raw は NUL で終わる UTF-8 の文字列
#[no_mangle]
pub unsafe extern "C" fn hw_english_spaced_phrase_runs(text: *const c_char, raw: *const c_char) -> *mut c_char {
    let (Some(text), Some(raw)) = (text_arg(text), text_arg(raw)) else { return std::ptr::null_mut() };
    guarded(std::ptr::null_mut(), || {
        if !text.contains(' ') {
            return std::ptr::null_mut();
        }
        let (_, spaces) = auto_english::segment_finishing_with_spaces(raw);
        let products = auto_english::finishing_products(raw);
        if spaces.is_empty() && products.is_empty() {
            return std::ptr::null_mut();
        }
        let (_, runs) = auto_english::undo_for_spaces(text, raw, &spaces, &products);
        if runs.is_empty() {
            return std::ptr::null_mut();
        }
        CString::new(runs.join("\n")).map_or(std::ptr::null_mut(), CString::into_raw)
    })
}

/// 空白を入れた英語の句・製品名を、確定の直後の「取り消す」で空白なしに戻した。この IME の間は同じ並びを分けない (decline_phrase)
///
/// # Safety
/// run は NUL で終わる UTF-8 の文字列
#[no_mangle]
pub unsafe extern "C" fn hw_english_decline_phrase(run: *const c_char) {
    let Some(run) = text_arg(run) else { return };
    guarded((), || auto_english::decline_phrase(run));
}

/// iPad の日本語の面・数字と記号の面のキーで打った字の形 (! → ！、( → ( など。設定 fullwidth_symbols に従う)。返り値は hw_english_free で放す
///
/// # Safety
/// text は NUL で終わる UTF-8 の文字列
#[no_mangle]
pub unsafe extern "C" fn hw_english_key_symbol_form(text: *const c_char) -> *mut c_char {
    let Some(text) = text_arg(text) else { return std::ptr::null_mut() };
    guarded(std::ptr::null_mut(), || CString::new(key_symbol_form(text)).map_or(std::ptr::null_mut(), CString::into_raw))
}

/// 候補を選んでいる (変換中) ときに数字を打ったら、確定せずに入力に戻して読みの最後の 。 、 を小数点・桁区切りに直すか
/// (2。 を次候補で選んでから 5。Windows 版の number_continues_conversion)。char_before は入力を始めたときのキャレットの直前の字 (無ければ 0)
///
/// # Safety
/// reading は NUL で終わる UTF-8 の文字列
#[no_mangle]
pub unsafe extern "C" fn hw_english_number_continues(reading: *const c_char, char_before: u32) -> bool {
    let Some(reading) = text_arg(reading) else { return false };
    guarded(false, || auto_english::number_punctuation() && number_mark_fix(reading, char::from_u32(char_before).filter(|_| char_before != 0)).is_some())
}

thread_local! {
    /// ^ _ の上付き・下付きの状態 (Windows 版の comp.script。入力中の字ごとに 1 つ)
    static SCRIPT: Cell<crate::engine::scripts::ScriptState> = Cell::new(crate::engine::scripts::ScriptState::Off);
}

/// 入力を始めるとき・終えたときに、上付き・下付きの状態を消す
#[no_mangle]
pub extern "C" fn hw_script_reset() {
    SCRIPT.set(crate::engine::scripts::ScriptState::Off);
}

/// 記号 (^ _) の直前の、母音 1 打で入ったかな (a_n の あ) を英字に戻すときの英字。Windows 版の composition.rs の vowel_before_script と同じ
pub fn vowel_before_script(typed: &str, reading: &str) -> Option<char> {
    if typed.is_empty() {
        return None;
    }
    let units = crate::engine::romaji_style::simulate(typed);
    let last = units.last().filter(|u| !u.pending && u.keys.len() == 1)?;
    let vowel = last.keys.chars().next().filter(|c| "aiueo".contains(*c))?;
    reading.ends_with(last.kana.as_str()).then_some(vowel)
}

/// 1 字を ^ _ の上付き・下付きとして扱うなら、入れ方を返す (Windows 版の script_applies と insert_script_char)。そうでなければ None
/// (上付き・下付きの途中なら状態を終える。end_script_on_plain_char)。reading は入力中の文字列、typed は打ったキーの列 (使えなければ None)
pub fn script_input(c: char, reading: &str, typed: Option<&str>) -> Option<crate::engine::scripts::ScriptOp> {
    use crate::engine::scripts::{enabled, step, ScriptOp, ScriptState};
    if !enabled() {
        return None;
    }
    let mut state = SCRIPT.get();
    // ふだんの字 (上付き・下付きの途中でなく、^ _ でもない) は、母音の判定をせずにすぐ返す
    if state == ScriptState::Off && c != '^' && c != '_' {
        return None;
    }
    let vowel = typed.and_then(|typed| vowel_before_script(typed, reading));
    let op = step(&mut state, c, reading, vowel);
    if op == ScriptOp::Normal {
        SCRIPT.set(ScriptState::Off);
        return None;
    }
    SCRIPT.set(state);
    Some(op)
}

/// 上付き・下付きの入れ方を 1 行に: "M" + 記号 / "R" + 戻す英字 (無ければ空) + タブ + 字 / "I" + 字 / "0" (何もしない) / "V" + 字
pub fn encode_script_op(op: &crate::engine::scripts::ScriptOp) -> String {
    use crate::engine::scripts::ScriptOp;
    match op {
        ScriptOp::Normal => String::new(),
        ScriptOp::Marker(c) => format!("M{c}"),
        ScriptOp::ReplaceMarker(text, vowel) => format!("R{}\t{text}", vowel.map(String::from).unwrap_or_default()),
        ScriptOp::Insert(text) => format!("I{text}"),
        ScriptOp::Nothing => "0".to_string(),
        ScriptOp::Revert(text) => format!("V{text}"),
    }
}

/// 1 字 (code) を ^ _ の上付き・下付きとして入れるか。NULL ならふつうに入れる。返り値は hw_english_free で放す
///
/// # Safety
/// reading は NUL で終わる UTF-8 の文字列、typed は NULL か NUL で終わる UTF-8 の文字列
#[no_mangle]
pub unsafe extern "C" fn hw_script_input(code: u32, reading: *const c_char, typed: *const c_char) -> *mut c_char {
    let Some(c) = char::from_u32(code) else { return std::ptr::null_mut() };
    let Some(reading) = text_arg(reading) else { return std::ptr::null_mut() };
    let typed = text_arg(typed);
    guarded(std::ptr::null_mut(), || match script_input(c, reading, typed) {
        Some(op) => CString::new(encode_script_op(&op)).map_or(std::ptr::null_mut(), CString::into_raw),
        None => std::ptr::null_mut(),
    })
}

/// hw_english_plan が返した文字列を放す
///
/// # Safety
/// p は NULL か、この crate が返した文字列
#[no_mangle]
pub unsafe extern "C" fn hw_english_free(p: *mut c_char) {
    if !p.is_null() {
        drop(CString::from_raw(p));
    }
}
