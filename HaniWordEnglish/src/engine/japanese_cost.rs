//! 打った列を、日本語 (かなの並びと英単語) だけで読んだときの値段 (-ln P)。つなげて打った列を英語の句として分ける前に、日本語として読むより十分に安いかを確かめるのに使う。
//!
//! Windows 版の crates/client/src/engine/embedded.rs (中国語・韓国語の範囲を見分ける部品) のうち、日本語の値段 (japanese_cost) が通る所だけを写したもの。
//! 値・かなの番号・打ち方・分け方の残し方は Windows 版と同じにしておく (写すたびに Windows 版の同じ所を見る)。
//! かなの並びの割合は kana_ngrams.bin (FineWeb-2 から数えた。文も語も入っていない)。表が無ければ None

use std::collections::HashMap;
use std::sync::OnceLock;

/// 英単語 1 つと、文脈用の表の語に足す分
const ENGLISH: f64 = 11.0;
const RARE_ENGLISH: f64 = 3.0;
/// 読めない字 1 つと、その並びの始まり
const OTHER: f64 = 5.0;
const OTHER_STARTS: f64 = 3.0;
/// かなの続きでない所から、ほかの言語の語を始める
const AFTER_FOREIGN: f64 = 1.5;
/// 1 つの位置に残す分け方の数
const BEAM: usize = 16;
/// 値段を出す列の長さの上限
const MAX_KEYS: usize = 200;

const NEXTS: usize = 85;
const BEFORES: usize = 87;
/// 字の番号: 表に無いかな・外の言語の語の入る所・句の頭・前の字が無い
const UNKNOWN: u8 = 83;
const FOREIGN: u8 = 84;
const START: u8 = 85;
const NOTHING: u8 = 86;

#[derive(Debug, Clone, Copy, PartialEq)]
enum English {
    No,
    /// 文脈用の表 (2〜4 字の並びも広く持つ) にだけある
    Rare,
    Word,
}

/// かなの並びの割合の表
struct Kana {
    costs: &'static [u8],
}

/// かなの番号 (Windows 版の tools/kana_ngrams/make_table.py と同じ並び)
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
    fn parse(bytes: &'static [u8]) -> Option<Kana> {
        let costs = bytes[bytes.iter().position(|&b| b == 0)? + 1..].strip_prefix(b"HWK1")?;
        (costs.len() == BEFORES * BEFORES * NEXTS).then_some(Kana { costs })
    }

    fn cost(&self, before: [u8; 2], next: u8) -> f64 {
        self.costs[(before[0] as usize * BEFORES + before[1] as usize) * NEXTS + next as usize] as f64 / 16.0
    }
}

/// 表。最初に引くときに開く (ffi の hw_english_init が裏で 1 回引いておく)
fn table() -> Option<&'static Kana> {
    #[cfg(test)]
    if FLAT_FOR_TESTS.get() {
        return Some(flat_kana());
    }
    static TABLE: OnceLock<Option<Kana>> = OnceLock::new();
    TABLE
        .get_or_init(|| super::auto_english::words_dir().and_then(|dir| super::next_word::map_file(&dir.join("kana_ngrams.bin"))).and_then(Kana::parse))
        .as_ref()
}

#[cfg(test)]
thread_local! {
    static FLAT_FOR_TESTS: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
}

/// どのかなも同じ割合 (1 かな 3) の表で見る
#[cfg(test)]
pub(crate) fn set_flat_kana_for_tests(on: bool) {
    FLAT_FOR_TESTS.set(on);
}

#[cfg(test)]
fn flat_kana() -> &'static Kana {
    static FLAT: OnceLock<Kana> = OnceLock::new();
    FLAT.get_or_init(|| Kana { costs: vec![48; BEFORES * BEFORES * NEXTS].leak() })
}

fn english(word: &str) -> English {
    use super::auto_english::{context_word, english_word, loanword_source};
    if english_word(word) || loanword_source(word) {
        English::Word
    } else if context_word(word) {
        English::Rare
    } else {
        English::No
    }
}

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

#[derive(Debug, Clone, Copy, PartialEq)]
enum Kind {
    Kana,
    English,
    Other,
}

/// ある位置までの分け方
#[derive(Clone, Copy)]
struct State {
    cost: f64,
    kind: Kind,
    /// 前の 2 字 (かなの番号)
    before: [u8; 2],
}

/// 打った列 (' を含まない) を、日本語だけで読んだときの、いちばん安い値段。表が無いか、長すぎる列なら None
pub fn japanese_cost(typed: &str) -> Option<f64> {
    cheapest(table()?, typed)
}

