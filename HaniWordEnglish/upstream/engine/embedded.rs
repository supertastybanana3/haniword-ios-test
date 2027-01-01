//! 2026-12-24 (作者の決め): かなの入力の中で打った中国語 (拼音)・韓国語の範囲を見分ける (funehazhongguodesu の zhongguo)。
//!
//! - 打った列を、日本語 (かなの並び)・英単語・中国語 (語と隣どうしの語)・韓国語 (語)・読めない字 のどれかの続きに分け、どの分け方もおなじ物差し
//!   (割合の自然対数) で比べて、いちばんありそうな分け方の中国語・韓国語の範囲を返す。語ごとの例外は持たない
//! - かなの並びの割合は kana_ngrams.bin (FineWeb-2 から数えた、許諾は DATA_LICENSES.md。作り方は tools/kana_ngrams)。無ければ何も見分けない
//! - 全部がローマ字として読める範囲・英単語そのもの・1 音節だけの範囲は、中国語にしない (nihao の列だけなら にはお のまま)。
//!   中国語をまたぐ ' (ni'hao) は、利用者がはっきり示した印なので、これを当てはめない。そのとき ' のある語より左が日本語として読めるなら、
//!   左は範囲に入れない (' は、頭の音節に 1 つだけ入れる打ち方が多い)
//! - 日本の漢字の語を拼音の頭の字だけで打った範囲 (kanji_initials) も、同じ物差しで比べる。' が無ければ 4 字から、' を挟めば 2 字から。
//!   日本語の文の中では、中国語の語も当たる列なら日本の漢字の語が先 (設定で中国語を先にもできる。Order)
//! - 表に無い韓国語の語は、2 ボル式で字母を余らせずに組み上がる音節の並びを、音節の出やすさ (表の語の種類で数える) の値段で読む。表の語のすぐ後ろの続きと、
//!   5 打以上の 2 音節以上の範囲の始まり
//! - 中国語・韓国語がオンのときだけ呼ぶ

use super::hangul;
use super::kanji_initials;
use super::korean_lane::{full_pinyin_only, lane_enabled, Lane};
use super::pinyin::{self, Table};
use std::collections::HashMap;
use std::sync::OnceLock;

/// 見分けた範囲: 打った列の中のバイトの位置と、いちばんありそうな字
#[derive(Debug, Clone, PartialEq)]
pub struct Range {
    pub language: Lane,
    pub start: usize,
    pub end: usize,
    pub text: String,
    /// 日本の漢字の語 (language は Chinese。区切りや範囲の終わりの扱いが同じなので)
    pub japanese: bool,
}

/// 英単語の表に当たるか
#[derive(Debug, Clone, Copy, PartialEq)]
pub enum English {
    No,
    /// 文脈用の表 (2〜4 字の並びも広く持つ) にだけある
    Rare,
    Word,
}

// 値段 (小さいほどありそう)。どれも自然対数の割合と同じ物差し
/// 中国語・韓国語の範囲を始める
const CHINESE: f64 = 4.0;
const KOREAN: f64 = 4.0;
/// 日本の漢字の語を、頭の字だけで打った範囲を始める。音節の字が無くて手がかりが少ないので、中国語より高い
const KANJI: f64 = 8.0;
/// その範囲の、いちばん短い字数
const KANJI_LEAST: usize = 4;
/// かなからその範囲へ入る値段の上。ふつうのかな 2 字のあとは 0.7〜3.6 だが、語のすぐあとの助詞 1 字 (沼が・沼は) のあとは、
/// かなの並びの表を作った文に無いので 10〜14 になり、ほかの助詞のあとと同じ打ち方の語が見分けられなかった
const KANJI_ENTERS: f64 = 3.0;
/// 英単語 1 つと、文脈用の表の語に足す分
const ENGLISH: f64 = 11.0;
const RARE_ENGLISH: f64 = 3.0;
/// 読めない字 1 つと、その並びの始まり
const OTHER: f64 = 5.0;
const OTHER_STARTS: f64 = 3.0;
/// 中国語の範囲が次の語へ続く・ここで終わる (続くのは 7 割)
const CHINESE_GOES_ON: f64 = 0.357;
const FOREIGN_ENDS: f64 = 1.204;
/// 日本語のすぐ後ろの中国語の範囲を、句の頭に来にくい 1 音節の語 (的・和) で始める。その音節がかなとしても読めるとき (で・へ) だけ足す。
/// 語の回数だけでは、前の語に付く語ほど安く、日本語の助詞が中国語の範囲に入っていた (minnadeyige の で が 的)
const LOOSE_HEAD: f64 = 4.0;
/// 韓国語の範囲が次の語へ続く
const KOREAN_GOES_ON: f64 = 0.5;
/// かなの続きでない所から、ほかの言語の語を始める
const AFTER_FOREIGN: f64 = 1.5;
/// ' を、中国語の区切りとも英語の縮約ともみない読み方に足す (ん のあとの n' は、かなの打ち方でもあるので小さい)
const QUOTE: f64 = 9.0;
const QUOTE_AFTER_N: f64 = 3.0;
/// ' の両側を読めない字のまま残す分け方に、さらに足す (そのまま使うことはまず無いので、中国語の語があればそちらを選ぶ)
const OTHER_ACROSS_QUOTE: f64 = 3.0;
/// ' の左の頭の字 1 つ (z'g の z) より前が日本語として読めるのに、そこから中国語の語を始める分け方に足す
const READING_BEFORE_HEAD: f64 = 4.0;
/// 打っている列の全体がいちど中国語とみえたあと、頭からの中国語をやめる分け方に足す (打つたびに、かなと行き来しない。変換するときは足さない)
const SETTLED: f64 = 6.0;
/// 見当だけで英語の縮約・所有格の左とみた綴りに足す値段 (日本の漢字の語が先のとき。日本語の読みの切れ端に ' と s・t・d が続いた物が多い)
const GUESSED: f64 = 6.0;
/// 1 つの位置に残す分け方の数
const BEAM: usize = 16;
/// 言語の替わり目の手がかりにする、打鍵の長い間。見分けがもともと境目にできる所だけで、間のある所の値段を下げる (間だけで切ることはしない)。
/// 線は、その人のふだんの間 (typo_timing の分布) から決める
pub mod pause {
    /// 間のある替わり目から引く値段 (自然対数)。長い間は言語の替わり目の 22%・ほかの所の 1.8% にあった、その比
    pub const POINT: f64 = 2.5;
    /// 間が空かずに続けて打たれた替わり目に足す値段 (同じ数の、空かなかった側の比)
    pub const STEADY: f64 = 0.25;
    /// 長いとみる線 (ms)。ふだんの間がまだ分からないとき
    pub const LONG: f64 = 650.0;
    /// ふだんの間から決めた線の、下と上の限り
    pub const LONG_LIMITS: (f64, f64) = (450.0, 1500.0);
    /// 考えごとなどの止まりとみて、点を減らし始める所と、0 にする所 (ms)。長いとみる線が LONG より上の人では、同じ割合で伸ばす
    pub const FADES: (f64, f64) = (1500.0, 2000.0);

    /// 設定で決めた長さ (ms)。None は自動
    #[derive(Debug, Clone, Copy, PartialEq, Default)]
    pub struct Limits {
        /// 長いとみる線
        pub long: Option<f64>,
        /// 点を 0 にする所。減らし始める所は、自動のときと同じ割合だけ手前
        pub end: Option<f64>,
    }

    /// ms の間の点 (長くなければ負)。usual: ふだんの間から決めた、長いとみる線。止まりとみた長さは、どちらのしるしにもしない
    pub fn point(ms: f64, usual: f64, limits: Limits) -> f64 {
        let (long, from, to) = match limits.end {
            None => {
                let long = limits.long.unwrap_or(usual);
                let slower = (long / LONG).max(1.0);
                (long, FADES.0 * slower, FADES.1 * slower)
            }
            Some(to) => {
                let from = to * (FADES.0 / FADES.1);
                let long = limits.long.unwrap_or(usual.min(from));
                (long, from.max(long), to)
            }
        };
        if ms < long { -STEADY } else { POINT * ((to - ms) / (to - from)).clamp(0.0, 1.0) }
    }
}

/// 句の頭に来やすい中国語の 1 字の語か (句の頭での割合が、本文の全部での割合より低くない語の一覧。作り方は tools/zh_pinyin/pairs/make_heads.py)
fn begins_phrases(word: &str) -> bool {
    include_str!("zh_heads.txt").lines().next_back().is_some_and(|heads| heads.contains(word))
}

/// 見分ける列の長さの上限
const MAX_KEYS: usize = 200;

/// かなの並びの割合の表
pub struct Kana {
    costs: &'static [u8],
}

const NEXTS: usize = 85;
const BEFORES: usize = 87;
/// 字の番号: 表に無いかな・外の言語の語の入る所・句の頭・前の字が無い
const UNKNOWN: u8 = 83;
const FOREIGN: u8 = 84;
const START: u8 = 85;
const NOTHING: u8 = 86;

/// かなの番号 (tools/kana_ngrams/make_table.py と同じ並び)
fn kana_number(c: char) -> u8 {
    match c {
        'ぁ'..='わ' => c as u8 - 0x41,
        'を' | 'ん' => c as u8 - 0x43,
        'ゔ' => 81,
        'ー' => 82,
        _ => UNKNOWN,
    }
}

impl Kana {
    /// ファイル: 許諾の行 (#)、0 の 1 バイト、"HWK1"、割合 (前の前の字・前の字・次の字)
    pub fn parse(bytes: &'static [u8]) -> Option<Kana> {
        let costs = bytes[bytes.iter().position(|&b| b == 0)? + 1..].strip_prefix(b"HWK1")?;
        (costs.len() == BEFORES * BEFORES * NEXTS).then_some(Kana { costs })
    }

    fn cost(&self, before: [u8; 2], next: u8) -> f64 {
        self.costs[(before[0] as usize * BEFORES + before[1] as usize) * NEXTS + next as usize] as f64 / 16.0
    }
}

/// 韓国語の語を、打つ列の印で引く表 (2 字以上の語)
#[derive(Default)]
pub struct KoreanWords {
    /// 打つ列の印と値段 (印の順)
    words: Vec<(u64, f32)>,
    /// 表に無い語の値段に使う、音節の値段 (ハングルの音節の番号の順)。表が無ければ空
    syllables: Vec<f32>,
}

/// 数えていない語の分も入れた、のべの倍率
const KOREAN_UNCOUNTED: f64 = 2.0;

