//! Windows 版の crates/client/src/engine/embedded_shown.rs のうち、打った列だけから見せる範囲を決める所 (入力中の文字列の構造体に触らない所) を写したもの。
//! scripts/sync_upstream.sh が切り出す。ここは手で直さない

use super::auto_english::{SegmentLearning, Token, TokenKind};
use super::embedded::{self, ready};
use super::korean_lane::{self, Lane};
use super::{kanji_initials, pinyin};
use std::cell::RefCell;
use std::collections::HashSet;

/// 打った列の中の範囲と、その見せ方
#[derive(Debug, Clone, PartialEq)]
pub struct Shown {
    pub language: Lane,
    /// 打った列の中の位置
    pub start: usize,
    pub end: usize,
    /// 打った字 (区切りの ' も)
    pub typed: String,
    pub text: String,
    /// その言語の字で見せるか (偽なら打った英字)
    pub in_text: bool,
    /// 範囲の後ろの、打ちかけの音節の頭 (母音の前まで) の字数 (打っている終わりの範囲だけ)
    pub tail: usize,
    /// 打っている列の全体が (終わりの打ちかけの音節も続きとみて) 中国語の範囲
    pub whole: bool,
    /// 日本の漢字の語 (language は Chinese)
    pub japanese: bool,
    /// 文の中で選んだ日本の漢字の語 (choose)。一覧を作るときは、その後ろに残りも並べる (rank)。まだ選んでいなければ空
    pub kanji: Vec<String>,
}

impl Shown {
    /// 読みに入れる英字 (区切りの ' を除く)
    pub fn keys(&self) -> String {
        self.typed.replace('\'', "")
    }

    /// この範囲に当たる日本の漢字の語。全拼として読み切れる列は、頭の字の並びとみない
    fn words(&self) -> Vec<kanji_initials::Word<'static>> {
        if self.language != Lane::Chinese || (!self.japanese && pinyin::spelled_whole(pinyin::table(), &self.keys())) { return vec![]; }
        kanji_initials::typed_words(&self.typed, self.japanese)
    }
}

/// 打った列の長さごとの、ハングルで見せていた範囲。打っている間の見分けは 1 打前の画面にも頼るので、Backspace で打ち直しても、
/// 同じ列をまっすぐ打った時の 1 打前の画面を渡せるように取っておく
#[derive(Debug, Clone, PartialEq, Default)]
pub struct Screens {
    typed: String,
    /// k 番目は、k + 1 字まで打った画面
    korean: Vec<Vec<Shown>>,
}

impl Screens {
    /// typed の 1 打前まで、打った列が同じか
    fn follows(&self, typed: &str) -> bool {
        typed.len().checked_sub(1).and_then(|len| typed.get(..len)).is_some_and(|head| self.typed.starts_with(head))
    }

    /// 1 打前の画面。last (最後に見せていた範囲) のうち、ハングルの範囲だけを、typed をまっすぐ打った時の物に替える
    pub fn before(&self, last: Vec<Shown>, typed: &str) -> Vec<Shown> {
        let korean = |range: &Shown| range.language == Lane::Korean && range.in_text;
        let seen = if self.follows(typed) { typed.len().checked_sub(2).and_then(|k| self.korean.get(k)) } else { None };
        let mut out: Vec<Shown> = last.into_iter().filter(|range| !korean(range)).chain(seen.into_iter().flatten().cloned()).collect();
        out.sort_by_key(|range| range.start);
        out
    }

    /// typed の画面を足す。打った列が替わった所から後ろは捨てる
    pub fn note(&mut self, typed: &str, ranges: &[Shown]) {
        if typed.is_empty() { *self = Default::default(); return; }
        self.korean.truncate(if self.follows(typed) { typed.len() - 1 } else { 0 });
        self.korean.resize(typed.len() - 1, vec![]);
        self.korean.push(ranges.iter().filter(|range| range.language == Lane::Korean && range.in_text).cloned().collect());
        self.typed = typed.to_string();
    }
}

/// 打っている間の、横 1 行の中国語の候補。1 つの打ちかけで、出してから消えたら、もう出さない (候補の欄が出たり消えたりしない)
#[derive(Debug, Clone, Copy, PartialEq, Default)]
pub enum Row {
    #[default]
    Unseen,
    /// 初めて全体が中国語とみえた字数と、最後にそうみえた字数
    Shown { since: usize, sure: usize },
    /// 消したときの、打った列の字数。それより前まで消したら、また出してよい
    Gone(usize),
}

impl Row {
    /// 打った列と範囲が替わったあとの形。打った列の全体が 1 つの中国語の範囲になったら出す。音節の途中 (woke の前の wok) で見分けが揺れても、
    /// 拼音として読めて、最後に全体とみえてから HELD 字 (長い列では、その 3 分の 1) 続くまでは残す (打つたびに消えたり出たりしない)
    pub fn next(self, typed: &str, ranges: &[Shown]) -> Row {
        let len = typed.len();
        let chinese = matches!(ranges, [range] if range.whole && !range.text.is_empty());
        let held = |since: usize, sure: usize| if len > sure { len < sure + HELD.max(sure / 3) } else { len >= since };
        match self {
            Row::Gone(from) if len >= from => self,
            Row::Shown { since, .. } if chinese => Row::Shown { since: since.min(len), sure: len },
            _ if chinese => Row::Shown { since: len, sure: len },
            Row::Shown { since, sure } if held(since, sure) && !ranges.iter().any(|range| range.in_text)
                && pinyin::full_prefix(pinyin::table(), &typed.replace('\'', "")) => Row::Shown { since, sure: sure.min(len) },
            Row::Shown { .. } => Row::Gone(len),
            _ => Row::Unseen,
        }
    }

