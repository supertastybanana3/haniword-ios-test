//! 日本語の入力の中に混ぜて打った韓国語 (2 ボル式) と中国語 (拼音・簡拼) を、その言語の字で見せる。アプリの中の試し書きの画面でだけオンにする。
//!
//! 見分けは Windows 版の部品 (embedded・embedded_shown・lane_offer) をそのまま使い、ここは Windows 版の composition.rs の apply_auto_english の
//! 範囲を引き継ぐ所と、変換キーの一覧に足す候補の所だけを、打った列から組み立て方を返す形にしたもの。
//! オフのあいだは、キーボードの側はここの関数を呼ばない (今までの hw_english_* の道のまま)。

use std::cell::RefCell;
use std::ffi::{c_char, CString};

use crate::engine::auto_english::{self, Token, TokenKind};
use crate::engine::embedded_shown::{self, Screens, Shown};
use crate::engine::korean_lane::{self, Lane};
use crate::engine::lane_offer::{self, Place};
use crate::engine::{embedded, pinyin};
use crate::ffi::{self, Plan};

/// いまの入力で見せている範囲と、打鍵ごとの画面 (Windows 版の Composition の embedded・screens)
#[derive(Default)]
struct State {
    shown: Vec<Shown>,
    screens: Screens,
}

thread_local! {
    static STATE: RefCell<State> = RefCell::new(State::default());
}

/// 候補の一覧に足す候補
#[derive(Debug, Clone, PartialEq)]
pub struct Offered {
    pub text: String,
    /// 打った列のうち使うバイト数
    pub used: usize,
}

/// 入れ直し方と、その言語の候補
#[derive(Debug, Clone, PartialEq)]
pub struct LanePlan {
    /// None なら、入力中の文字列はそのままで候補だけを足す
    pub plan: Option<Plan>,
    /// 範囲がある (この入力は学習しない)
    pub ranges: bool,
    /// 候補の一覧に入れる場所 (0 が 1 番)
    pub place: usize,
    pub offered: Vec<Offered>,
}

/// 新しい入力を始めるとき
pub fn reset() {
    STATE.with(|state| state.take());
}

fn split(typed: &str, finishing: bool) -> (Vec<Token>, Vec<usize>) {
    if !auto_english::enabled() {
        return (vec![Token { raw: typed.to_string(), kind: TokenKind::Romaji }], vec![]);
    }
    if finishing { auto_english::segment_finishing_with_spaces(typed) } else { auto_english::segment_with_products(typed) }
}

/// 範囲を入力中の文字列に入れる字
fn text_of(range: &Shown) -> String {
    // 列の全体が中国語なら、選ぶまで打った英字のまま見せる (漢字は候補の側)
    if range.in_text && !range.text.is_empty() && !(range.whole || range.japanese) { range.text.clone() } else { range.typed.clone() }
}

/// 打った列の全体が 1 つの範囲か
fn only<'a>(typed: &str, shown: &'a [Shown]) -> Option<&'a Shown> {
    match shown {
        [range] if range.start == 0 && range.end == typed.len() => Some(range),
        _ => None,
    }
}

/// 打った列の全体が中国語のときの候補の並び (Windows 版の embedded_shown::row_candidates)
fn chinese_row(typed: &str) -> Vec<Offered> {
    pinyin::lane_candidates(typed, true).iter()
        .map(|item| Offered { text: item.word.clone(), used: item.used }).collect()
}

/// 打った列からの入れ直し方。範囲も、足す候補も無く、前の打鍵にも範囲が無ければ None (今までの道で入れる)
pub fn plan(typed: &str, finishing: bool, english_active: bool, char_before: Option<char>) -> Option<LanePlan> {
    if !korean_lane::enabled() || !typed.is_ascii() || typed.is_empty() {
        reset();
        return None;
    }
    embedded::prepare();
    let (mut shown, before) = STATE.with(|state| {
        let mut state = state.borrow_mut();
        let last = std::mem::take(&mut state.shown);
        let had = !last.is_empty();
        let before = state.screens.before(last, typed);
        let shown = embedded_shown::find(typed, &[], &before, finishing);
        if !finishing {
            state.screens.note(typed, &shown);
        }
        (shown, had)
    });
    // 変換するときは、列の全体が中国語かをここで決める (打っている間の印は変換のときには付かない)
    if finishing {
        if let [range] = shown.as_mut_slice() {
            range.whole = range.language == Lane::Chinese && !range.japanese && range.start == 0 && range.end == typed.len();
        }
    }
    let (place, offered) = offered(typed, &shown, finishing);
    STATE.with(|state| state.borrow_mut().shown = shown.clone());
    if shown.is_empty() && offered.is_empty() && !before {
        return None;
    }
    let (tokens, spaces) = embedded_shown::tokens(typed, &shown, |outside| split(outside, finishing));
    let texts: Vec<(usize, String)> = shown.iter().map(|range| (range.start, text_of(range))).collect();
    let mut plan = ffi::plan_from_tokens(typed, tokens, spaces, english_active || before || !shown.is_empty(), char_before, &texts);
    if let Some(plan) = &mut plan {
        plan.english |= !shown.is_empty();
    }
    Some(LanePlan { plan, ranges: !shown.is_empty(), place, offered })
}