/// ハングルの音節の数・ふだん使う音節の数 (KS X 1001)・表の語に出ない音節を数えたとみる回数
const HANGUL: usize = 11172;
const USUAL_HANGUL: f64 = 2350.0;
const UNSEEN_HANGUL: f64 = 0.5;
/// 表に無い韓国語の語の値段: 表に無いこと・次の音節へ続く・ここで終わる (表の語は平均 3 音節)
const UNLISTED: f64 = 0.7;
const UNLISTED_GOES_ON: f64 = 0.4;
const UNLISTED_ENDS: f64 = 1.1;
/// 表に無い語の途中の大文字 (濃音 ㅉ・ㄸ の打ち方。日本語や英語の語の途中にはほとんど無い) の分だけ引く
const UNLISTED_TENSE: f64 = 2.0;
/// 打っている間の、韓国語のすぐ後ろの打ちかけの濃音 1 つ (19 の初声のどれか)
const UNFINISHED_HEAD: f64 = 3.0;
/// 表に無い語から範囲を始めるときに足す値段と、いちばん短い打鍵の数 (4 打は略語や英字の並びが当たる)
const UNLISTED_STARTS: f64 = 2.0;
const UNLISTED_LEAST: usize = 5;
/// 表に無い語から始めた範囲のすぐ隣が、かなでない (英字の並びの一部を切り取った形)
const UNLISTED_BESIDE: f64 = 3.0;
/// 打っている間、列の終わりのすぐ近くで終わる 2 音節の語から始める (続きの字で英語や日本語になることが多い)。1 打前の画面で、同じ頭からハングルで
/// 見えていた範囲には、これも下の UNLISTED_AT_END も足さない (見えていた語が、次の 1 打で短くなったり英字に戻ったりしない)
const UNLISTED_EARLY: f64 = 3.0;
/// 打っている間、列の終わりちょうどで終わる語から始める (次の 1 打で別の読みになることが多い)
const UNLISTED_AT_END: f64 = 3.0;
/// 表に無い語から始めた韓国語の範囲の印 (State::word)
const STARTED_UNLISTED: u64 = 1;

impl KoreanWords {
    /// 語<TAB>回数 の表から作る
    pub fn parse(text: &str) -> KoreanWords {
        let rows: Vec<(&str, f64)> = text.lines().filter(|line| !line.starts_with('#'))
            .filter_map(|line| line.split_once('\t')).filter_map(|(word, count)| Some((word, count.trim_end().parse().ok()?))).collect();
        let total = rows.iter().map(|row| row.1).sum::<f64>() * KOREAN_UNCOUNTED;
        let mut words: Vec<(u64, f32)> = rows.iter().filter(|(word, _)| word.chars().nth(1).is_some())
            .filter_map(|(word, count)| Some((hash(hangul_keys(word)?.bytes()), -(count / total).ln() as f32))).collect();
        words.sort_by(|a, b| a.0.cmp(&b.0).then(a.1.total_cmp(&b.1)));
        words.dedup_by_key(|word| word.0);
        let mut counts = vec![0.0; HANGUL];
        for c in rows.iter().filter(|(word, _)| word.chars().nth(1).is_some()).flat_map(|(word, _)| word.chars()) {
            if let Some(count) = (c as usize).checked_sub(0xAC00).and_then(|n| counts.get_mut(n)) { *count += 1.0; }
        }
        let total = counts.iter().sum::<f64>() + UNSEEN_HANGUL * USUAL_HANGUL;
        let syllables = counts.iter().map(|count| -((count + UNSEEN_HANGUL) / total).ln() as f32).collect();
        KoreanWords { words, syllables }
    }

    /// keys の i から始まる、表に無い語とみた読み方 (終わり・音節の数 (3 まで)・値段)。字母を余らせずに組み上がる所だけ
    fn unlisted(&self, keys: &[u8], i: usize) -> Vec<(usize, usize, f64)> {
        let mut out = vec![];
        if self.syllables.is_empty() {
            return out;
        }
        // i からの長さと、音節の数ごとの、いちばん安い値段
        let mut cheapest = [[f64::INFINITY; 4]; 25];
        cheapest[0][0] = UNLISTED;
        for at in 0..cheapest.len() {
            for count in 0..=3 {
                let cost = cheapest[at][count];
                if !cost.is_finite() { continue; }
                if count > 0 { out.push((i + at, count, cost + UNLISTED_ENDS)); }
                for (end, syllable) in syllables_at(keys, i + at) {
                    let Some(there) = cheapest.get_mut(end - i) else { continue };
                    let tense = keys[(i + at).max(i + 1)..end].iter().filter(|key| key.is_ascii_uppercase()).count() as f64;
                    let cost = cost + self.syllables[syllable] as f64 - UNLISTED_TENSE * tense + if count > 0 { UNLISTED_GOES_ON } else { 0.0 };
                    let there = &mut there[(count + 1).min(3)];
                    *there = there.min(cost);
                }
            }
        }
        out
    }
}

fn step(hash: u64, byte: u8) -> u64 {
    (hash ^ byte as u64).wrapping_mul(0x100_0000_01B3)
}

fn hash(bytes: impl Iterator<Item = u8>) -> u64 {
    bytes.fold(0xcbf2_9ce4_8422_2325, step)
}

// ハングルの字母を打つ列 (2 ボル式): 初声・中声・終声
const INITIALS: [&str; 19] = ["r", "R", "s", "e", "E", "f", "a", "q", "Q", "t", "T", "d", "w", "W", "c", "z", "x", "v", "g"];
const VOWELS: [&str; 21] = ["k", "o", "i", "O", "j", "p", "u", "P", "h", "hk", "ho", "hl", "y", "n", "nj", "np", "nl", "b", "m", "ml", "l"];
const LASTS: [&str; 28] = ["", "r", "R", "rt", "s", "sw", "sg", "e", "f", "fr", "fa", "fq", "ft", "fx", "fv", "fg", "a", "q", "qt", "t", "T", "d", "w", "c", "z", "x", "v", "g"];

fn jamo(list: &[&str], keys: &[u8]) -> Option<usize> {
    list.iter().position(|key| !key.is_empty() && key.as_bytes() == keys)
}

/// at から始まるハングルの音節 (終わりと、音節の番号)
fn syllables_at(keys: &[u8], at: usize) -> Vec<(usize, usize)> {
    let mut out = vec![];
    let Some(initial) = keys.get(at..at + 1).and_then(|key| jamo(&INITIALS, key)) else { return out };
    for middle in at + 2..=(at + 3).min(keys.len()) {
        let Some(vowel) = jamo(&VOWELS, &keys[at + 1..middle]) else { continue };
        let open = (initial * 21 + vowel) * 28;
        out.push((middle, open));
        out.extend((middle + 1..=(middle + 2).min(keys.len())).filter_map(|end| Some((end, open + jamo(&LASTS, &keys[middle..end])?))));
    }
    out
}

/// ハングルの音節の並びを打つ列 (2 ボル式)。音節でない字があれば None
fn hangul_keys(word: &str) -> Option<String> {
    word.chars().map(|c| {
        let n = (c as usize).checked_sub(0xAC00).filter(|&n| n < HANGUL)?;
        Some([INITIALS[n / 588], VOWELS[n % 588 / 28], LASTS[n % 28]].concat())
    }).collect()
}

static KANA_TABLE: OnceLock<Option<Kana>> = OnceLock::new();
static KOREAN_WORDS: OnceLock<KoreanWords> = OnceLock::new();

/// IME 本体の隣の表
pub(super) fn file(name: &str) -> Option<&'static [u8]> {
    super::auto_english::words_dir().and_then(|dir| super::next_word::map_file(&dir.join(name)))
}

/// かなの並びの割合の表だけ (いっしょに引く英単語の表は読まない)。試験では、置き場に無ければリポジトリの表
fn kana_ngrams() -> Option<&'static Kana> {
    static TABLE: OnceLock<Option<Kana>> = OnceLock::new();
    TABLE.get_or_init(|| {
        let found = file("kana_ngrams.bin").and_then(Kana::parse);
        #[cfg(test)]
        let found = found.or_else(|| Kana::parse(include_bytes!("../../../AzooKeyCore/Sources/HaniWordEnglish/Tables/kana_ngrams.bin")));
        found
    }).as_ref()
}

/// kana の at 番目の っ について、っ と後ろ 2 字がこの順に続く値 − その 2 字が句の頭から続く値 (1/100 単位)。大きいほど、日本語の っ の続き方として珍しい
pub(super) fn small_tsu_cost(kana: &[char], at: usize) -> Option<i64> {
    let table = kana_ngrams()?;
    let cost = |before: [u8; 2], next: u8| (table.cost(before, next) * 100.0) as i64;
    let number = |back: usize, i: usize| match i.checked_sub(back) { Some(k) => kana_number(kana[k]), None if i + 1 == back => START, None => NOTHING };
    let joined: i64 = (at..kana.len().min(at + 3)).map(|i| cost([number(2, i), number(1, i)], number(0, i))).sum();
    let apart: i64 = kana.get(at + 1).map_or(0, |&c| cost([NOTHING, START], kana_number(c)))
        + kana.get(at + 2).map_or(0, |&c| cost([START, kana_number(kana[at + 1])], kana_number(c)));
    Some(joined - apart)
}

/// かなの並びの割合の表 (無い・形が合わないときは、何も見分けない)。いっしょに引く英単語の表も、ここで先に読む (打鍵の途中で読まない)
fn kana_table() -> Option<&'static Kana> {
    #[cfg(test)]
    if KANA_FOR_TESTS.get() { return Some(flat_kana()); }
    #[cfg(test)]
    if REPOSITORY_KANA_FOR_TESTS.get() { return repository_kana(); }
    KANA_TABLE.get_or_init(|| {
        super::auto_english::loanword_sources();
        file("kana_ngrams.bin").and_then(Kana::parse)
    }).as_ref()
}

fn korean_words() -> &'static KoreanWords {
    #[cfg(test)]
    if let Some(words) = KOREAN_FOR_TESTS.get() { return words; }
    KOREAN_WORDS.get_or_init(|| file("ko_words.tsv").and_then(|bytes| std::str::from_utf8(bytes).ok()).map(KoreanWords::parse).unwrap_or_default())
}

/// 表を裏で読み始める (かなを打ち始めたとき)。かなの表は、空白なしの英語の句を分ける設定でも使う。中国語・韓国語の表は、どちらかがオンのときだけ
pub fn prepare() {
    static JAPANESE: std::sync::Once = std::sync::Once::new();
    static KOREAN: std::sync::Once = std::sync::Once::new();
    static CHINESE: std::sync::Once = std::sync::Once::new();
    let start = |once: &std::sync::Once, load: fn()| once.call_once(|| {
        let _ = std::thread::Builder::new().name("haniword-embedded".into()).spawn(load);
    });
    let lanes = super::korean_lane::enabled();
    if lanes || super::auto_english::phrase_spaces_enabled() { start(&JAPANESE, || { kana_table(); }); }
    // オンの言語は打っている間に増えることがある (設定アプリの「中韓メモ帳」)。裏の糸からは見えないので、ここで見る
    if lane_enabled(Lane::Chinese) { start(&CHINESE, || { pinyin::table(); kanji_initials::table(); }); }
    if lanes { start(&KOREAN, || { korean_words(); }); }
}

#[cfg(test)]
thread_local! {
    static KANA_FOR_TESTS: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
    static REPOSITORY_KANA_FOR_TESTS: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
    static KOREAN_FOR_TESTS: std::cell::Cell<Option<&'static KoreanWords>> = const { std::cell::Cell::new(None) };
}

/// 韓国語の語の表 (語<TAB>回数) を替える。None で戻す
#[cfg(test)]
pub(crate) fn set_korean_words_for_tests(table: Option<&str>) {
    KOREAN_FOR_TESTS.set(table.map(|table| &*Box::leak(Box::new(KoreanWords::parse(table)))));
}