fn cheapest(kana: &Kana, keys: &str) -> Option<f64> {
    if keys.is_empty() || keys.len() > MAX_KEYS || !keys.is_ascii() {
        return None;
    }
    let (n, b) = (keys.len(), keys.as_bytes());
    let mut states: Vec<Vec<State>> = vec![vec![]; n + 1];
    states[0].push(State { cost: 0.0, kind: Kind::Kana, before: [NOTHING, START] });
    let spellings = kana_spellings();
    for i in 0..n {
        states[i].sort_by(|a, b| a.cost.total_cmp(&b.cost));
        states[i].truncate(BEAM);
        let (now, after) = states.split_at_mut(i + 1);
        let now = &now[i];
        let mut put = |to: usize, state: State| {
            let list = &mut after[to - i - 1];
            match list.iter_mut().find(|s| s.kind == state.kind && s.before == state.before) {
                Some(same) => if state.cost < same.cost { *same = state },
                None => list.push(state),
            }
        };
        // かなの続き
        let mut kana_edges: Vec<(usize, &[u8])> = (1..=6.min(n - i))
            .filter_map(|len| spellings.get(&keys[i..i + len]).map(|numbers| (i + len, numbers.as_slice()))).collect();
        const SOKUON: &[u8] = &[34];
        const N: &[u8] = &[80];
        if i + 1 < n && b[i] == b[i + 1] && b[i].is_ascii_lowercase() && !b"aiueon".contains(&b[i]) {
            kana_edges.push((i + 1, SOKUON));
        }
        if b[i] == b'n' && (i + 1 == n || !b"aiueoy".contains(&b[i + 1])) {
            kana_edges.push((i + 1, N));
        }
        for state in now {
            for &(to, numbers) in &kana_edges {
                let (mut cost, mut before) = (state.cost, state.before);
                for &number in numbers {
                    cost += kana.cost(before, number);
                    before = [before[1], number];
                }
                put(to, State { cost, kind: Kind::Kana, before });
            }
            // 句読点・数字・記号は句の切れ目
            if !b[i].is_ascii_alphabetic() {
                put(i + 1, State { cost: state.cost, kind: Kind::Kana, before: [NOTHING, START] });
            }
        }
        // ほかの種類へは、いちばん安い分け方からだけ
        let cheapest = |cost: &dyn Fn(&State) -> f64| now.iter().map(|state| state.cost + cost(state)).min_by(f64::total_cmp);
        let enter = |state: &State| if state.kind == Kind::Kana { kana.cost(state.before, FOREIGN) } else { AFTER_FOREIGN };
        if let Some(cost) = cheapest(&|state| if state.kind == Kind::Other { 0.0 } else { OTHER_STARTS }) {
            put(i + 1, State { cost: cost + OTHER, kind: Kind::Other, before: [NOTHING, NOTHING] });
        }
        if let Some(cost) = cheapest(&|state| if state.kind == Kind::English { 0.0 } else { enter(state) }) {
            for to in i + 3..=(i + 20).min(n) {
                let rare = match english(&keys[i..to]) {
                    English::No => continue,
                    English::Rare => RARE_ENGLISH,
                    English::Word => 0.0,
                };
                put(to, State { cost: cost + ENGLISH + rare, kind: Kind::English, before: [NOTHING, FOREIGN] });
            }
        }
    }
    states[n].iter().map(|state| state.cost).min_by(f64::total_cmp)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// 値段は、かなの字ごと (試験の表では 3)・英単語・読めない字を足した、いちばん安い分け方 (Windows 版の embedded.rs の同じ試験と同じ数)
    #[test]
    fn the_japanese_cost_adds_up_the_cheapest_reading() {
        use crate::engine::auto_english::set_loanwords_for_tests;
        set_flat_kana_for_tests(true);
        set_loanwords_for_tests(&["mossy", "crab"]);
        assert_eq!(["numano", "numanocrab", "mossycrab", "fx"].map(japanese_cost), [Some(9.0), Some(23.0), Some(25.0), Some(13.0)]);
        assert_eq!((japanese_cost(""), japanese_cost(&"a".repeat(MAX_KEYS + 1))), (None, None));
        set_loanwords_for_tests(&[]);
        set_flat_kana_for_tests(false);
    }

    /// 配る表 (Tables/kana_ngrams.bin) が読めて、ふつうの日本語の方が、読めない並びより安い
    #[test]
    fn the_shipped_table_is_readable() {
        let kana = Kana::parse(include_bytes!("../../../AzooKeyCore/Sources/HaniWordEnglish/Tables/kana_ngrams.bin")).unwrap();
        let cost = |typed: &str| cheapest(&kana, typed).unwrap();
        assert!(cost("watashihagenkidesu") < cost("wotuxadipyuhe"));
    }
}