/// 候補の一覧に足す、その言語の候補
fn offered(typed: &str, shown: &[Shown], finishing: bool) -> (usize, Vec<Offered>) {
    let whole = only(typed, shown);
    if whole.is_some_and(|range| range.language == Lane::Chinese && !range.japanese) || matches!(shown, [range] if range.whole) {
        return (0, chinese_row(typed));
    }
    if let Some(range) = whole {
        // 韓国語 (入力中の字がもうハングル) と日本の漢字の語。打ったままの英字も並べる
        let mut texts = vec![range.text.clone()];
        texts.extend(range.kanji.iter().cloned());
        texts.push(typed.to_string());
        texts.dedup();
        return (0, texts.into_iter().map(|text| Offered { text, used: typed.len() }).collect());
    }
    // 文の中の範囲は入力中の文字列に入っているので、変換の候補にそのまま出る
    if !finishing || !shown.is_empty() || typed.len() > pinyin::MAX_JUDGED {
        return (0, vec![]);
    }
    let offer = lane_offer::offer(typed);
    let place = match offer.place { Place::First => 0, Place::Second => 1, Place::Fourth => 3 };
    (place, offer.words.into_iter().map(|(text, _)| Offered { text, used: typed.len() }).collect())
}

/// BackSpace のあとに残すバイト数。範囲が無ければ None (今までの道で決める)
pub fn backspace_keep(typed: &str) -> Option<usize> {
    let end = STATE.with(|state| state.borrow().shown.last().map(|range| range.end)).filter(|&end| end <= typed.len())?;
    if end == typed.len() {
        // 範囲の中は 1 打ずつ消す
        return Some(typed.len().saturating_sub(1));
    }
    Some(end + ffi::backspace_keep(&typed[end..], true).unwrap_or(0))
}

/// 1 行ずつの文字列にする。encode_plan の行の後ろに "L"＋範囲があるか (0/1)＋タブ＋場所、"Z"＋使うバイト数＋タブ＋候補
fn encode(lane: &LanePlan) -> String {
    let mut out = lane.plan.as_ref().map(ffi::encode_plan).unwrap_or_default();
    out.push_str(&format!("\nL{}\t{}", u8::from(lane.ranges), lane.place));
    for item in lane.offered.iter().filter(|item| !item.text.contains(['\n', '\t'])) {
        out.push_str(&format!("\nZ{}\t{}", item.used, item.text));
    }
    out
}

/// 韓国語・中国語を使うか。オンにしたときは、裏で表を読み始める
#[no_mangle]
pub extern "C" fn hw_lanes_set(korean: bool, chinese: bool) {
    ffi::guarded((), || {
        korean_lane::set_lanes(korean, chinese);
        reset();
        if korean || chinese {
            embedded::prepare();
        }
    });
}

/// hw_english_plan の代わりに呼ぶ組み立て方 (韓国語・中国語がオンのときだけ)。NULL なら hw_english_plan・hw_english_finish_plan を呼ぶ。返り値は hw_english_free で放す
///
/// # Safety
/// typed は NUL で終わる UTF-8 の文字列
#[no_mangle]
pub unsafe extern "C" fn hw_lanes_plan(typed: *const c_char, finishing: bool, english_active: bool) -> *mut c_char {
    let Some(typed) = ffi::text_arg(typed) else { return std::ptr::null_mut() };
    if !ffi::hw_english_ready() || typed.contains(['\n', '\r', '\0']) {
        return std::ptr::null_mut();
    }
    ffi::guarded(std::ptr::null_mut(), || match plan(typed, finishing, english_active, ffi::char_before()) {
        Some(lane) => CString::new(encode(&lane)).map_or(std::ptr::null_mut(), CString::into_raw),
        None => std::ptr::null_mut(),
    })
}

/// BackSpace のあとに打った文字の列のうち残すバイト数。範囲が無ければ -2 (hw_english_backspace を呼ぶ)
///
/// # Safety
/// typed は NUL で終わる UTF-8 の文字列
#[no_mangle]
pub unsafe extern "C" fn hw_lanes_backspace(typed: *const c_char) -> isize {
    let Some(typed) = ffi::text_arg(typed) else { return -2 };
    ffi::guarded(-2, || backspace_keep(typed).map_or(-2, |keep| keep as isize))
}