/// どのかなも同じ割合の表で見分ける
#[cfg(test)]
pub(crate) fn set_flat_kana_for_tests(on: bool) {
    KANA_FOR_TESTS.set(on);
}

#[cfg(test)]
fn flat_kana() -> &'static Kana {
    static FLAT: OnceLock<Kana> = OnceLock::new();
    FLAT.get_or_init(|| Kana { costs: vec![48; BEFORES * BEFORES * NEXTS].leak() })
}

/// カタカナ語の元の英単語も英単語とみる (前は見ていなかったので、文脈用の表にもあって中国語の語でもある列 (bangle) を中国語にしていた)
fn english(word: &str) -> English {
    use super::auto_english::{context_word, english_word, loanword_source};
    if english_word(word) || loanword_source(word) { English::Word } else if context_word(word) { English::Rare } else { English::No }
}

fn name(word: &str) -> bool {
    super::auto_english::english_name_case(word).is_some()
}

/// 表を引いてよいか (打っている間は、裏で読み終わるまで引かない)。wait: 読み終わるのを待ってよい (変換するとき)
pub fn ready(wait: bool) -> bool {
    wait || cfg!(test) || (KANA_TABLE.get().is_some() && KOREAN_WORDS.get().is_some() && (!lane_enabled(Lane::Chinese) || pinyin::table_loaded() && kanji_initials::loaded()))
}

/// いまの設定と IME 本体の隣の表で見分けた範囲。finishing: 変換するとき (表をまだ読んでいなければ、読み終わるのを待つ)。打っている間は、読めるまでは範囲なし。
/// settled: 1 つ前の打鍵で、列の全体が中国語だった
pub fn find(typed: &str, pauses: &[f64], settled: bool, typing: bool, under_way: Option<&[usize]>) -> Vec<Range> {
    let (chinese, korean) = (lane_enabled(Lane::Chinese), lane_enabled(Lane::Korean));
    if !chinese && !korean || typed.len() < 3 || typed.len() > MAX_KEYS || !typed.is_ascii() {
        return vec![];
    }
    if !ready(under_way.is_none()) {
        return vec![];
    }
    let Some(kana) = kana_table() else { return vec![] };
    let tables = Tables { kana, chinese: chinese.then(pinyin::table), korean: korean.then(korean_words), kanji: if chinese && !full_pinyin_only() { kanji_initials::table() } else { Default::default() },
        kanji_first: super::korean_lane::kanji_first(), english: &english, name: &name };
    ranges_after(&tables, typed, pauses, settled, typing, under_way)
}

/// 打った列 (' を含まない) を、日本語 (かなの並びと英単語) だけで読んだときの、いちばん安い値段。表が無いか、長すぎる列なら None
pub fn japanese_cost(typed: &str) -> Option<f64> {
    cheapest(kana_table()?, typed, &english, &name)
}

/// 打った列を、かなの並びだけで読んだときの値段 (英単語とはみない)。めずらしい並びほど高い。表が無いか、長すぎる列なら None
pub fn kana_cost(typed: &str) -> Option<f64> {
    cheapest(kana_table()?, typed, &|_| English::No, &|_| false)
}

#[cfg(test)]
fn repository_kana() -> Option<&'static Kana> {
    static REAL: OnceLock<Option<Kana>> = OnceLock::new();
    REAL.get_or_init(|| Kana::parse(include_bytes!("../../../AzooKeyCore/Sources/HaniWordEnglish/Tables/kana_ngrams.bin"))).as_ref()
}

/// 見分けに、リポジトリの表を使う
#[cfg(test)]
pub(crate) fn set_repository_kana_for_tests(on: bool) {
    REPOSITORY_KANA_FOR_TESTS.set(on);
}

/// kana_cost を、リポジトリの表で
#[cfg(test)]
pub(crate) fn kana_cost_for_tests(typed: &str) -> Option<f64> {
    cheapest(repository_kana()?, typed, &|_| English::No, &|_| false)
}

fn cheapest(kana: &Kana, typed: &str, english: &dyn Fn(&str) -> English, name: &dyn Fn(&str) -> bool) -> Option<f64> {
    if typed.is_empty() || typed.len() > MAX_KEYS || !typed.is_ascii() { return None; }
    let tables = Tables { kana, chinese: None, korean: None, kanji: Default::default(), kanji_first: false, english, name };
    let quoted = vec![false; typed.len() + 1];
    let states = Search { tables: &tables, keys: typed, quoted: &quoted, pauses: &[], settled: 0.0, typing: false, under_way: None, order: Order::Chinese, chinese: vec![] }.states();
    states.last()?.iter().map(|state| state.cost).min_by(f64::total_cmp)
}

/// いまの設定と IME 本体の隣の表で、打った列の終わりの ' のすぐ左の音節の頭 (quoted_syllable)。from: その前の範囲の終わり
pub fn syllable_before_quote(typed: &str, from: usize) -> Option<usize> {
    if !lane_enabled(Lane::Chinese) || typed.len() > MAX_KEYS || !typed.is_ascii() || !ready(false) {
        return None;
    }
    quoted_syllable(&Tables { kana: kana_table()?, chinese: Some(pinyin::table()), korean: None, kanji: Default::default(), kanji_first: false, english: &english, name: &name }, typed, from)
}

/// 打った列が ' で終わるとき、すぐ左のいちばん長い拼音の音節の頭。打った直後は、そこをかなから英字に起こして見せる。
/// 左の残りがローマ字として読めて、英語の縮約の左 (she')・引用符の終わり・ん の打ち方 (ren') でないときだけ
pub fn quoted_syllable(tables: &Tables, typed: &str, from: usize) -> Option<usize> {
    let table = tables.chinese?;
    let keys = typed.get(from..)?.strip_suffix('\'')?;
    if keys.contains('\'') { return None; }
    let search = Search { tables, keys, quoted: &[], pauses: &[], settled: 0.0, typing: true, under_way: Some(&[]), order: if tables.kanji_first { Order::Kanji } else { Order::Chinese }, chinese: vec![] };
    let before = |at: usize| keys[..at].is_empty() || search.readable(&keys[..at]);
    if (search.contracted(keys).is_some() && !pinyin::spoken_syllable(table, keys)) || (keys.ends_with('n') && search.readable(keys)) {
        return None;
    }
    (2..=6).rev().filter_map(|len| keys.len().checked_sub(len)).find(|&at| pinyin::spoken_syllable(table, &keys[at..]) && before(at)).map(|at| from + at)
}

/// ん を n' と打つ日本語の綴り (ren'ai・hon'ya) か
pub fn japanese_n(typed: &str) -> bool {
    typed.split_once("n'").is_some_and(|(_, after)| after.starts_with(['a', 'i', 'u', 'e', 'o', 'y'])) && pinyin::romaji_readable(&typed.replace('\'', ""))
}

/// 英語の縮約・所有格の語尾 (' の後ろ)
const CONTRACTED: [&str; 7] = ["s", "t", "re", "ll", "ve", "d", "m"];

/// ' を 1 つ挟んだ英単語の綴り (o'er・c'mon) か。範囲の計算は ' を除いた列で語を引くので、ここだけは打った綴りのまま引く
/// (' 入りの綴りは文脈用の表にある)。その表にあっても数えない物が 2 つある:
/// - 's の左が 1 字 (d's) か、英単語でない拼音の 1 音節 (li's)。左が英単語なら (ma's) 数える
/// - 音節をまるごと打った 2 字以上の中国語の語 (xi'an)。英単語に縮約の語尾が付いた綴り (you're) なら数える
pub fn quoted_word(chinese: Option<&Table>, english: &dyn Fn(&str) -> English, word: &str) -> bool {
    let Some((left, right)) = word.split_once('\'') else { return false };
    if left.is_empty() || right.is_empty() || right.contains('\'') { return false; }
    let common = english(left) == English::Word;
    if right.eq_ignore_ascii_case("s") && (left.len() == 1 || (!common && chinese.is_some_and(|table| pinyin::spoken_syllable(table, left)))) { return false; }
    let contraction = common && CONTRACTED.iter().any(|tail| right.eq_ignore_ascii_case(tail));
    let spelled = |table: &Table| {
        let keys = format!("{left}{right}");
        pinyin::spelled_words(table, &keys, 0, false, false, |cut| cut == left.len()).iter().any(|(end, text, _)| *end == keys.len() && text.chars().nth(1).is_some())
    };
    english(word) != English::No && (contraction || !chinese.is_some_and(spelled))
}

/// 打った列の全体が、' 入りの英単語の綴りか (今の表で)
pub fn quoted_english_word(typed: &str) -> bool {
    quoted_word(Some(pinyin::table()), &english, typed)
}

/// ' を打って頭の字だけで打った語を、日本の漢字の語と中国語のどちらとみるか
#[derive(Debug, Clone, Copy, PartialEq)]
enum Order {
    /// 日本の漢字の語 (日本語の文の中)
    Kanji,
    /// 中国語の語があれば中国語 (打った列の中に、日本語として読めた所が無い)
    Alone,
    /// 設定が中国語を先に: 日本の漢字の語は 4 字からで、中国語の語が無いときだけ
    Chinese,
}

/// 見分けに使う表
pub struct Tables<'t> {
    pub kana: &'t Kana,
    pub chinese: Option<&'t Table>,
    pub korean: Option<&'t KoreanWords>,
    /// 日本の漢字の語の表 (無ければ空)
    pub kanji: kanji_initials::Table<'t>,
    /// 日本語の文の中では、日本の漢字の語を中国語より先にするか (korean_lane::kanji_first)
    pub kanji_first: bool,
    pub english: &'t dyn Fn(&str) -> English,
    /// 英語の人と地名の表の語か (縮約と所有格の左だけに使う)
    pub name: &'t dyn Fn(&str) -> bool,
}

#[derive(Debug, Clone, Copy, PartialEq)]
enum Kind {
    Kana,
    English,
    Other,
    Chinese,
    Korean,
    /// 日本の漢字の語
    Kanji,
}

impl Kind {
    /// 範囲になる種類か
    fn ranged(self) -> bool {
        matches!(self, Kind::Chinese | Kind::Korean | Kind::Kanji)
    }
}

/// ある位置までの分け方
#[derive(Clone, Copy)]
struct State<'t> {
    cost: f64,
    kind: Kind,
    /// 前の 2 字 (かなの番号)
    before: [u8; 2],
    /// 中国語の最後の語の印 (韓国語では、範囲の始まりが表に無い語か)
    word: u64,
    /// 中国語・韓国語の範囲の頭
    start: usize,
    /// 前の位置・そこでの何番目か
    from: usize,
    nth: usize,
    text: &'t str,
}

/// 1 つの位置から始まる中国語の語
struct ChineseWord<'t> {
    end: usize,
    key: u64,
    cost: f64,
    text: &'t str,
}

const AFTER_WORD: [u8; 2] = [NOTHING, FOREIGN];