    pub fn shown(self) -> bool {
        matches!(self, Row::Shown { .. })
    }
}

/// 範囲の後ろに何字続いたら、閉じたとみるか
const CLOSED: usize = 3;
/// 列の全体が中国語と見えなくなってから、少なくとも何字まで横 1 行の候補を残すか
const HELD: usize = 3;
/// 母音の無い列を、何字から中国語の簡拼とみるか
const INITIALS: usize = 4;
/// 一覧に並べる中国語の候補の数
const CHINESE_WORDS: usize = 8;

thread_local! {
    /// 打ったままの英字に直して確定した列 (この IME の間は範囲にしない。ファイルには書かない)
    static DECLINED: RefCell<HashSet<String>> = RefCell::new(HashSet::new());
}

fn declined(typed: &str) -> bool {
    DECLINED.with(|d| d.borrow().contains(&typed.replace('\'', "")))
}

pub fn decline(typed: &str) {
    DECLINED.with(|d| d.borrow_mut().insert(typed.replace('\'', "")));
}

/// 母音の無い列の全体を、中国語の簡拼とみるときの字。5 字から文として (4 字は語だけ)。「当たっているか」でなく「日本語・英語・略語・韓国語ではないか」で決める。
/// よく使う英字の並び (latin_before_lanes)・英語の表の語・同じ字だけの列・韓国語の字に組み上がる列は、簡拼とみない。
/// 3 字までは、変換するときに語として見る (pinyin::auto_choice)。中国語の語に当たらず、日本の漢字の語に当たる列は、その語 (真を付けて返す)
fn initials(typed: &str) -> Option<(String, bool)> {
    use super::auto_english::{english_table_word, latin_before_lanes, learned_lane};
    let same = || typed.bytes().all(|b| b == typed.as_bytes()[0]);
    if typed.len() < INITIALS || typed.len() > pinyin::MAX_JUDGED || !typed.bytes().all(|b| b.is_ascii_lowercase()) || !pinyin::vowelless(typed) || same()
        || !korean_lane::lane_enabled(Lane::Chinese) || korean_lane::full_pinyin_only() || latin_before_lanes(typed) || english_table_word(typed)
        || (korean_lane::lane_enabled(Lane::Korean) && (learned_lane(typed) == Some(Lane::Korean) || super::hangul::composes(typed))) {
        return None;
    }
    if pinyin::auto_candidates(pinyin::table(), typed, 1).is_empty() {
        if let Some(word) = kanji_initials::typed_words(typed, false).first().and_then(|word| word.shown().next()) { return Some((word.to_string(), true)); }
        if typed.len() == INITIALS { return None; }
    }
    pinyin::lane_candidates(typed, true).iter().find(|item| item.used == typed.len() && !item.word.is_ascii()).map(|item| (item.word.clone(), false))
}

fn shown(typed: &str, range: embedded::Range, in_text: bool) -> Shown {
    Shown { language: range.language, start: range.start, end: range.end, typed: typed[range.start..range.end].to_string(), text: range.text, in_text, tail: 0, whole: false,
        japanese: range.japanese, kanji: vec![] }
}

/// 範囲を、打っている列の全体にする
pub fn extend(range: &mut Shown, typed: &str) {
    if range.end + range.tail < typed.len() { (range.end, range.typed, range.tail) = (typed.len(), typed.to_string(), 0); }
    range.whole = true;
}

/// 打っている間に見せる範囲と、その言語の字で見せるか。whole: 終わりまで打ったとみた範囲。open: 終わりの打ちかけの音節も続きとみた範囲
fn arranged(typed: &str, whole: Vec<embedded::Range>, open: &[embedded::Range], before: &[Shown]) -> Vec<Shown> {
    let held = |start: usize| before.iter().find(|range| range.start == start);
    // 閉じたかは、打ちかけの音節も入れた終わりで決める
    let closed = |start: usize, end: usize| {
        let end = open.iter().find(|range| range.start == start).map_or(end, |range| range.end.max(end));
        typed.len() >= end + CLOSED || typed.as_bytes().get(end).is_some_and(|b| !b.is_ascii_alphabetic() && *b != b'\'')
    };
    let in_text = |range: &embedded::Range| range.language == Lane::Korean
        || !range.japanese && (held(range.start).is_some_and(|before| before.in_text) || closed(range.start, range.end));
    let mut out: Vec<Shown> = whole.into_iter().map(|range| { let text = in_text(&range); shown(typed, range, text) }).collect();
    for range in open {
        // 1 つ前に見せていた範囲は、打ちかけのまま終わる間も見せる。' をまたぐ範囲と zh の音節 (かなの並びに無い) は、音節の途中でも見せ始める
        if held(range.start).is_none() && !typed[range.start..range.end].contains('\'') && !typed[range.start..].starts_with("zh") { continue; }
        if !out.iter().any(|other| range.start < other.end && other.start < range.end) {
            out.push(shown(typed, range.clone(), in_text(range)));
        }
    }
    out.sort_by_key(|range| range.start);
    out
}