/// かなになる打ち方と、そのかなの番号
fn kana_spellings() -> &'static HashMap<String, Vec<u8>> {
    static SPELLINGS: OnceLock<HashMap<String, Vec<u8>>> = OnceLock::new();
    SPELLINGS.get_or_init(|| {
        let small = "ぁぃぅぇぉゃゅょっゎ";
        let mut out: HashMap<String, Vec<u8>> = super::romaji_table::ROMAJI_TABLE.iter()
            .filter(|(keys, kana)| keys.bytes().all(|b| b.is_ascii_lowercase()) && kana.chars().all(|c| ('\u{3041}'..='\u{309F}').contains(&c) || c == 'ー'))
            // 小さいかなだけの打ち方 (xi・la) は、前のかなと組になる所だけ (下で足す)
            .filter(|(_, kana)| !(kana.chars().count() == 1 && small.contains(*kana)))
            .map(|(keys, kana)| (keys.to_string(), kana.chars().map(kana_number).collect())).collect();
        for (heads, tails) in [("te de", "i yu"), ("to do", "u"), ("hu fu vu", "a i e o yu"), ("u", "i e o"), ("tu tsu", "a i e o"),
            ("si shi ti chi zi ji i", "e"), ("ku gu", "a i e o"), ("ki gi si shi zi ji ti chi di ni hi bi pi mi ri", "ya yu yo")] {
            for (head, tail) in heads.split(' ').flat_map(|head| tails.split(' ').map(move |tail| (head, tail))) {
                let kana = match tail { "a" => 'ぁ', "i" => 'ぃ', "u" => 'ぅ', "e" => 'ぇ', "o" => 'ぉ', "ya" => 'ゃ', "yu" => 'ゅ', _ => 'ょ' };
                let Some(mut numbers) = out.get(head).cloned() else { continue };
                numbers.push(kana_number(kana));
                for small_key in ["x", "l"] {
                    out.insert(format!("{head}{small_key}{tail}"), numbers.clone());
                }
            }
        }
        out.insert("-".into(), vec![kana_number('ー')]);
        out
    })
}

/// 打った列の中の中国語・韓国語の範囲 (前から順)。typing: 打っている途中 (列の終わりの、打ちかけの音節も中国語の続きとみる)。
/// under_way: まだ変換しないなら、1 打前の画面で、同じ字がハングルで見えていた範囲の頭 (打っている間の画面は、typing の真と偽の両方の答えから作る)。
/// 表に無い韓国語の語は、次の字で英語や日本語になりうる間は出さない
pub fn ranges_after(tables: &Tables, typed: &str, pauses: &[f64], settled: bool, typing: bool, under_way: Option<&[usize]>) -> Vec<Range> {
    if typed.len() < 3 || typed.len() > MAX_KEYS || !typed.is_ascii() {
        return vec![];
    }
    // ' を除いた列と、その各字の元の位置、' のある所
    let at: Vec<usize> = typed.bytes().enumerate().filter(|(_, b)| *b != b'\'').map(|(i, _)| i).collect();
    let keys: String = typed.chars().filter(|&c| c != '\'').collect();
    let mut quoted = vec![false; at.len() + 1];
    let mut seen = 0;
    for b in typed.bytes() {
        if b == b'\'' { quoted[seen] = true } else { seen += 1 }
    }
    let settled = if settled { SETTLED } else { 0.0 };
    let seen: Option<Vec<usize>> = under_way.map(|starts| starts.iter().filter_map(|start| at.binary_search(start).ok()).collect());
    let under_way = seen.as_deref();
    let search = |order: Order| Search { tables, keys: &keys, quoted: &quoted, pauses, settled, typing, under_way, order, chinese: vec![] }.run();
    let (mut found, read) = search(if tables.kanji_first { Order::Kanji } else { Order::Chinese });
    if tables.kanji_first && !read && quoted.contains(&true) { found = search(Order::Alone).0; }
    for range in &mut found {
        (range.start, range.end) = (at[range.start], at[range.end - 1] + 1);
    }
    found
}

/// ranges_after を、1 打前の画面に韓国語が無かった形で
#[cfg(test)]
pub fn ranges(tables: &Tables, typed: &str, pauses: &[f64], settled: bool, typing: bool, under_way: bool) -> Vec<Range> {
    ranges_after(tables, typed, pauses, settled, typing, under_way.then_some(&[]))
}

struct Search<'s, 't> {
    tables: &'s Tables<'t>,
    keys: &'s str,
    quoted: &'s [bool],
    /// 字の前の、打鍵の間の点 (typo_timing::pauses)。間が分からなければ空
    pauses: &'s [f64],
    /// 頭からの中国語のほかの分け方に足す (SETTLED か 0)
    settled: f64,
    typing: bool,
    /// まだ変換しないなら (typing が偽の答えも、打っている間の画面に出る)、1 打前の画面でハングルに見えていた範囲の頭
    under_way: Option<&'s [usize]>,
    order: Order,
    /// 位置ごとの、そこから始まる中国語の語
    chinese: Vec<Vec<ChineseWord<'t>>>,
}

impl<'t> Search<'_, 't> {
    /// a と b の間 (両端を含まない) に ' があるか
    fn quote_inside(&self, a: usize, b: usize) -> bool {
        a + 1 < b && self.quoted[a + 1..b].contains(&true)
    }

    fn english(&self, a: usize, b: usize) -> English {
        match (self.tables.english)(&self.keys[a..b]) {
            // 中国語の 2 字以上の語でもある列は、文脈用の表にあるだけでは英単語とみない
            English::Rare if self.chinese_words(a, b).any(|word| word.text.chars().nth(1).is_some()) => English::No,
            english => english,
        }
    }

    /// a から b までが ' を 1 つだけまたぎ、' 入りの英単語の綴りか
    fn quoted_english(&self, a: usize, b: usize) -> bool {
        let mut inside = (a + 1..b).filter(|&m| self.quoted[m]);
        let (Some(m), None) = (inside.next(), inside.next()) else { return false };
        quoted_word(self.tables.chinese, self.tables.english, &format!("{}'{}", &self.keys[a..m], &self.keys[m..b]))
    }

    fn chinese_words(&self, a: usize, b: usize) -> impl Iterator<Item = &ChineseWord<'t>> {
        self.chinese.get(a).into_iter().flatten().filter(move |word| word.end == b)
    }

    /// 中国語・韓国語にしない範囲: 全部がローマ字として読める・英単語そのもの・中国語の 1 音節 (かなの並びに無い zh の音節は 1 つでもよい)。
    /// ' をまたぐ範囲は、' 入りの英単語だけを止める (日本の漢字の語の 2 字の列は止めない。英語の間投詞 h'm より、海面・画面 の方をよく打つ)。
    /// 日本の漢字の語は、文脈用の表の英単語でも止める
    fn barred(&self, kind: Kind, a: usize, b: usize) -> bool {
        if self.quote_inside(a, b) {
            return !(kind == Kind::Kanji && b - a == 2) && self.quoted_english(a, b);
        }
        let least = if kind == Kind::Chinese { 3 } else { 4 };
        if b - a < least || self.readable(&self.keys[a..b]) {
            return true;
        }
        let english = self.english(a, b);
        if matches!(kind, Kind::Korean | Kind::Kanji) {
            return english != English::No;
        }
        let mut words = self.chinese_words(a, b).peekable();
        english == English::Word || (!self.keys[a..].starts_with("zh") && words.peek().is_some() && words.all(|word| word.text.chars().nth(1).is_none()))
    }

    /// a から b までの語の中の最初の ' の左が頭の字 1 つ (音節の終わりにもなる字は除く) で、その前は日本語として読めるか
    fn reading_before_head(&self, a: usize, b: usize) -> bool {
        (a + 2..b).find(|&m| self.quoted[m]).is_some_and(|m| !b"aeioungr".contains(&self.keys.as_bytes()[m - 1]) && self.readable(&self.keys[a..m - 1]))
    }

    /// a から b までが、大文字と小文字の違いを見なければ英単語か
    fn english_any_case(&self, a: usize, b: usize) -> bool {
        (self.tables.english)(&self.keys[a..b].to_ascii_lowercase()) != English::No
    }

    /// a から b までが、人や土地の名前の表の語の中か (名前は英単語の表に無いので、綴りの一部がたまたま音節に組み上がる)
    fn inside_name(&self, a: usize, b: usize) -> bool {
        let keys = self.keys.to_ascii_lowercase();
        (a.saturating_sub(12)..=a).any(|from| (b..=(b + 12).min(keys.len())).any(|to| (self.tables.name)(&keys[from..to])))
    }

    fn readable(&self, keys: &str) -> bool {
        pinyin::romaji_readable(keys) && pinyin::reads_as_japanese(keys)
    }

    /// from から終わりまでが、短いローマ字と英単語の並びの打ちかけ (最後の 1 語は途中まで) として読めるか。
    /// 間を空けずに打つ英語の句は、次の語の頭まで打った所で、前の語とつながった音節に組み上がることがある (the の後ろの oth)
    fn other_under_way(&self, from: usize) -> bool {
        const LONGEST_WORD: usize = 23;
        const LONGEST_ROMAJI: usize = 3;
        let keys = self.keys[from..].to_ascii_lowercase();
        let mut reached = vec![false; keys.len() + 1];
        reached[0] = true;
        for i in 0..keys.len() {
            if !reached[i] { continue; }
            if super::auto_english::english_word_prefix(&keys[i..]) { return true; }
            for to in i + 1..keys.len().min(i + LONGEST_WORD + 1) {
                let word = &keys[i..to];
                // 2 字の略語 (hr・nf) は、つなげると何でも読めてしまうので、母音字のある語だけ
                let spoken = word.len() > 2 || word.len() == 2 && word.bytes().any(|c| b"aiueoy".contains(&c)) || word == "a";
                reached[to] |= spoken && (super::auto_english::english_table_word(word) || word.len() <= LONGEST_ROMAJI && self.readable(word));
            }
        }
        false
    }

    /// i から始まる中国語の語 (終わりごとに、ありそうな順に 6 つまで)
    fn chinese_from(&self, table: &'t Table, i: usize) -> Vec<ChineseWord<'t>> {
        const KEPT: usize = 6;
        // 打っている途中で ' も無い列は、zh_counts.tsv で足す前の回数で (日本語や英単語の途中を、足した語で中国語とみないように)
        let old = self.typing && !self.quoted.contains(&true);
        let mut found: Vec<(ChineseWord<'t>, usize)> = pinyin::spelled_words(table, self.keys, i, self.typing, old, |cut| self.quoted[cut])
            .into_iter().map(|(end, word, cost)| (ChineseWord { end, key: super::zh_pairs::word_key(word), cost, text: word }, end)).collect();
        found.sort_by(|a, b| a.1.cmp(&b.1).then(a.0.cost.total_cmp(&b.0.cost)));
        let (mut out, mut end, mut kept): (Vec<ChineseWord<'t>>, usize, usize) = (Vec::with_capacity(found.len()), 0, 0);
        for (word, to) in found {
            if to != end { (end, kept) = (to, 0); }
            kept += 1;
            if kept <= KEPT { out.push(word); }
        }
        // ' のすぐ近くは、音節の頭の字だけの打ち方 (z'gr・z'guo) も
        if (i + 1..(i + 7).min(self.keys.len())).any(|m| self.quoted[m]) {
            out.extend(pinyin::quoted_words(table, self.keys, i, self.quoted).into_iter()
                .map(|(end, word, cost)| ChineseWord { end, key: super::zh_pairs::word_key(word), cost, text: word }));
        }
        out
    }

    /// 英語の縮約・所有格の左 (don't・pc's) とみてよい語なら、足す値段。短くて日本語として読めないというだけの綴り (haz's) は見当なので、日本の漢字の語が先なら高い
    fn contracted(&self, w: &str) -> Option<f64> {
        let english = |w: &str| w.len() >= 3 && (self.tables.english)(w) != English::No;
        if english(w) || (self.tables.name)(w) || ["it", "he", "we", "is", "do", "my", "i"].contains(&w)
            || w.strip_suffix('n').is_some_and(|w| english(w) || ["is", "do"].contains(&w))
            || ((2..=5).contains(&w.len()) && !w.bytes().any(|c| b"aeiou".contains(&c))) {
            return Some(0.0);
        }
        let pinyin = self.tables.chinese.is_some_and(|table| pinyin::spelled_whole(table, w));
        ((2..=4).contains(&w.len()) && !self.readable(w) && !pinyin).then_some(if self.order == Order::Kanji { GUESSED } else { 0.0 })
    }

    /// 位置ごとの、そこまでの分け方
    fn states(&mut self) -> Vec<Vec<State<'t>>> {
        let (n, b) = (self.keys.len(), self.keys.as_bytes());
        if let Some(table) = self.tables.chinese {
            self.chinese = (0..n).map(|i| self.chinese_from(table, i)).collect();
        }
        let mut states: Vec<Vec<State<'t>>> = vec![vec![]; n + 1];
        states[0].push(State { cost: self.settled, kind: Kind::Kana, before: [NOTHING, START], word: 0, start: 0, from: 0, nth: 0, text: "" });
        let spellings = kana_spellings();
        let kana = self.tables.kana;
        for i in 0..n {
            states[i].sort_by(|a, b| a.cost.total_cmp(&b.cost));
            states[i].truncate(BEAM);
            let (now, after) = states.split_at_mut(i + 1);
            let now = &now[i];
            // 打鍵の間の点は、言語が替わるときだけ
            let pause = self.pauses.get(i).copied().unwrap_or(0.0);
            let beside = |state: &State| if state.kind == Kind::Korean && state.word == STARTED_UNLISTED { UNLISTED_BESIDE } else { 0.0 };
            let left = |state: &State| if state.kind.ranged() || state.kind == Kind::English { pause } else { 0.0 };
            let mut put = |to: usize, state: State<'t>| {
                let list = &mut after[to - i - 1];
                let ranged = state.kind.ranged();
                match list.iter_mut().find(|s| s.kind == state.kind && s.before == state.before && s.word == state.word && (!ranged || s.start == state.start)) {
                    Some(same) => if state.cost < same.cost { *same = state },
                    None => list.push(state),
                }
            };
            // ここで範囲を終えてよい分け方の、終える値段 (' のある所は、またがない読み方の値段も)
            let ends: Vec<Option<f64>> = now.iter().map(|state| {
                let ranged = state.kind.ranged();
                if ranged && self.barred(state.kind, state.start, i) {
                    return None;
                }
                let quote = match self.quoted[i] && i > 0 {
                    false => 0.0,
                    true if state.kind == Kind::Kana && b[i - 1] == b'n' && state.before[1] == kana_number('ん') => QUOTE_AFTER_N,
                    true => QUOTE,
                };
                let left_early = if state.kind == Kind::Chinese && state.start == 0 { self.settled } else { 0.0 };
                Some(state.cost + quote + left_early + if ranged { FOREIGN_ENDS } else { 0.0 })
            }).collect();
            // かなの続き
            let mut kana_edges: Vec<(usize, &[u8])> = (1..=6.min(n - i)).filter(|&len| !self.quote_inside(i, i + len))
                .filter_map(|len| spellings.get(&self.keys[i..i + len]).map(|numbers| (i + len, numbers.as_slice()))).collect();
            const SOKUON: &[u8] = &[34];
            const N: &[u8] = &[80];
            if i + 1 < n && b[i] == b[i + 1] && b[i].is_ascii_lowercase() && !b"aiueon".contains(&b[i]) {
                kana_edges.push((i + 1, SOKUON));
            }
            if b[i] == b'n' && (i + 1 == n || self.quoted[i + 1] || !b"aiueoy".contains(&b[i + 1])) {
                kana_edges.push((i + 1, N));
            }
            for (nth, state) in now.iter().enumerate() {
                let Some(cost) = ends[nth].map(|cost| cost - left(state)) else { continue };
                for &(to, numbers) in &kana_edges {
                    let (mut cost, mut before) = (cost, state.before);
                    for &number in numbers {
                        cost += kana.cost(before, number);
                        before = [before[1], number];
                    }
                    put(to, State { cost, kind: Kind::Kana, before, word: 0, start: i, from: i, nth, text: "" });
                }
                // 句読点・数字・記号は句の切れ目 (どの言語の語もまたがない)
                if !b[i].is_ascii_alphabetic() {
                    put(i + 1, State { cost, kind: Kind::Kana, before: [NOTHING, START], word: 0, start: i, from: i, nth, text: "" });
                }
            }
            // ほかの種類へは、いちばん安い分け方からだけ
            let cheapest = |cost: &dyn Fn(&State) -> f64| ends.iter().enumerate().filter_map(|(nth, end)| end.map(|end| (nth, end + cost(&now[nth]))))
                .min_by(|a, b| a.1.total_cmp(&b.1));
            let enter = |state: &State| if state.kind == Kind::Kana { kana.cost(state.before, FOREIGN) } else { AFTER_FOREIGN };
            if let Some((nth, cost)) = cheapest(&|state| if state.kind == Kind::Other { 0.0 } else { OTHER_STARTS - left(state) + beside(state) }) {
                let across = if i > 0 && self.quoted[i] && now[nth].kind == Kind::Other { OTHER_ACROSS_QUOTE } else { 0.0 };
                put(i + 1, State { cost: cost + across + OTHER, kind: Kind::Other, before: [NOTHING, NOTHING], word: 0, start: i, from: i, nth, text: "" });
            }
            if let Some((nth, cost)) = cheapest(&|state| if state.kind == Kind::English { 0.0 } else { enter(state) - pause + beside(state) }) {
                let word = |cost: f64, contracted: bool| State { cost: cost + ENGLISH, kind: Kind::English, before: AFTER_WORD, word: contracted as u64, start: i, from: i, nth, text: "" };
                for to in i + 3..=(i + 20).min(n) {
                    if self.quote_inside(i, to) {
                        if self.quoted_english(i, to) { put(to, word(cost, true)); }
                        continue;
                    }
                    match self.english(i, to) {
                        English::No => {}
                        English::Rare => put(to, word(cost + RARE_ENGLISH, false)),
                        English::Word => put(to, word(cost, false)),
                    }
                }
                // 縮約・所有格。近くにほかの ' があれば、拼音の区切りとみる
                for m in (i + 1..n.min(i + 20)).filter(|&m| self.quoted[m]) {
                    let alone = (i.max(1) - 1..=(m + 3).min(n)).all(|other| other == m || other == 0 || !self.quoted[other]);
                    let Some(guessed) = self.contracted(&self.keys[i..m]).filter(|_| alone) else { continue };
                    for tail in CONTRACTED {
                        let left = &self.keys[i..m];
                        if self.keys[m..].starts_with(tail) && (tail != "t" || left.ends_with('n')) && (tail != "m" || left.eq_ignore_ascii_case("i")) {
                            put(m + tail.len(), word(cost + guessed, true));
                        }
                    }
                }
            }
            // 大文字のすぐ後ろからは、中国語・韓国語を始めない (大文字で始まる名前の残り)
            let named = i > 0 && b[i - 1].is_ascii_uppercase();
            if let Some(words) = self.chinese.get(i).filter(|words| !words.is_empty()) {
                if let Some((nth, cost)) = cheapest(&|state| if named || state.kind == Kind::Chinese { f64::INFINITY } else { enter(state) - pause }).filter(|(_, cost)| cost.is_finite()) {
                    let cost = if i == 0 { cost - self.settled } else { cost };
                    let follows = i > 0 && b[i - 1].is_ascii_alphabetic();
                    for word in words {
                        let loose = follows && word.text.chars().nth(1).is_none() && !begins_phrases(word.text) && self.readable(&self.keys[i..word.end]);
                        let cost = cost + if loose { LOOSE_HEAD } else { 0.0 } + if self.reading_before_head(i, word.end) { READING_BEFORE_HEAD } else { 0.0 };
                        put(word.end, State { cost: cost + CHINESE + word.cost, kind: Kind::Chinese, before: AFTER_WORD, word: word.key, start: i, from: i, nth, text: word.text });
                    }
                }
                let pairs = self.tables.chinese.and_then(|table| table.pairs());
                for (nth, state) in now.iter().enumerate().filter(|(_, state)| state.kind == Kind::Chinese) {
                    for word in words {
                        let pair = pairs.map_or(0.0, |pairs| pairs.score(state.word, word.key));
                        put(word.end, State { cost: state.cost + CHINESE_GOES_ON - pair + word.cost, word: word.key, from: i, nth, text: word.text, ..*state });
                    }
                }
            }
            for (to, word, cost) in self.kanji_from(i) {
                // ' を打った日本の漢字の語へは、どの読み方からも足さずに入る (日本語の文の中の語なので、言語の替わり目ではない)
                let free = self.order != Order::Chinese && self.quote_inside(i, to);
                let entered = cheapest(&|state| if named || state.kind == Kind::Kanji { f64::INFINITY } else if free { 0.0 } else { enter(state).min(KANJI_ENTERS) - pause });
                let Some((nth, entered)) = entered.filter(|(_, cost)| cost.is_finite()) else { break };
                put(to, State { cost: entered + cost, kind: Kind::Kanji, before: AFTER_WORD, word: 0, start: i, from: i, nth, text: word.shown().next().unwrap_or(word.text) });
            }
            if let Some(korean) = self.tables.korean {
                let entered = cheapest(&|state| if named || state.kind == Kind::Korean { f64::INFINITY } else { enter(state) - pause });
                let mut key = hash([].into_iter());
                for to in i + 1..=(i + 24).min(n) {
                    if self.quoted[to - 1] && to - 1 > i { break; }
                    key = step(key, b[to - 1]);
                    if to < i + 3 { continue; }
                    let Ok(found) = korean.words.binary_search_by_key(&key, |word| word.0) else { continue };
                    let word_cost = korean.words[found].1 as f64;
                    if let Some((nth, cost)) = entered.filter(|(_, cost)| cost.is_finite()) {
                        put(to, State { cost: cost + KOREAN + word_cost, kind: Kind::Korean, before: AFTER_WORD, word: 0, start: i, from: i, nth, text: "" });
                    }
                    for (nth, state) in now.iter().enumerate().filter(|(_, state)| state.kind == Kind::Korean) {
                        put(to, State { cost: state.cost + KOREAN_GOES_ON + word_cost, from: i, nth, ..*state });
                    }
                }
                // 表に無い語。その所だけでローマ字か英単語として読める列は、韓国語とみない。韓国語のすぐ後ろへの続きは 1 音節から、範囲の始まりは 2 音節から
                let goes_on: Vec<(usize, &State)> = now.iter().enumerate().filter(|(_, state)| state.kind == Kind::Korean).collect();
                let entered = entered.filter(|(_, cost)| cost.is_finite());
                let mut unlisted = if entered.is_some() || !goes_on.is_empty() { korean.unlisted(b, i) } else { vec![] };
                unlisted.retain(|&(to, ..)| !(self.quote_inside(i, to) || self.readable(&self.keys[i..to]) || self.english_any_case(i, to)));
                if !unlisted.is_empty() {
                    // 打っている間、範囲の頭からの残り全部がローマ字と英単語の並びの打ちかけなら、始めも続けもしない
                    let other = |start: usize| self.under_way.is_some() && self.other_under_way(start);
                    let starts = entered.filter(|_| !other(i));
                    let appears = self.under_way.is_some_and(|seen| !seen.contains(&i));
                    let goes_on: Vec<_> = goes_on.iter().filter(|(_, state)| !other(state.start)).collect();
                    for (to, count, word_cost) in unlisted {
                        if let Some((nth, cost)) = starts.filter(|_| count > 1 && to - i >= UNLISTED_LEAST && !self.inside_name(i, to)) {
                            let beside = if now[nth].kind == Kind::Kana { 0.0 } else { UNLISTED_BESIDE };
                            let early = if appears && count == 2 && n - to < 3 { UNLISTED_EARLY } else { 0.0 } + if appears && to == n { UNLISTED_AT_END } else { 0.0 };
                            let cost = cost + KOREAN + word_cost + UNLISTED_STARTS + beside + early;
                            put(to, State { cost, kind: Kind::Korean, before: AFTER_WORD, word: STARTED_UNLISTED, start: i, from: i, nth, text: "" });
                        }
                        for &&(nth, state) in &goes_on {
                            put(to, State { cost: state.cost + KOREAN_GOES_ON + word_cost, from: i, nth, ..*state });
                        }
                    }
                }
                // 打っている間の、列の終わりの打ちかけの濃音 (ㅉ・ㄸ)
                if self.typing && i + 1 == n && b[i].is_ascii_uppercase() && jamo(&INITIALS, &b[i..]).is_some() {
                    for &(nth, state) in &goes_on {
                        put(n, State { cost: state.cost + KOREAN_GOES_ON + UNLISTED + UNFINISHED_HEAD, from: i, nth, ..*state });
                    }
                }
            }
        }
        states
    }

    /// i から始まる日本の漢字の語 (終わりごとに、いちばん出やすい 1 つ) と、その値段。中国語の語が先なら、' をまたぐ列に中国語の語も当たる所は中国語に任せる
    fn kanji_from(&self, i: usize) -> impl Iterator<Item = (usize, kanji_initials::Word<'t>, f64)> + '_ {
        (i + kanji_initials::LENGTHS.start()..=(i + kanji_initials::LENGTHS.end()).min(self.keys.len())).filter_map(move |to| {
            let quoted = self.quote_inside(i, to);
            let free = quoted && self.order != Order::Chinese;
            if (!free && to - i < KANJI_LEAST) || (quoted && self.order != Order::Kanji && self.chinese_words(i, to).next().is_some()) { return None; }
            let word = kanji_initials::best(self.tables.kanji, &self.keys[i..to], quoted)?;
            Some((to, word, word.cost + if free { 0.0 } else { KANJI }))
        })
    }

    /// いちばん安い分け方を、後ろからたどる。範囲と、日本語 (かな) として読めた字があったか
    fn run(&mut self) -> (Vec<Range>, bool) {
        let (n, states) = (self.keys.len(), self.states());
        let last = states[n].iter().filter(|state| !state.kind.ranged() || !self.barred(state.kind, state.start, n))
            .min_by(|a, b| {
                let end = |state: &State| state.cost + if matches!(state.kind, Kind::Chinese | Kind::Kanji) { FOREIGN_ENDS } else { 0.0 };
                end(a).total_cmp(&end(b))
            });
        let mut found: Vec<Range> = vec![];
        let mut at = n;
        let mut state = last;
        // 左の残りを日本語のままにした、中国語の範囲の頭
        let mut trimmed = None;
        let mut read = false;
        while let Some(now) = state.filter(|_| at > 0) {
            read |= now.kind == Kind::Kana && self.keys.as_bytes()[now.from].is_ascii_alphabetic();
            let japanese = now.kind == Kind::Kanji;
            let language = match now.kind { Kind::Chinese | Kind::Kanji => Some(Lane::Chinese), Kind::Korean => Some(Lane::Korean), _ => None };
            if now.kind == Kind::Chinese && found.last().is_some_and(|range| range.language == Lane::Chinese && !range.japanese && range.start == at && self.quote_inside(at, range.end))
                && !self.quoted[now.start + 1..=at].contains(&true) && self.readable(&self.keys[now.start..at]) {
                trimmed = Some(now.start);
            }
            if let Some(language) = language.filter(|_| trimmed != Some(now.start)) {
                match found.last_mut().filter(|range| range.language == language && range.start == at && !range.japanese && !japanese) {
                    Some(range) => { range.start = now.from; range.text.insert_str(0, now.text); }
                    None => found.push(Range { language, start: now.from, end: at, text: now.text.to_string(), japanese }),
                }
            }
            at = now.from;
            state = states[at].get(now.nth);
        }
        found.reverse();
        for range in found.iter_mut().filter(|range| range.language == Lane::Korean) {
            range.text = hangul::compose(&self.keys[range.start..range.end]);
        }
        (found, read)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// どのかなも同じ割合の表と、自作の小さい中国語の表
    fn with_tables(run: impl FnOnce(&Tables)) {
        with_words("", run);
    }

    fn with_words(more: &str, run: impl FnOnce(&Tables)) {
        let chinese = Table::parse(&format!("{more}zg\tzhong guo\t中国\t900\nzgr\tzhong guo ren\t中国人\t300\nnh\tni hao\t你好\t700\nz\tzhong\t中\t500\nn\tni\t你\t900\nr\tren\t人\t800\ns\tshe\t舌\t90\nt\tta\t他\t8\n"));
        let english = |word: &str| if ["don", "she", "let"].contains(&word) { English::Word } else { English::No };
        run(&Tables { kana: flat_kana(), chinese: Some(&chinese), korean: None, kanji: Default::default(), kanji_first: false, english: &english, name: &|_| false });
    }

    /// 日本の漢字の語は、頭の字 4 つから範囲になる。英単語なら英字のまま。隣の中国語の範囲とはつながない。
    /// ' を挟めば 2 字から。中国語の語も同じ所に当たるときは、日本語の文の中なら日本の漢字の語、範囲だけを打った列と、中国語を先にする設定では中国語
    #[test]
    fn a_japanese_word_is_found_by_its_initials() {
        with_words("dxnb\tda xiao nan ban\t大小难办\t900\nyk\tyou ke\t游客\t900\n", |tables| {
            let kanji = "ab\t甲乙\tこうおつ\t1.00\ncxqd\t春夏秋冬\tしゅんかしゅうとう\t1.00\ndxnb\t東西南北\tとうざいなんぼく\t1.00\nkxqd'\t開夏秋冬\tかいかしゅうとう\t1.00\nxqd'\t夏秋冬\tかしゅうとう\t1.00\nyk'\t夜空\tよぞら\t2.00\n";
            let chinese_readings = "yk'\t遠客\tえんかく\t9.00\t远客\n";
            let with = |kanji_first: bool, english: &dyn Fn(&str) -> English, typed: &str| {
                let tables = Tables { kana: tables.kana, chinese: tables.chinese, korean: None, kanji: kanji_initials::Table(kanji, chinese_readings), kanji_first, english, name: tables.name };
                ranges(&tables, typed, &[], false, false, false).into_iter().map(|range| (typed[range.start..range.end].to_string(), range.text, range.japanese)).collect::<Vec<_>>()
            };
            let one = |typed: &str, text: &str, japanese: bool| vec![(typed.to_string(), text.to_string(), japanese)];
            let none = |_: &str| English::No;
            for first in [true, false] {
                let found = |typed: &str| with(first, &none, typed);
                assert_eq!(found("funenocxqddesu"), one("cxqd", "春夏秋冬", true), "{first}");
                assert_eq!(found("funenocx'qddesu"), one("cx'qd", "春夏秋冬", true), "{first}");
                assert_eq!(with(first, &|word| if word == "cxqd" { English::Rare } else { English::No }, "funenocxqddesu"), [], "{first}");
                // 印のある並びは ' を打ったときだけ
                assert_eq!(found("funenokxqddesu"), [], "{first}");
                assert_eq!(found("funenok'xqddesu"), one("k'xqd", "開夏秋冬", true), "{first}");
                assert_eq!(found("funenozhongguocxqddesu"), [one("zhongguo", "中国", false), one("cxqd", "春夏秋冬", true)].concat(), "{first}");
                // 範囲だけを打った列は、中国語の語があれば中国語
                assert_eq!((found("dx'nb"), found("y'k")), (one("dx'nb", "大小难办", false), one("y'k", "游客", false)), "{first}");
            }
            // 日本語の文の中で、中国語の語も当たる所・3 字までの所
            let sentence = ["funenox'qddesu", "funenodx'nbdesu", "funenoy'kdesu"];
            assert_eq!(sentence.map(|typed| with(true, &none, typed)), [one("x'qd", "夏秋冬", true), one("dx'nb", "東西南北", true), one("y'k", "夜空", true)]);
            assert_eq!(sentence.map(|typed| with(false, &none, typed)), [vec![], one("dx'nb", "大小难办", false), one("y'k", "游客", false)]);
            // ' 入りの英単語の綴りでも、2 字の列は日本の漢字の語。i'm・i'd は、i で始まる行が表に無いので英語のまま
            let spelled = |word: &str| if ["y'k", "x'qd", "i'm", "i'd"].contains(&word) { English::Rare } else { English::No };
            assert_eq!(["funenoy'kdesu", "funenox'qddesu", "funenoi'mdesu", "funenoi'ddesu"].map(|typed| with(true, &spelled, typed)), [one("y'k", "夜空", true), vec![], vec![], vec![]]);
            // 中国語の語が 1 つも当たらなければ、範囲だけでも日本の漢字の語
            assert_eq!((with(true, &none, "x'qd"), with(false, &none, "x'qd")), (one("x'qd", "夏秋冬", true), vec![]));
        });
    }

    /// 語のすぐあとの助詞 1 字は、かなの並びの表に無いので、ほかの言語へ入る値段が高い。日本の漢字の語へ入る値段には上があり、そのあとの語も見分ける
    #[test]
    fn a_japanese_word_is_found_after_a_word_and_one_particle() {
        with_words("", |tables| {
            let mut costs = vec![48; BEFORES * BEFORES * NEXTS];
            for kana in 0..BEFORES { costs[(AFTER_WORD[1] as usize * BEFORES + kana) * NEXTS + FOREIGN as usize] = 255; }
            let kana = Kana { costs: costs.leak() };
            let kanji = kanji_initials::Table("cxqd\t春夏秋冬\tしゅんかしゅうとう\t1.00\ndxnb\t東西南北\tとうざいなんぼく\t6.00\n", "");
            let tables = Tables { kana: &kana, chinese: tables.chinese, korean: None, kanji, kanji_first: true, english: tables.english, name: tables.name };
            assert_eq!(found(&tables, "cxqdgadxnbdesu"), [("cxqd", "春夏秋冬".to_string()), ("dxnb", "東西南北".to_string())]);
        });
    }

    /// 日本語の読みの切れ端を英語の縮約の左とみるのは見当なので、日本の漢字の語が先なら、' のあとの字を縮約の語尾に取らない。英単語の縮約はそのまま
    #[test]
    fn a_guessed_contraction_gives_way_to_a_japanese_word() {
        with_tables(|tables| {
            let kanji = kanji_initials::Table("ns'\t夜空\tよぞら\t10.50\nys'\t夜空\tよぞら\t10.50\n", "");
            let texts = |kanji_first: bool, typed: &str| {
                let tables = Tables { kana: tables.kana, chinese: tables.chinese, korean: None, kanji, kanji_first, english: tables.english, name: tables.name };
                ranges(&tables, typed, &[], false, false, false).into_iter().map(|range| range.text).collect::<Vec<_>>()
            };
            assert_eq!((texts(true, "funehay'snimo"), texts(false, "funehay'snimo")), (vec!["夜空".to_string()], vec![]));
            assert_eq!((texts(true, "funehadon'snimo"), texts(false, "funehadon'snimo")), (vec![], vec![]));
        });
    }

    fn found<'a>(tables: &Tables, typed: &'a str) -> Vec<(&'a str, String)> {
        ranges(tables, typed, &[], false, false, false).into_iter().map(|range| (&typed[range.start..range.end], range.text)).collect()
    }

    /// 日本語の中の中国語の範囲。ローマ字として読める列は、' を打ったときだけ中国語にする
    #[test]
    fn chinese_is_found_between_japanese() {
        with_tables(|tables| {
            let one = |typed, text: &str| vec![(typed, text.to_string())];
            assert_eq!(found(tables, "funehazhongguodesu"), one("zhongguo", "中国"));
            assert_eq!(found(tables, "funehani'haodesu"), one("ni'hao", "你好"));
            assert_eq!(found(tables, "funehazhongdesu"), one("zhong", "中"));
            for typed in ["funehayozorani", "funehanihaodesu", "don't", "let's", "hon'yadesu"] {
                assert_eq!(found(tables, typed), [], "{typed}");
            }
        });
    }

    /// 自作の小さい韓国語の表 (사과・우유・아침・맛있어요)
    fn with_korean(typing: bool, under_way: bool, run: impl Fn(&dyn Fn(&str) -> Vec<(String, String)>)) {
        let korean = KoreanWords::parse("사과\t900\n우유\t800\n아침\t700\n맛있어요\t300\n");
        let english = |word: &str| if ["think", "release", "world"].contains(&word) { English::Word } else { English::No };
        let tables = Tables { kana: flat_kana(), chinese: None, korean: Some(&korean), kanji: Default::default(), kanji_first: false, english: &english, name: &|_| false };
        run(&|typed| ranges(&tables, typed, &[], false, typing, under_way).into_iter().map(|range| (typed[range.start..range.end].to_string(), range.text)).collect());
    }

    /// 2026-12-29: 表に無い語も、韓国語の語のすぐ後ろなら 1 音節から続く (濃音の大文字も)。後ろの日本語・ローマ字か英単語として読める列は巻き込まない
    #[test]
    fn an_unlisted_korean_word_goes_on_after_a_korean_word() {
        let one = |typed: &str, text: &str| vec![(typed.to_string(), text.to_string())];
        with_korean(false, false, |found| {
            assert_eq!(found("tkrhkWoa"), one("tkrhkWoa", "사과쨈"));
            assert_eq!(found("yorutotkrhkWoa"), one("tkrhkWoa", "사과쨈"));
            assert_eq!(found("yorutotkrhkWoawotaberu"), one("tkrhkWoa", "사과쨈"));
            assert_eq!(found("dndbQkdEjr"), one("dndbQkdEjr", "우유빵떡"));
            assert_eq!(found("tkrhknokawa"), one("tkrhk", "사과"));
            assert_eq!(found("tkrhkrelease"), one("tkrhk", "사과"));
            // 字母が余る列は組み上げない
            assert_eq!(found("tkrhkWW"), one("tkrhk", "사과"));
        });
        // 打っている間は、打ちかけの濃音も続きとみる (範囲が英字に戻らない)
        with_korean(true, true, |found| {
            for (typed, text) in [("tkrhk", "사과"), ("tkrhkW", "사과ㅉ"), ("tkrhkWo", "사과째"), ("tkrhkWoa", "사과쨈")] {
                assert_eq!(found(typed), one(typed, text), "{typed}");
            }
        });
    }

    /// 2026-12-29: 表に無い語からも、5 打以上の 2 音節以上なら範囲が始まる。短い列・1 音節・ローマ字か英単語として読める列・英単語の打ちかけは始めない
    #[test]
    fn a_korean_range_starts_with_an_unlisted_word() {
        let one = |typed: &str, text: &str| vec![(typed.to_string(), text.to_string())];
        with_korean(false, false, |found| {
            assert_eq!(found("ehlswkdrnr"), one("ehlswkdrnr", "된장국"));
            assert_eq!(found("yorutoehlswkdrnrwotaberu"), one("ehlswkdrnr", "된장국"));
            assert_eq!(found("ehlswkddkcla"), one("ehlswkddkcla", "된장아침"));
            for typed in ["qkqd", "Qkd", "yorunohosizora", "think", "release"] {
                assert_eq!(found(typed), [], "{typed}");
            }
        });
        // 打っている間の画面は、打ちかけを見る答え (typing) と見ない答えの両方から作るので、どちらでも同じ決まり
        for typing in [true, false] {
            with_korean(typing, true, |found| {
                assert_eq!(found("ehlswkdrn"), one("ehlswkdrn", "된장구"));
                assert_eq!(found("worl"), []);
                // 英単語の並びの打ちかけは、つながった所が音節に組み上がっても韓国語にしない
                for typed in ["theoth", "forpeo", "andpriv", "liketheoth"] {
                    assert_eq!(found(typed), [], "{typed}");
                }
            });
        }
    }

    /// 長い間は、もともと境目にできる所でだけ効き、同じくらいの 2 つの分け方を決める
    #[test]
    fn a_pause_only_favours_a_change_of_language() {
        let auto = pause::Limits::default();
        assert_eq!([400.0, 700.0, 1500.0, 1750.0, 2500.0].map(|ms| pause::point(ms, pause::LONG, auto)), [-0.25, 2.5, 2.5, 1.25, 0.0]);
        // ふだんの間が長い人では、上の線も伸びる
        assert_eq!([1000.0, 2500.0].map(|ms| pause::point(ms, 1300.0, auto)), [-0.25, 2.5]);
        with_tables(|tables| {
            let cost = |typed: &str, at: usize, point: f64| {
                let mut pauses = vec![0.0; typed.len()];
                pauses[at] = point;
                ranges(tables, typed, &pauses, false, false, false).into_iter().map(|range| (range.start, range.end)).collect::<Vec<_>>()
            };
            // 語の途中・かなの途中の間では、何も替わらない
            for at in [2, 8, 16] {
                assert_eq!(cost("funehazhongguodesu", at, 5.0), [(6, 14)], "{at}");
            }
            assert_eq!(cost("funehayozorani", 6, pause::POINT), []);
            // どちらでも切れる所では、間のある方で切れる (中国人 / 中国 + れん)
            assert_eq!(cost("funehazhongguorendesu", 17, 20.0), [(6, 17)]);
            assert_eq!(cost("funehazhongguorendesu", 14, 20.0), [(6, 14)]);
        });
    }

    /// 設定で決めた長さは、ふだんの間から決めた線より先。片方だけなら、もう片方は自動
    #[test]
    fn chosen_pause_lengths_replace_the_usual_ones() {
        let points = |usual: f64, long: Option<f64>, end: Option<f64>, times: &[f64]| times.iter().map(|&ms| pause::point(ms, usual, pause::Limits { long, end })).collect::<Vec<_>>();
        // 下限だけ: 自動の線の下の限りより短くも、ふだんの間に関わらず同じ線にもできる
        for usual in [450.0, 650.0, 1300.0] {
            assert_eq!(points(usual, Some(200.0), None, &[199.0, 200.0, 1500.0, 1750.0, 2000.0]), [-0.25, 2.5, 2.5, 1.25, 0.0], "{usual}");
        }
        assert_eq!(points(650.0, Some(1300.0), None, &[1299.0, 1300.0, 3000.0, 3500.0, 4000.0]), [-0.25, 2.5, 2.5, 1.25, 0.0]);
        // 上限だけ: ふだんの間が長い人でも伸ばさない。線が減らし始める所より上なら、そこまで下げる
        assert_eq!(points(650.0, None, Some(4000.0), &[649.0, 650.0, 3000.0, 3500.0, 4000.0]), [-0.25, 2.5, 2.5, 1.25, 0.0]);
        assert_eq!(points(1300.0, None, Some(4000.0), &[1299.0, 1300.0, 3000.0, 3500.0, 4000.0]), [-0.25, 2.5, 2.5, 1.25, 0.0]);
        assert_eq!(points(1300.0, None, Some(800.0), &[599.0, 600.0, 700.0, 800.0]), [-0.25, 2.5, 1.25, 0.0]);
        // 両方: 減らし始める所は、下限より下には来ない
        assert_eq!(points(450.0, Some(1000.0), Some(4000.0), &[999.0, 1000.0, 3000.0, 3500.0, 4000.0]), [-0.25, 2.5, 2.5, 1.25, 0.0]);
        assert_eq!(points(450.0, Some(1000.0), Some(1100.0), &[999.0, 1000.0, 1050.0, 1100.0]), [-0.25, 2.5, 1.25, 0.0]);
    }

    /// 決めた長さより少し短い間では語が続き (中国你)、少し長い間ではそこで切れる (中国 + に)。上限を過ぎた間では切れない
    #[test]
    fn a_chosen_pause_length_moves_where_a_word_ends() {
        with_tables(|tables| {
            let end = |ms: f64, long: Option<f64>, end: Option<f64>| {
                let point = |ms: f64| pause::point(ms, pause::LONG, pause::Limits { long, end });
                let pauses: Vec<f64> = (0..16).map(|at| match at { 0 => 0.0, 14 => point(ms), _ => point(100.0) }).collect();
                ranges(tables, "numanozhongguoni", &pauses, false, false, false).into_iter().map(|range| (range.start, range.end)).collect::<Vec<_>>()
            };
            let (joined, cut) = (vec![(6, 16)], vec![(6, 14)]);
            for (ms, long, limit, expected) in [
                (640.0, None, None, &joined), (660.0, None, None, &cut),
                (290.0, Some(300.0), None, &joined), (310.0, Some(300.0), None, &cut),
                (990.0, Some(1000.0), None, &joined), (1010.0, Some(1000.0), None, &cut),
                (1000.0, None, Some(1000.0), &joined), (700.0, None, Some(1000.0), &cut),
                (3000.0, None, None, &joined), (3000.0, None, Some(5000.0), &cut),
            ] {
                assert_eq!(&end(ms, long, limit), expected, "{ms} {long:?} {limit:?}");
            }
        });
    }

    /// 打っている列の全体がいちど中国語とみえたら、次の 1 音節がかなとしても読めるだけでは、かなに戻さない。日本語の後ろの範囲には効かない
    #[test]
    fn a_whole_line_of_chinese_is_not_given_up_for_one_syllable() {
        with_tables(|tables| {
            let one = |typed: &str, settled| ranges(tables, typed, &[], settled, true, true).into_iter().map(|range| (range.end, range.text)).collect::<Vec<_>>();
            assert_eq!(one("zhongguota", false), [(8, "中国".to_string())]);
            assert_eq!(one("zhongguota", true), [(10, "中国他".to_string())]);
            assert_eq!(one("zhongguotabeta", true), [(8, "中国".to_string())]);
            assert_eq!(one("funezhongguota", true), [(12, "中国".to_string())]);
        });
    }

    /// 日本語の で・へ を、中国語の範囲の頭の 的・和 に取らない。句の頭に来る 我 と、範囲の中の 的・和 はそのまま
    #[test]
    fn a_particle_does_not_become_the_first_word_of_a_range() {
        with_words("d\tde\t的\t9000\nh\the\t和\t9000\nw\two\t我\t9000\n", |tables| {
            for (typed, range, text) in [("funedezhongguotoka", "zhongguo", "中国"), ("funehezhongguotoka", "zhongguo", "中国"),
                                         ("funedewozhongguotoka", "wozhongguo", "我中国"), ("funehazhongguodezhongtoka", "zhongguodezhong", "中国的中"),
                                         ("funehazhongguohezhongtoka", "zhongguohezhong", "中国和中")] {
                assert_eq!(found(tables, typed), [(range, text.to_string())], "{typed}");
            }
        });
    }

    /// カタカナ語の元の英単語の表にだけある語は、中国語の語でもある列なら、英単語のままにする
    #[test]
    fn a_loanword_source_is_english_before_chinese() {
        use crate::engine::auto_english::set_loanwords_for_tests;
        with_words("bl\tbang le\t帮了\t900\n", |tables| {
            let tables = Tables { kana: tables.kana, chinese: tables.chinese, korean: None, kanji: Default::default(), kanji_first: false, english: &english, name: tables.name };
            for typed in ["bangle", "funehabangledesu"] {
                assert_eq!(found(&tables, typed), [("bangle", "帮了".to_string())], "{typed}");
                set_loanwords_for_tests(&["bangle"]);
                assert_eq!(found(&tables, typed), [], "{typed}");
                set_loanwords_for_tests(&[]);
            }
        });
    }

    /// ' を 1 つ挟んだ英単語 (文脈用の表の o'neil・c'mon・ma's) は、かなの中でも単独でも中国語にしない。その表にあっても中国語のままなのは、
    /// 音節をまるごと打った 2 字以上の中国語の語 (xi'an) と、1 字か、英単語でない拼音の 1 音節に 's を付けた綴り (k's・li's)。
    /// 表の語を過ぎて打ち続けた列 (ma's の次の ma'sh) は、また中国語。' の無い列は、' 入りの語が表にあっても替わらない
    #[test]
    fn a_quoted_english_word_is_not_chinese() {
        use crate::engine::auto_english::{set_context_words_for_tests, set_loanwords_for_tests};
        with_words("hn\thao nan\t好难\t900\ncm\tcao mei\t草莓\t900\nxa\txi an\t西安\t500\nls\tli shi\t历史\t900\nks\tkai shi\t开始\t900\nlsk\tli shi ke\t历史课\t300\nms\tma shang\t马上\t900\nyr\tyou re\t犹热\t300\n", |tables| {
            let tables = Tables { kana: tables.kana, chinese: tables.chinese, korean: None, kanji: Default::default(), kanji_first: false, english: &english, name: tables.name };
            let texts = |typed: &str, typing| ranges(&tables, typed, &[], false, typing, typing).into_iter().map(|range| range.text).collect::<String>();
            let typed = ["yahao'neiltoka", "funehac'mondesu", "ma's", "funehama'sdesu", "k's", "funehak'sdesu", "li's", "funehali'sdesu", "ma'sh", "ma'shang", "li'shi'ke", "xi'an", "funehaxi'andesu",
                         "li's'ke", "'zhongguo'desu", "funehalishidesu", "lishike", "xian", "funehaoclock"];
            let all = |typing| typed.map(|typed| texts(typed, typing));
            set_loanwords_for_tests(&["ma", "you"]);
            let (without, typing) = (all(false), all(true));
            assert_eq!(without[..4], ["好难", "草莓", "马上", "马上"]);
            set_context_words_for_tests(&["o'neil", "c'mon", "ma's", "k's", "li's", "xi'an", "you're"]);
            let (with, typing_with) = (all(false), all(true));
            let words = ["o'neil", "ma's", "you're", "k's", "li's", "xi'an", "you'r", "'ma's", "ma's'"].map(|word| quoted_word(tables.chinese, &english, word));
            set_loanwords_for_tests(&[]);
            let unknown = ["ma's", "you're"].map(|word| quoted_word(tables.chinese, &english, word));
            set_context_words_for_tests(&[]);
            assert_eq!([&with[..4], &typing_with[..4]].concat(), [""; 8]);
            assert_eq!(with[4..], without[4..]);
            assert_eq!(typing_with[4..], typing[4..]);
            assert_eq!(typing[8], "马上");
            assert_eq!([&with[4..8], &with[9..15]].concat(), ["开始", "开始", "历史", "历史", "马上", "历史课", "西安", "西安", "历史课", "中国"]);
            assert_eq!(words, [true, true, true, false, false, false, false, false, false]);
            assert_eq!(unknown, [false, false]);
        });
    }

    /// ' を挟んだ中国語は、' のすぐ左の頭の字からの範囲だけで、その左の日本語として読める所を語の頭や前の語に取り込まない。
    /// 両側を読めない英字のまま残さず、I'm のほかの 'm を英語の縮約とみない。左が読めない所・左にも ' がある所は、前から続く範囲のまま
    #[test]
    fn a_quote_takes_only_the_letters_beside_it() {
        let words = "cm\tcao mei\t草莓\t300\nzm\tzhen mei\t真美\t300\nnzg\tni zhong guo\t你中国\t300\n";
        with_words(words, |tables| {
            for (typed, range, text) in [("funehac'mdesu", "c'm", "草莓"), ("funeniz'mdesu", "z'm", "真美"), ("neginiz'gdesu", "z'g", "中国"),
                                         ("ni'z'gdesu", "ni'z'g", "你中国"), ("nizhong'guodesu", "nizhong'guo", "你中国"), ("ni'haoz'mdesu", "ni'haoz'm", "你好真美")] {
                assert_eq!(found(tables, typed), [(range, text.to_string())], "{typed}");
            }
            assert_eq!(found(tables, "I'mfune"), []);
        });
        with_words(&format!("{words}w\two\t我\t300000000\n"), |tables| assert_eq!(found(tables, "funehaz'mdesu"), [("z'm", "真美".to_string())]));
    }

    /// 2026-12-29: zh_counts.tsv で回数を足した語は、打っている途中の ' の無い列では範囲にしない (足す前の回数で見る)。
    /// 打ち終わった列 (Space) と ' のある列では範囲にする。もとから回数のある語は、どちらでも替わらない
    #[test]
    fn added_counts_wait_for_the_end_of_typing() {
        let chinese = Table::merged("zg\tzhong guo\t中国\t900\nxny\txin neng yuan\t新能源\t1\n", "\t\t众筹\t900\n\t\t新能源\t900\n",
                                    "zc\tzhong chou\t众筹\nxny\txin neng yuan\t新能源\nzg\tzhong guo\t中国\n");
        let tables = Tables { kana: flat_kana(), chinese: Some(&chinese), korean: None, kanji: Default::default(), kanji_first: false, english: &|_| English::No, name: &|_| false };
        let texts = |typed: &str, typing| ranges(&tables, typed, &[], false, typing, typing).into_iter().map(|range| range.text).collect::<Vec<_>>();
        for (typed, text) in [("funehazhongchoudesu", "众筹"), ("zhongchou", "众筹")] {
            assert_eq!((texts(typed, true), texts(typed, false)), (vec![], vec![text.to_string()]), "{typed}");
        }
        for (typed, text) in [("funehazhong'choudesu", "众筹"), ("funehaxin'nengyuandesu", "新能源"), ("funehazhongguodesu", "中国")] {
            assert_eq!((texts(typed, true), texts(typed, false)), (vec![text.to_string()], vec![text.to_string()]), "{typed}");
        }
        let costs = |keys: &str, old| pinyin::spelled_words(&chinese, keys, 0, false, old, |_| false).into_iter().map(|(_, word, cost)| (word, (chinese.counted() * (-cost).exp()).round())).collect::<Vec<_>>();
        assert_eq!((costs("xinnengyuan", false), costs("xinnengyuan", true)), (vec![("新能源", 900.0)], vec![("新能源", 1.0)]));
        assert_eq!((costs("zhongchou", false), costs("zhongchou", true)), (vec![("众筹", 900.0)], vec![]));
    }

    /// 日本語だけで読んだ値段は、かなの字ごと (試験の表では 3)・英単語・読めない字を足した、いちばん安い分け方
    #[test]
    fn the_japanese_cost_adds_up_the_cheapest_reading() {
        use crate::engine::auto_english::set_loanwords_for_tests;
        let cost = |typed: &str| japanese_cost(typed);
        KANA_FOR_TESTS.set(true);
        set_loanwords_for_tests(&["mossy", "crab"]);
        assert_eq!(["numano", "numanocrab", "mossycrab", "fx"].map(cost), [Some(9.0), Some(23.0), Some(25.0), Some(13.0)]);
        assert_eq!((cost(""), cost(&"a".repeat(MAX_KEYS + 1))), (None, None));
        set_loanwords_for_tests(&[]);
        KANA_FOR_TESTS.set(false);
    }

    /// ' を打った直後に英字に起こすのは、すぐ左の 1 音節だけ。英語の縮約と、ん を n' と打つ綴りでは起こさない
    #[test]
    fn a_quote_brings_back_one_syllable() {
        with_tables(|tables| {
            let start = |typed: &str| quoted_syllable(tables, typed, 0);
            assert_eq!(["ni'", "funeni'", "funehazhong'", "she'"].map(start), [Some(0), Some(4), Some(6), Some(0)]);
            assert_eq!(["don'", "i'", "ren'", "'", "ni", "ni'ha'", "zg'"].map(start), [None; 7]);
        });
        assert!(japanese_n("ren'ai") && japanese_n("hon'ya") && !japanese_n("zhen'ai") && !japanese_n("ni'hao"));
    }
}