/// 打った列の中の範囲。before: 1 つ前に見せていた範囲 (Screens::before)。finishing: 変換するとき (全部をその言語の字で見せる)
/// pauses: 字ごとの、前の打鍵の間の点 (pauses)
pub fn find(typed: &str, pauses: &[f64], before: &[Shown], finishing: bool) -> Vec<Shown> {
    // 英単語を何百回も引くので、覚えた語のファイルの更新は 1 回だけ見る
    let _learning = SegmentLearning::new();
    let settled = !finishing && before.iter().any(|range| range.whole);
    // 1 打前の画面で、いまも同じ字がハングルで見えていた範囲の頭
    let seen: Vec<usize> = before.iter().filter(|range| range.language == Lane::Korean && range.in_text && range.end < typed.len()
        && typed.get(range.start..range.end) == Some(range.typed.as_str())).map(|range| range.start).collect();
    let found = |typing: bool| -> Vec<embedded::Range> {
        embedded::find(typed, pauses, settled, typing, (!finishing).then_some(&seen)).into_iter()
            .filter(|range| !declined(&typed[range.start..range.end])).collect()
    };
    // 母音の無い列だけのときは、語に当たらなくても中国語の文とみる
    if let Some((text, japanese)) = (!declined(typed) && ready(finishing)).then(|| initials(typed)).flatten() {
        return vec![Shown { language: Lane::Chinese, start: 0, end: typed.len(), typed: typed.to_string(), text, in_text: finishing, tail: 0, whole: !japanese, japanese, kanji: vec![] }];
    }
    let whole = found(false);
    if finishing {
        return whole.into_iter().map(|range| shown(typed, range, true)).collect();
    }
    if whole.is_empty() && !typed.contains('\'') && !typed.contains("zh") && before.iter().all(|range| range.start >= typed.len()) {
        return vec![];
    }
    let open = found(true);
    let mut out = arranged(typed, whole, &open, before);
    let reached = matches!(open.as_slice(), [range] if range.language == Lane::Chinese && !range.japanese && range.start == 0 && range.end == typed.len());
    let last = out.last_mut();
    let end = last.as_ref().map_or(0, |range| range.end);
    if let Some(range) = last.filter(|range| !range.in_text) {
        range.tail = open.iter().find(|open| open.start == range.start && open.end == typed.len()).map_or(0, |open| open.end.saturating_sub(end));
        // 母音まで打った音節は、範囲に入るまではかなで見えている
        if !pinyin::vowelless(&typed[end..end + range.tail]) { range.tail = 0; }
        // 列の全体が中国語なら、母音まで打った音節も英字のまま範囲に入れる
        if range.language == Lane::Chinese && !range.japanese && range.start == 0 && (reached || end == typed.len()) { extend(range, typed); }
    }
    let end = out.last().map_or(0, |range| range.end);
    // ' を打った直後は、すぐ左の 1 音節を英字に起こす。後ろの 1 音節を打ち終えるまでは残し、語で決め直す
    let quote = typed.rfind('\'').filter(|&quote| quote >= end);
    let started = quote.and_then(|quote| if quote + 1 == typed.len() {
        embedded::syllable_before_quote(typed, end)
    } else {
        before.iter().find(|range| range.start >= end && range.start < quote && range.end > quote).map(|range| range.start)
            .filter(|&start| pinyin::syllable_start(pinyin::table(), &typed[quote + 1..]) && !embedded::japanese_n(&typed[start..]))
    });
    if let Some(start) = started {
        out.push(Shown { language: Lane::Chinese, start, end: typed.len(), typed: typed[start..].to_string(), text: String::new(), in_text: false, tail: 0, whole: false,
            japanese: false, kanji: vec![] });
    }
    out
}

/// 範囲の外は split で、範囲は英字の 1 語として分けた区切りと、英字の語の間に入れる空白の位置
pub fn tokens(typed: &str, ranges: &[Shown], split: impl Fn(&str) -> (Vec<Token>, Vec<usize>)) -> (Vec<Token>, Vec<usize>) {
    let (mut tokens, mut spaces, mut at) = (vec![], vec![], 0);
    for range in ranges.iter().map(Some).chain([None]) {
        let start = range.map_or(typed.len(), |range| range.start);
        if at < start {
            let (outside, between) = split(&typed[at..start]);
            tokens.extend(outside);
            spaces.extend(between.into_iter().map(|space| space + at));
        }
        if let Some(range) = range {
            tokens.push(Token { raw: range.typed.clone(), kind: TokenKind::English });
            at = range.end;
        }
    }
    (tokens, spaces)
}
