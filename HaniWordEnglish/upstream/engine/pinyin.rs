//! 2026-12-06: 中国語のレーン (中) の引きと 1 キー。拼音 (全拼。nihao)・簡拼 (音節の頭の字だけ。nh)・その混ぜ打ち (nih・nhao) で、語と文を引く。
//!
//! - 設定 input.chinese_pinyin がオンで、利用者がレーン (中) に入ったときだけ使う (自動の見分けは無い。korean_lane のレーンの切り替え)
//! - 表は IME 本体の隣の zh_essay.tsv (rime-essay の語と回数、LGPL-3.0)・zh_cedict.tsv (CC-CEDICT の語と読み、CC BY-SA 4.0)・
//!   zh_counts.tsv (zh_essay.tsv に回数の無い語の回数。FineWeb-2 から数えた、CC BY-SA 4.0)。許諾が別なので別々のまま配り、読み込むときに合わせる (Table::merged。決まりは tools/zh_pinyin/zh_tables.md)。片方だけでも動く。
//!   1 行 1 語: 音節ごとの頭の 1 字の並び<TAB>音節 (声調なし、ü は v、空白区切り)<TAB>語 (簡体)<TAB>回数 (zh_cedict.tsv には無い)。引きが使うのは語・音節・回数だけ
//! - 打った列を区切りに分け、区切りごとに、音節まるごと (全拼)・音節の頭 (zh・ch・sh か 1 字。1 字の z・c・s は zh・ch・sh にも当てる)・
//!   打った列の終わりだけは音節の打ちかけ (zho) のどれかで、語の音節に合わせる。区切りの曖昧さ (xian は xian か xi + an) は両方を引き、' で区切れる
//! - 2026-12-23: 文も引く。打った列の全部を表の語につなぎ、語の回数の割合の積が大きい順に並べる
//!   - 全拼として読める列 (音節まるごとの並び。終わりは打ちかけでもよい): 列の全部に当たる語 (回数の多い順)、無ければ文を上から数個 (語があるときの文は語の後ろに 1 つ)、
//!     そのあと頭の一部に当たる語を、1 番の候補の区切りで終わる物・ほかの切れ目で終わる物の順に、長い順で。頭の一部は、残りも全拼として読める
//!     音節の切れ目で終わる物だけ (woxiang の頭 wox では引かない。列が音節まるごとで終わるなら残りもまるごと: zaijian の頭 zaijia では引かない)
//!   - ほかの列 (簡拼・混ぜ打ち): 列の全部に当たる語と、つないだ文の上から数個を、割合の大きい順に混ぜる (隣どうしの語の表があれば、文は表の点も足し、語より少し下に見る)。そのあと頭の一部に当たる語を長い順に
//!     (残りが i・u・v で始まる、音節の途中で切れた物は、その後ろ)
//! - 2026-12-23: 漢字と英字の混ざった語 (T恤・AA制) は、英字 1 字が 1 つの区切り (表では大文字 1 字の音節)。英単語 (offer・you) も候補に並べ、
//!   大文字は打ちかけに入れて、その字のまま残る候補を先にする (candidates_and_shown)
//! - 見せる形: 打ちかけは、1 番の候補の区切りに ' (設定で空白) を入れて見せる (wo'xiang。lane_shown)。打った列には入れない
use std::cell::RefCell;
use std::collections::{HashMap, HashSet};
use std::rc::Rc;
use std::sync::OnceLock;

use super::korean_lane::{Key, Move};

/// 表の 1 語 (表の行の字を指す)
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Entry<'t> {
    pub word: &'t str,
    /// 音節 (声調なし、ü は v) を空白で区切った物
    spelling: &'t str,
    /// 音節の数
    pub length: usize,
    pub count: u64,
    /// zh_counts.tsv で足す前の回数 (足していない語は count と同じ)
    old: u64,
}

impl<'t> Entry<'t> {
    fn syllables(&self) -> impl Iterator<Item = &'t str> {
        self.spelling.split(' ')
    }

    /// 英字の混ざった語か (T恤)
    fn lettered(&self) -> bool {
        self.spelling.bytes().any(|b| b.is_ascii_uppercase())
    }
}

/// 候補: 語と、打った列の頭から何字を使ったか
#[derive(Debug, Clone, PartialEq)]
pub struct Candidate {
    pub word: String,
    pub used: usize,
}

impl AsRef<str> for Candidate {
    fn as_ref(&self) -> &str {
        &self.word
    }
}

/// 音節の頭の 1 字の並びで整列した表と、表に出てくる音節の綴り。IME 本体は使うアプリごとに表を持つので、語ごとに字を写さず、
/// 表の中身を 1 つの文字列のまま持って行の位置だけを並べる
#[derive(Debug, Default)]
pub struct Table {
    text: String,
    /// 行の頭の位置 (頭の字の並びの順。同じ並びの中は回数の多い順、同じ回数は表の順)
    rows: Vec<u32>,
    syllables: HashSet<String>,
    /// 回数の計
    total: f64,
    /// 隣どうしの語の表 (無ければ語の回数だけで並べる)
    pairs: Option<super::zh_pairs::Pairs>,
}

impl Table {
    /// 隣どうしの語の表
    pub fn pairs(&self) -> Option<&super::zh_pairs::Pairs> {
        self.pairs.as_ref()
    }

    /// zh_essay.tsv・zh_counts.tsv・zh_cedict.tsv の中身を合わせて作る (決まりは tools/zh_pinyin/zh_tables.md)。CC-CEDICT にある語は、読みを
    /// CC-CEDICT、回数を essay と counts の大きい方から取る。無い語は essay の行のまま。# の行・形の合わない行は飛ばす
    pub fn merged(essay: &str, counts: &str, cedict: &str) -> Table {
        // iPad 版の手直し (UPSTREAM.txt): 読み込む間のメモリの山を減らすため、行は元の表の位置と回数だけで持つ (できる表は同じ)
        let sources = [essay, counts, cedict];
        // CC-CEDICT の語に番号を付ける (同じ語の行は同じ番号)
        let mut words: Vec<Known> = vec![];
        let mut ids: HashMap<&str, u32> = HashMap::with_capacity(cedict.len() / 24);
        for row in cedict.lines().filter_map(parse_row) {
            let next = words.len() as u32;
            if *ids.entry(row.word).or_insert(next) == next {
                words.push(Known::default());
            }
        }
        let mut rows: Vec<Placed> = Vec::with_capacity(essay.len() / 24 + cedict.len() / 24);
        for source in [0, 1] {
            for (at, row) in placed_rows(sources[source]) {
                match ids.get(row.word) {
                    Some(&id) => words[id as usize].add(&row, source == 1),
                    None => rows.push(Placed { count: row.count, at, source: source as u8 }),
                }
            }
        }
        for (_, row) in placed_rows(cedict).filter(|(_, row)| one_letter(row.word)) {
            let id = ids[row.word] as usize;
            words[id].weights += words[id].weight(row.spelling);
        }
        rows.extend(placed_rows(cedict).map(|(at, row)| Placed { count: words[ids[row.word] as usize].count(row.spelling), at, source: 2 }));
        // 頭の字の並びの順。同じ並びの中は回数の多い順、同じ回数は表の順
        let key = |row: &Placed| key_at(sources[row.source as usize], row.at);
        rows.sort_unstable_by(|a, b| key(a).cmp(key(b)).then(b.count.cmp(&a.count)).then((a.source, a.at).cmp(&(b.source, b.at))));
        let mut table = Table { text: String::with_capacity(essay.len()), rows: Vec::with_capacity(rows.len()), ..Table::default() };
        for placed in &rows {
            let rest = &sources[placed.source as usize][placed.at as usize..];
            let Some(mut row) = parse_row(rest.lines().next().unwrap_or_default()) else { continue };
            row.count = placed.count;
            if placed.source == 2 {
                let known = &words[ids[row.word] as usize];
                row.old = (known.old < known.top).then_some(known.old);
            }
            table.push(&row);
        }
        table.text.shrink_to_fit();
        table.rows.shrink_to_fit();
        table.total = table.total.max(1.0);
        table
    }

    /// 行を足す (引けない行は足さない)
    fn push(&mut self, row: &Row) {
        let (Ok(at), true) = (u32::try_from(self.text.len()), row.fits(&mut self.syllables)) else { return };
        for field in [row.key, "\t", row.spelling, "\t", row.word, "\t"] {
            self.text.push_str(field);
        }
        push_number(&mut self.text, row.count);
        // zh_counts.tsv で足した語は、足す前の回数も
        if let Some(old) = row.old {
            self.text.push('\t');
            push_number(&mut self.text, old);
        }
        self.text.push('\n');
        self.total += row.count as f64;
        self.rows.push(at);
    }

    /// 試験: 1 つの表から作る
    #[cfg(test)]
    pub fn parse(text: &str) -> Table {
        Table::merged(text, "", "")
    }

    /// 頭の字の並びがちょうど key の行
    fn same_key(&self, key: &str) -> &[u32] {
        let start = self.rows.partition_point(|&at| key_at(&self.text, at) < key.as_bytes());
        let end = start + self.rows[start..].partition_point(|&at| key_at(&self.text, at) == key.as_bytes());
        &self.rows[start..end]
    }

    /// 頭の字の並びが head で始まる語があるか
    fn has_key_head(&self, head: &str) -> bool {
        let start = self.rows.partition_point(|&at| key_at(&self.text, at) < head.as_bytes());
        self.rows.get(start).is_some_and(|&at| key_at(&self.text, at).starts_with(head.as_bytes()))
    }

    /// 区切りの並びに当たる語 (回数の多い順)
    fn matching<'t: 'u, 'u>(&'t self, units: &'u [Unit<'u>]) -> impl Iterator<Item = Entry<'t>> + 'u {
        let key: String = units.iter().map(|unit| &unit.text()[..1]).collect();
        self.same_key(&key).iter().filter_map(move |&at| {
            // 同じ並びの行は多いので、音節が合ってから語と回数を読む
            let start = at as usize + units.len() + 1;
            let mut end = start;
            for unit in units {
                let len = self.text.as_bytes()[end..].iter().take_while(|b| b.is_ascii_alphabetic()).count();
                if !unit.matches(&self.text[end..end + len]) {
                    return None;
                }
                end += len + 1;
            }
            let (word, count, old) = word_and_counts(&self.text[end..]);
            Some(Entry { word, spelling: &self.text[start..end - 1], length: units.len(), count, old })
        })
    }

    /// 語の回数の割合の対数 (回数 0 の語は 0.5 回とみる)
    fn score(&self, entry: &Entry) -> f64 {
        self.score_of(entry.count)
    }

    fn score_of(&self, count: u64) -> f64 {
        ((count as f64 + 0.5) / self.total).ln()
    }

    /// 母音のある音節か (全拼の列の音節。母音の無い hm・ng・r は、簡拼の頭の字と見分けられない)
    fn spelled(&self, syllable: &str) -> bool {
        syllable.bytes().any(|b| b"aeiouv".contains(&b)) && self.syllables.contains(syllable)
    }

    /// 母音のある音節 (spelled) の頭が prefix か
    fn spelled_prefix(&self, prefix: &str) -> bool {
        self.syllables.iter().any(|s| s.starts_with(prefix) && self.spelled(s))
    }

    /// 表に出てくる音節の頭が prefix か (打ちかけの音節として読めるか)
    fn syllable_prefix(&self, prefix: &str) -> bool {
        self.syllables.iter().any(|s| s.starts_with(prefix))
    }

    pub fn len(&self) -> usize {
        self.rows.len()
    }

    /// 試験: 回数の計
    #[cfg(test)]
    pub(crate) fn counted(&self) -> f64 {
        self.total
    }
}

/// 行の頭の字の並び
fn key_at(text: &str, at: u32) -> &[u8] {
    let rest = &text.as_bytes()[at as usize..];
    &rest[..rest.iter().position(|&b| b == b'\t').unwrap_or(rest.len())]
}

/// Table の中の行の、3 つ目の欄から: 語・回数・zh_counts.tsv で足す前の回数 (欄が無ければ、回数と同じ)
fn word_and_counts(rest: &str) -> (&str, u64, u64) {
    let end = rest.bytes().position(|b| b == b'\t').unwrap_or(rest.len());
    let number = |mut at: usize| {
        let mut count = 0;
        while let Some(b) = rest.as_bytes().get(at).filter(|b| b.is_ascii_digit()) {
            count = count * 10 + (b - b'0') as u64;
            at += 1;
        }
        (count, at)
    };
    let (count, at) = number(end + 1);
    (&rest[..end], count, if rest.as_bytes().get(at) == Some(&b'\t') { number(at + 1).0 } else { count })
}

/// 回数を 10 進で足す (行が多いので、書式を通さない)
fn push_number(text: &mut String, count: u64) {
    let (mut digits, mut start, mut rest) = ([b'0'; 20], 19, count);
    while rest > 9 {
        digits[start] += (rest % 10) as u8;
        rest /= 10;
        start -= 1;
    }
    digits[start] += rest as u8;
    text.extend(digits[start..].iter().map(|&b| b as char));
}

/// 配る表の 1 行 (key は音節ごとの頭の 1 字の並び)
struct Row<'a> {
    key: &'a str,
    spelling: &'a str,
    word: &'a str,
    count: u64,
    /// zh_counts.tsv で足した語の、足す前の回数
    old: Option<u64>,
}

/// 並べ替える間の 1 行: 元の表 (0 = essay、1 = counts、2 = CC-CEDICT) の中の位置と、回数
struct Placed {
    count: u64,
    at: u32,
    source: u8,
}

/// 読める行と、その位置
fn placed_rows(text: &str) -> impl Iterator<Item = (u32, Row<'_>)> {
    text.split_inclusive('\n').scan(0u32, |next, line| {
        let at = *next;
        *next += line.len() as u32;
        Some((at, line))
    }).filter_map(|(at, line)| parse_row(line.lines().next().unwrap_or_default()).map(|row| (at, row)))
}

/// 行を読む。回数が無ければ 0。# の行と欄の足りない行は None
fn parse_row(line: &str) -> Option<Row<'_>> {
    let mut fields = line.split('\t');
    let row = Row { key: fields.next()?, spelling: fields.next()?, word: fields.next()?, count: fields.next().and_then(|count| count.parse().ok()).unwrap_or(0), old: None };
    (!line.starts_with('#')).then_some(row)
}

impl Row<'_> {
    /// 引ける行か (語があり、音節の頭が key のとおり)。known はこれまでの行の音節で、初めての音節は足す (英字 1 字の音節は足さない)
    fn fits(&self, known: &mut HashSet<String>) -> bool {
        let mut key = self.key.bytes();
        !self.word.is_empty() && !self.key.is_empty()
            && self.spelling.split(' ').all(|s| s.bytes().next().is_some_and(|head| key.next() == Some(head.to_ascii_lowercase())) && (known.contains(s) || is_letter(s) || (valid_syllable(s) && known.insert(s.to_string()))))
            && key.next().is_none()
    }
}

/// CC-CEDICT にある語の、essay の回数
#[derive(Default)]
struct Known<'a> {
    /// 同じ語の行のいちばん大きい回数と、合計
    top: u64,
    total: u64,
    /// zh_counts.tsv の行を除いた、いちばん大きい回数
    old: u64,
    /// 1 字の語の、essay の読みごとの回数と、CC-CEDICT の読みに分ける重みの合計
    readings: Vec<(&'a str, u64)>,
    weights: u64,
}

impl<'a> Known<'a> {
    /// added: zh_counts.tsv の行か
    fn add(&mut self, row: &Row<'a>, added: bool) {
        self.top = self.top.max(row.count);
        self.total += row.count;
        if !added {
            self.old = self.old.max(row.count);
        }
        if one_letter(row.word) {
            self.readings.push((row.spelling, row.count));
        }
    }

    fn weight(&self, spelling: &str) -> u64 {
        self.readings.iter().find(|(s, _)| *s == spelling).map_or(1, |&(_, count)| count)
    }

    /// CC-CEDICT の読み 1 つの回数。1 字の語は合計を読みに分ける (四捨五入、1 より小さくしない)
    fn count(&self, spelling: &str) -> u64 {
        if self.weights == 0 || self.total == 0 {
            return self.top;
        }
        ((2 * self.total * self.weight(spelling) + self.weights) / (2 * self.weights)).max(1)
    }
}

fn one_letter(word: &str) -> bool {
    word.chars().nth(1).is_none()
}

/// 音節の綴りとして使えるか (英小文字と v だけ、1〜6 字。頭は拼音の頭になる字)
fn valid_syllable(s: &str) -> bool {
    (1..=6).contains(&s.len()) && s.bytes().all(|b| b.is_ascii_lowercase()) && "bpmfdtnlgkhjqxrzcsywaoe".contains(&s[..1])
}

/// 英字の混ざった語 (T恤) の、英字 1 字の音節か (表では大文字 1 字)
fn is_letter(syllable: &str) -> bool {
    syllable.len() == 1 && syllable.as_bytes()[0].is_ascii_uppercase()
}

/// 2026-12-24 (作者の決め): ü の打ち方の違いをそろえた音節。lue・nue (略・虐) は表の lve・nve、jv・qv・xv・yv で始まる物は ju・qu・xu・yu と同じに読む。
/// 字数は替わらない (区切りの位置に使う)
fn same_syllable(typed: &str) -> &str {
    const SAME: [(&str, &str); 22] = [("lue", "lve"), ("nue", "nve"),
        ("jv", "ju"), ("qv", "qu"), ("xv", "xu"), ("yv", "yu"), ("jve", "jue"), ("qve", "que"), ("xve", "xue"), ("yve", "yue"),
        ("jva", "jua"), ("qva", "qua"), ("xva", "xua"), ("yva", "yua"), ("jvan", "juan"), ("qvan", "quan"), ("xvan", "xuan"), ("yvan", "yuan"),
        ("jvn", "jun"), ("qvn", "qun"), ("xvn", "xun"), ("yvn", "yun")];
    if typed.as_bytes().get(1) != Some(&b'v') && !typed.ends_with("ue") {
        return typed;
    }
    SAME.iter().find(|(from, _)| *from == typed).map_or(typed, |(_, to)| to)
}

/// 音節の頭 (zh・ch・sh か 1 字)
fn initial(syllable: &str) -> &str {
    if ["zh", "ch", "sh"].iter().any(|d| syllable.starts_with(d)) { &syllable[..2] } else { &syllable[..1] }
}

/// 区切り 1 つの読み方
#[derive(Debug, Clone, Copy, PartialEq)]
pub enum Unit<'a> {
    /// 音節まるごと (全拼)
    Full(&'a str),
    /// 音節の頭 (簡拼。zh・ch・sh か 1 字)
    Initial(&'a str),
    /// 打った列の終わりの、音節の打ちかけ (2 字以上。1 字は Initial と同じ)
    Partial(&'a str),
    /// 打ったままの英字 (大文字の並び。Aban の A)
    Typed(&'a str),
}

impl<'a> Unit<'a> {
    fn text(&self) -> &'a str {
        match self {
            Unit::Full(s) | Unit::Initial(s) | Unit::Partial(s) | Unit::Typed(s) => s,
        }
    }

    /// 語の音節に当たるか
    fn matches(&self, syllable: &str) -> bool {
        if is_letter(syllable) {
            return self.text().eq_ignore_ascii_case(syllable);
        }
        match self {
            Unit::Typed(_) => false,
            Unit::Full(s) => *s == syllable,
            Unit::Partial(p) => syllable.starts_with(p),
            Unit::Initial(i) => {
                let head = initial(syllable);
                head == *i || (i.len() == 1 && head.len() == 2 && head.starts_with(i))
            }
        }
    }

    /// 音節まるごと・打ちかけで合った (簡拼より確か)
    fn spelled(&self) -> bool {
        !matches!(self, Unit::Initial(_))
    }
}

/// 引く打った列の長さの上限。手間は長さに比例する (隣どうしの語の表も使って、200 字で 1 打 約 3 ミリ秒)。
/// 2026-12-24: 前は 64 で、超えると候補が 1 つも出なかった。いまは、超えた列は頭の方だけで候補を出す (candidates_and_shown)
const MAX_TYPED: usize = 200;
/// 自動で中国語にするかを見る (whole_words・full_sentence) 列の長さの上限
pub const MAX_JUDGED: usize = 64;
/// 1 か所から数える読み方の数の上限 (組み合わせが増えすぎないように)
const MAX_READINGS: usize = 4096;

/// 打った列の from 番から始まる 1 語の読み方: 区切りと、その終わりの位置
#[derive(Debug, Clone, PartialEq)]
struct Reading<'a> {
    units: Vec<Unit<'a>>,
    end: usize,
}

/// 打った列 (英小文字と ' だけ) の from 番から、1 語に当てうる読み方の全部 (語の頭の字の並びが表に無い物は途中でやめる)。' はそこで区切る。
/// 列の終わりの区切りには打ちかけの音節も認める。full: 音節まるごとの並びだけ (終わりの区切りは、音節の頭・打ちかけでもよい)
fn readings<'a>(table: &Table, typed: &'a str, from: usize, full: bool) -> Vec<Reading<'a>> {
    fn go<'a>(table: &Table, typed: &'a str, at: usize, full: bool, key: &mut String, now: &mut Vec<Unit<'a>>, out: &mut Vec<Reading<'a>>) {
        let at = at + typed[at..].bytes().take_while(|&b| b == b'\'').count();
        let group = typed[at..].split('\'').next().unwrap_or("");
        let last = at + group.len() == typed.len();
        let mut take = |unit: Unit<'a>| {
            if out.len() >= MAX_READINGS {
                return;
            }
            key.push_str(&unit.text()[..1]);
            if table.has_key_head(key) {
                now.push(unit);
                let end = at + unit.text().len();
                out.push(Reading { units: now.clone(), end });
                go(table, typed, end, full, key, now, out);
                now.pop();
            }
            key.pop();
        };
        // 音節まるごと (長い方から)
        for len in (1..=group.len().min(6)).rev() {
            let syllable = same_syllable(&group[..len]);
            if table.syllables.contains(syllable) && (!full || table.spelled(syllable)) {
                take(Unit::Full(syllable));
            }
        }
        // 音節の頭 (zh・ch・sh は 1 つの頭とも)。1 字で音節にもなる字 (a・e・o・r) も、音節の頭として読む (xa の a は an にも当たる)。
        // i・u・v は音節の頭にならないので、英字の混ざった語 (U盘) だけに当たる
        for len in [2, 1] {
            let head = group.get(..len).unwrap_or("");
            let is_head = if len == 2 { ["zh", "ch", "sh"].contains(&head) } else { !head.is_empty() };
            if is_head && (!full || (last && group.len() == len && !table.spelled(head))) {
                take(Unit::Initial(head));
            }
        }
        // 列の終わりの打ちかけの音節 (zho の zho)
        let group = same_syllable(group);
        if last && group.len() >= 2 && !table.syllables.contains(group) && (if full { table.spelled_prefix(group) && initial(group) != group } else { table.syllable_prefix(group) }) {
            take(Unit::Partial(group));
        }
    }
    let mut out = vec![];
    go(table, typed, from, full, &mut String::new(), &mut vec![], &mut out);
    out
}

/// 2026-12-23: 打った列の各位置から後ろが、全拼 (音節まるごとの並び。pending なら終わりは打ちかけでもよい) として読めるか。' はそこで区切る。
/// inside: 音節の並びの間に認める英単語 (頭の位置と字)
fn readable_from(table: &Table, typed: &str, pending: bool, inside: &[(usize, String)]) -> Vec<bool> {
    let mut readable = vec![false; typed.len() + 1];
    readable[typed.len()] = true;
    for at in (0..typed.len()).rev() {
        let rest = &typed[at..];
        readable[at] = if rest.starts_with('\'') {
            readable[at + 1]
        } else {
            (pending && rest.len() <= 6 && table.spelled_prefix(same_syllable(rest)))
                || (1..=rest.len().min(6)).any(|len| readable[at + len] && table.spelled(same_syllable(&rest[..len])))
                || inside.iter().any(|(from, word)| *from == at && readable[at + word.len()])
        };
    }
    readable
}

/// 2026-12-23: 打った列の途中に混ざった英単語 (woyongiphone の iphone。3 字以上で、拼音の音節に区切れない物)。列の頭から、音節まるごとか英単語で
/// 届く位置だけで探す。列の全体が 1 つの英単語 (gps) なら見ない (置き方は candidates_and_shown の決め)。
/// english は auto_english::english_in_chinese (字の形と、よく使う語か)
fn english_parts(table: &Table, keys: &str, typed: &str, english: &dyn Fn(&str) -> Option<(String, bool)>) -> Vec<(usize, String)> {
    let mut reached = vec![false; typed.len() + 1];
    reached[0] = true;
    let mut found = vec![];
    for at in 0..typed.len() {
        if !reached[at] {
            continue;
        }
        let group = typed[at..].split('\'').next().unwrap_or("");
        if group.is_empty() {
            reached[at + 1] = true;
        }
        for len in 1..=group.len().min(6) {
            reached[at + len] |= table.spelled(same_syllable(&group[..len]));
        }
        for len in (3..=group.len().min(20)).filter(|&len| len < typed.len()) {
            if let Some((word, _)) = english(&keys[at..at + len]).filter(|(word, common)| *common && word.len() == len) {
                if !readable_from(table, &typed[at..at + len], false, &[])[0] {
                    reached[at + len] = true;
                    found.push((at, word));
                }
            }
        }
    }
    found
}

/// 2026-12-23: 打った列が、全拼 (音節まるごとの並び) の打ちかけとして読めるか (zh・zhon・zhongg は読める。zhk は読めない)。英小文字だけの列
pub fn full_prefix(table: &Table, typed: &str) -> bool {
    if typed.is_empty() || !typed.bytes().all(|b| b.is_ascii_lowercase()) {
        return false;
    }
    let mut reached = vec![false; typed.len() + 1];
    reached[0] = true;
    for at in 0..typed.len() {
        if !reached[at] {
            continue;
        }
        let rest = &typed[at..];
        if rest.len() <= 6 && table.syllable_prefix(rest) {
            return true;
        }
        for len in 1..=rest.len().min(6) {
            reached[at + len] |= table.syllables.contains(&rest[..len]);
        }
    }
    reached[typed.len()]
}

/// つなぐ途中の 1 つの位置で残す数 (1 つの読み方から試す語の数も同じ)・一覧に入れる文の数 (どちらも簡拼・混ぜ打ち)
const PATHS: usize = 8;
const SENTENCES: usize = 5;
/// 全拼の、列の全部に当たる語が無いときの文の数。1 つの読みに答えが少ないので、簡拼より少なくてよい
const FULL_SENTENCES: usize = 3;
/// 2 番目からの文は、1 番の文との点の差がこれより小さい物だけ (2026-12-24、作者の決め: 遠い文が、頭の語を後ろへ押さない)
const NEAR_SENTENCES: f64 = 2.0;

/// 英字の混ざった語 (T恤。表に回数が無い) を、まるごと打った列で並べるときの回数。中国語の Web の文で、同じ列に当たるほかの語と回数を比べて決めた
/// (特许・空格・星光 より T恤・K歌・X光 が先、成为・本站 が C位・B站 より先)
const LETTERED_COUNT: u64 = 3000;

/// 文の途中の英単語 (english_parts) を並べるときの回数。混ぜ打ちの読み (百度 + 关系) より低く、linux を 里 + 奴 + 性 と読むより高い値を、
/// 英単語の混ざった文と、混ぜ打ちの 25,654 列で決めた
const ENGLISH_COUNT: u64 = 100;

/// 隣どうしの語の表を使うときに、1 つの位置に残すつなぎ方の数と、1 つの読み方で試す語の数
const PAIRED_PATHS: usize = 8;
const PAIRED_WORDS: usize = 16;
/// 簡拼・混ぜ打ちの列で、隣どうしの語の表を使う長さの上限。同じ列に当たる語が全拼よりずっと多く、残す数も試す数も倍にするので、
/// 長い列では 1 打が 8 ミリ秒を超える (200 字で 10〜20 ミリ秒)。それより長い列は、表を使わない引きのまま
const LOOSE_LONGEST: usize = 64;
/// 簡拼・混ぜ打ちの列で、つないだ文を、列の全部に当たる語より下に見る分 (点の差)。nh は 你好 のように、短い列は語を打つことの方が多い
const BEHIND_WORDS: f64 = 4.0;

/// 列の頭から、ある位置までのつなぎ方
#[derive(Clone, Copy)]
struct Path<'t> {
    score: f64,
    /// 字の並びの印 (区切りだけが違う同じ字の並びは 1 つにする)
    text: u64,
    entry: Option<Entry<'t>>,
    /// 前の位置・そこでの何番目か・使った読み方
    from: usize,
    nth: usize,
    reading: usize,
    /// 最後の語の印 (zh_pairs::word_key)
    word: u64,
}

/// 候補 1 つと、その区切りの位置 (打った列の中の、区切りの終わりの位置)
struct Found {
    word: String,
    used: usize,
    cuts: Vec<usize>,
}

impl AsRef<str> for Found {
    fn as_ref(&self) -> &str {
        &self.word
    }
}

/// 区切りの終わりの位置。打った列の中の ' をまたぐ所は、' の手前
fn cuts_of(typed: &str, from: usize, units: &[Unit]) -> Vec<usize> {
    let mut at = from;
    units.iter().map(|unit| {
        at += typed[at..].bytes().take_while(|&b| b == b'\'').count() + unit.text().len();
        at
    }).collect()
}

/// 2026-12-23: 打った列の全部 (end まで) を表の語につないだ文を、語の回数の割合の積が大きい順に keep 個まで (1 語だけの物も含む)。
/// 2 番目からは、1 番の文との点の差が near より小さい物だけ。first は 0 番からの読み方。open(位置) が偽の所では切らない。keys は typed の大文字を残した列で、大文字の並びは打ったまま 1 語とし、
/// 大文字をまたぐ語は、その字を含む物 (T恤) だけを使う。inside: その位置から 1 語とみてよい英単語 (english_parts)。
/// 2026-12-24: 隣どうしの語の表の点も足して選ぶ (在家 と 再加)。簡拼・混ぜ打ち (full が偽) の文の点からは、
/// BEHIND_WORDS を引いて返す (列の全部に当たる語・英単語の混ざった文と比べる点)
#[allow(clippy::too_many_arguments)]
fn sentences<'t>(table: &'t Table, keys: &'t str, typed: &'t str, first: &[Reading<'t>], end: usize, full: bool, keep: usize, near: f64, open: impl Fn(usize) -> bool, inside: &'t [(usize, String)]) -> Vec<(f64, usize, Found)> {
    let mut all: Vec<Vec<Reading>> = vec![vec![]; end];
    let mut paths: Vec<Vec<Path>> = vec![vec![]; end + 1];
    let pairs = table.pairs.as_ref().filter(|_| full || end <= LOOSE_LONGEST);
    // 前後の語で順が替わるので、途中では多めに残す。簡拼は字の手がかりが少ないので、組の点に重みを掛けずに足す
    let (more, times) = if full { (1, 1.0) } else { (2, 1.0 / super::zh_pairs::WEIGHT) };
    let (held, tried, most) = if pairs.is_some() { (keep.max(PAIRED_PATHS * more), PAIRED_WORDS * more, super::zh_pairs::MOST * times) } else { (keep, keep, 0.0) };
    paths[0].push(Path { score: 0.0, text: 0, entry: None, from: 0, nth: 0, reading: 0, word: 0 });
    for at in 0..end {
        if paths[at].is_empty() {
            continue;
        }
        all[at] = if at == 0 { first.to_vec() } else { readings(table, typed, at, full) };
        // 区切りの ' をまたいだ所から (readings と同じ)
        let start = at + keys[at..end].bytes().take_while(|&b| b == b'\'').count();
        let capitals = keys[start..end].bytes().take_while(|b| b.is_ascii_uppercase()).count();
        if capitals > 0 {
            all[at].push(Reading { units: vec![Unit::Typed(&keys[start..start + capitals])], end: start + capitals });
        }
        all[at].extend(inside.iter().filter(|(from, _)| *from == start).map(|(_, word)| Reading { units: vec![Unit::Typed(word)], end: start + word.len() }));
        // 同じ語で終わるつなぎ方は、組の点も同じ (引くのは 1 回)
        let same: Vec<usize> = paths[at].iter().map(|path| paths[at].iter().position(|other| other.word == path.word).unwrap_or(0)).collect();
        let mut points = vec![0.0; same.len()];
        for (number, reading) in all[at].iter().enumerate() {
            let part = &keys[at..reading.end];
            let as_typed = match reading.units[..] {
                [Unit::Typed(word)] => Some(Entry { word, spelling: "", length: 1, count: if capitals > 0 { 0 } else { ENGLISH_COUNT }, old: 0 }),
                _ => None,
            };
            if as_typed.is_none() && !open(reading.end) {
                continue;
            }
            for entry in as_typed.into_iter().chain(table.matching(&reading.units)).filter(|entry| keeps_capitals(entry.word, part)).take(tried) {
                let score = table.score(&entry);
                // 打ったままの英字の前後は見ない
                let word = if entry.spelling.is_empty() { 0 } else { super::zh_pairs::word_key(entry.word) };
                let (before, after) = paths.split_at_mut(at + 1);
                let after = &mut after[reading.end - at - 1];
                for (nth, path) in before[at].iter().enumerate() {
                    let lowest = if after.len() >= held { after[after.len() - 1].score } else { f64::NEG_INFINITY };
                    // つなぎ方は点の高い順なので、組の点をいちばん多く足しても入らなければ、残りも入らない
                    if lowest >= path.score + score + most {
                        break;
                    }
                    if same[nth] == nth {
                        points[nth] = pairs.map_or(0.0, |pairs| times * pairs.score(path.word, word));
                    }
                    let pair = points[same[nth]];
                    let score = path.score + score + pair;
                    if lowest >= score {
                        continue;
                    }
                    let text = entry.word.chars().fold(path.text, |hash, c| (hash.rotate_left(7) ^ c as u64).wrapping_mul(0x9E37_79B9_7F4A_7C15));
                    match after.iter().position(|other| other.text == text) {
                        Some(same) if after[same].score >= score => continue,
                        Some(same) => { after.remove(same); }
                        None => {}
                    }
                    let place = after.partition_point(|other| other.score >= score);
                    after.insert(place, Path { score, text, entry: Some(entry), from: at, nth, reading: number, word });
                    after.truncate(held);
                }
            }
        }
    }
    let best = paths[end].first().map_or(0.0, |path| path.score);
    paths[end].iter().take(keep).take_while(|last| best - last.score <= near).map(|last| {
        let (mut words, mut cuts, mut path) = (vec![], vec![], last);
        while let Some(entry) = path.entry {
            words.push(entry.word);
            cuts.splice(0..0, cuts_of(typed, path.from, &all[path.from][path.reading].units));
            path = &paths[path.from][path.nth];
        }
        words.reverse();
        let score = if full || pairs.is_none() || words.len() == 1 { last.score } else { last.score - BEHIND_WORDS };
        (score, words.len(), Found { word: words.concat(), used: end, cuts })
    }).collect()
}

/// 2026-12-24 (作者の決め): 音節の途中を大文字で打った列 (Zhegehao の Z) の、その大文字を小文字にした列。文をつなぐときに、音節の途中で大文字を切り離さない
/// (Z合格好)。全体が音節まるごと (と、間の英単語 inside) の並びに読める列だけで、頭と終わりが音節の切れ目にある大文字 (Aban の A) はそのまま残す
fn without_shifted_heads(table: &Table, keys: &str, typed: &str, inside: &[(usize, String)]) -> String {
    let readable = readable_from(table, typed, true, inside);
    if !readable[0] || !keys.bytes().any(|b| b.is_ascii_uppercase()) {
        return keys.to_string();
    }
    // 頭から音節の並びで届き、そこから終わりまでも読める位置
    let mut open = vec![false; typed.len() + 1];
    open[0] = true;
    open[typed.len()] = true;
    for at in 0..typed.len() {
        if !open[at] {
            continue;
        }
        let group = typed[at..].split('\'').next().unwrap_or("");
        if group.is_empty() {
            open[at + 1] = true;
        }
        for len in (1..=group.len().min(6)).filter(|&len| table.spelled(same_syllable(&group[..len]))) {
            open[at + len] |= readable[at + len];
        }
        for (_, word) in inside.iter().filter(|(from, _)| *from == at) {
            open[at + word.len()] |= readable[at + word.len()];
        }
    }
    let mut out = keys.to_string();
    let mut at = 0;
    while at < keys.len() {
        let end = at + keys.as_bytes()[at..].iter().take_while(|b| b.is_ascii_uppercase()).count();
        if end > at && !(open[at] && open[end]) && !inside.iter().any(|(from, word)| (*from..from + word.len()).contains(&at)) {
            out.replace_range(at..end, &typed[at..end]);
        }
        at = end.max(at + 1);
    }
    out
}

/// word が、打った列 keys の大文字を、その順で全部含むか (大文字が無ければ真)
fn keeps_capitals(word: &str, keys: &str) -> bool {
    let mut letters = word.chars();
    keys.chars().filter(char::is_ascii_uppercase).all(|capital| letters.any(|c| c == capital))
}

/// 読み方のうち to で終わる物に当たる語。綴りで合った語 (Unit::spelled) が先、回数の多い順、音節の少ない順 (同じなら見つけた順)
fn words_to<'t, 'r>(table: &'t Table, first: &'r [Reading<'r>], to: usize) -> Vec<(Entry<'t>, &'r Reading<'r>)> {
    let mut found: Vec<(bool, Entry, &Reading)> = first.iter().filter(|r| r.end == to)
        .flat_map(|r| table.matching(&r.units).map(move |entry| (r.units.iter().all(Unit::spelled), entry, r))).collect();
    found.sort_by(|a, b| b.0.cmp(&a.0).then(b.1.count.cmp(&a.1.count)).then(a.1.length.cmp(&b.1.length)));
    found.into_iter().map(|(_, entry, reading)| (entry, reading)).collect()
}

/// 打った列 (大文字は小文字として引き、文には字のまま残す) の全部に当たる語と文、そのあと頭の一部に当たる語 (使った字の長い順)。並べ方は頭の説明。
/// 同じ語は 1 つ (先に出た方)。limit まで
pub fn lookup(table: &Table, typed: &str, limit: usize) -> Vec<Candidate> {
    search(table, typed, limit, &|_| None).into_iter().map(|found| Candidate { word: found.word, used: found.used }).collect()
}

/// english: 列の途中の英単語の見分け (english_parts に渡す)
fn search(table: &Table, keys: &str, limit: usize, english: &dyn Fn(&str) -> Option<(String, bool)>) -> Vec<Found> {
    // 終わりの ' は、手前までの列と同じに引く
    let all = keys.len();
    let keys = keys.trim_end_matches('\'');
    let typed = &*keys.to_ascii_lowercase();
    let end = typed.len();
    if end == 0 || all > MAX_TYPED || !typed.bytes().all(|b| b.is_ascii_lowercase() || b == b'\'') {
        return vec![];
    }
    // 音節まるごとで読み切れる列は、打ちかけを作る切り方をしない (zaijian の 在家 + n)
    let mut readable = readable_from(table, typed, false, &[]);
    let closed = readable[0];
    if !closed {
        readable = readable_from(table, typed, true, &[]);
    }
    let full = readable[0] && typed.bytes().any(|b| b"aiueov".contains(&b));
    let mut first = readings(table, typed, 0, full);
    let ends_whole = |reading: &Reading| matches!(reading.units.last(), Some(Unit::Full(_)));
    // 読み切れても、列の全部に当たる語が無ければ、終わりが次の音節の打ちかけの読み (xiexien の 谢谢 + n と 歇息恩) とも点で比べる
    let either = full && closed && !first.iter().any(|reading| reading.end == end && ends_whole(reading) && table.matching(&reading.units).next().is_some());
    if either {
        readable = readable_from(table, typed, true, &[]);
    } else if full && closed {
        // 終わりを打ちかけと読む語 (zaijian の 在家呢) も同じ
        first.retain(ends_whole);
    }
    let found = |entry: Entry, reading: &Reading| Found { word: entry.word.to_string(), used: reading.end, cuts: cuts_of(typed, 0, &reading.units) };
    // 回数の無い語 (2026-12-24、作者の決め: 妳妳・裃) は、よく使う語・文・頭の一部のよく使う語より後ろ。英字の混ざった語 (T恤) は、表に回数が無いだけなので当てない
    let (whole, rare): (Vec<_>, Vec<_>) = words_to(table, &first, end).into_iter().partition(|(entry, _)| common(entry));
    let mut out: Vec<Found> = vec![];
    // 間に英単語があるとみれば読み切れる列 (woyongiphone・anzhuanglinux): その文を、終わりを打ちかけとみた文 (linu + x)、簡拼・混ぜ打ちの読み (baidugx の 百度 + 关系) と点で比べる
    let inside = if closed || (full && !whole.is_empty()) { vec![] } else { english_parts(table, keys, typed, english) };
    let syllables = if inside.is_empty() { vec![] } else { readings(table, typed, 0, true) };
    let with_english = [full, true].into_iter().filter(|_| !inside.is_empty()).map(|pending| readable_from(table, typed, pending, &inside)).find(|ends| ends[0]);
    let keys = &*without_shifted_heads(table, keys, typed, &inside);
    let mixed = with_english.as_ref().map(|ends| sentences(table, keys, typed, &syllables, end, true, FULL_SENTENCES, NEAR_SENTENCES, |to| ends[to], &inside)).unwrap_or_default();
    if full && with_english.is_some() {
        out.extend(mixed.into_iter().map(|(_, _, sentence)| sentence));
    } else if either {
        out.extend(sentences(table, keys, typed, &first, end, true, FULL_SENTENCES, NEAR_SENTENCES, |to| readable[to], &[]).into_iter().map(|(_, _, sentence)| sentence));
        out.extend(whole.into_iter().map(|(entry, reading)| found(entry, reading)));
    } else if full {
        let complete = whole.first().is_none_or(|(_, reading)| matches!(reading.units.last(), Some(Unit::Full(_))));
        // 終わりが打ちかけで、そこまでの語があるときは、文は足さない (nih の 你好 の後ろの 你 + 和 は当て推量になる)。語より点の高い文 (wozho の 沃州 と 我 + 中) は 1 つ、
        // 3 音節からはいつも (xuexiz の 学习者 と 学习 + 在)、語の後ろに足す (前には置かない。ded の 得到 と 的 + 的 のように、語が正しい)
        let long = whole.first().is_some_and(|(_, reading)| reading.units.len() >= 3) || keys.bytes().any(|b| b.is_ascii_uppercase());
        let word = whole.first().map_or(f64::NEG_INFINITY, |(entry, _)| table.score(entry));
        let (keep, near) = if whole.is_empty() { (FULL_SENTENCES, if complete { NEAR_SENTENCES } else { f64::INFINITY }) } else if complete || !long { (1, 0.0) } else { (FULL_SENTENCES, f64::INFINITY) };
        out.extend(whole.into_iter().map(|(entry, reading)| found(entry, reading)));
        out.extend(sentences(table, keys, typed, &first, end, true, keep, near, |to| readable[to], &[]).into_iter()
            .filter(|(score, ..)| complete || long || *score > word).map(|(_, _, sentence)| sentence));
    } else {
        // 打ちかけの音節 1 つ (zh) に当たる字は、簡拼の語 (最后) より先
        let mut items: Vec<(bool, f64, Found)> = whole.into_iter().map(|(entry, reading)| {
            // 英字の混ざった語をまるごと打った列 (kge の K歌): ほかの語なら 1 つの音節だけを略した珍しい打ち方なので、よく使う語の回数とみる
            let letters = entry.lettered() && entry.syllables().zip(&reading.units).all(|(syllable, unit)| is_letter(syllable) || matches!(unit, Unit::Full(_)));
            let score = if letters { table.score_of(entry.count.max(LETTERED_COUNT)) } else { table.score(&entry) };
            (matches!(reading.units[..], [Unit::Partial(_)]), score, found(entry, reading))
        }).collect();
        let mut added = 0;
        for (score, words, sentence) in sentences(table, keys, typed, &first, end, false, PATHS, f64::INFINITY, |_| true, &[]) {
            match items.iter_mut().find(|(_, _, item)| item.word == sentence.word) {
                // 表の語でもある (中国 + 人 と 中国人): 語の回数と、つないだ割合の大きい方
                Some((_, own, _)) => *own = own.max(score),
                None if words > 1 && added < SENTENCES => {
                    items.push((false, score, sentence));
                    added += 1;
                }
                None => {}
            }
        }
        items.extend(mixed.into_iter().map(|(score, _, sentence)| (false, score, sentence)));
        items.sort_by(|a, b| b.0.cmp(&a.0).then(b.1.total_cmp(&a.1)));
        out.extend(items.into_iter().map(|(_, _, item)| item));
    }
    // 頭の一部の語。英単語の混ざった文が 1 番なら、それも音節まるごとの読みだけ
    let (by_syllable, readable, first) = match with_english.filter(|_| out.first().is_some_and(|item| item.word.bytes().any(|b| b.is_ascii_alphabetic()))) {
        Some(ends) => (true, ends, &syllables),
        None => (full, readable, &first),
    };
    // 全拼は 1 番の候補の区切りと違う所で切れた物、ほかの列は残りが i・u・v で始まる (音節の途中で切れた) 物が後ろ
    let cuts = out.first().map(|item| item.cuts.clone()).unwrap_or_default();
    let (heads, others): (Vec<usize>, Vec<usize>) = (1..end).rev().filter(|&to| !by_syllable || readable[to])
        .partition(|&to| if by_syllable { cuts.contains(&to) } else { !b"iuv".contains(&typed.as_bytes()[to]) });
    let mut last: Vec<Found> = rare.into_iter().map(|(entry, reading)| found(entry, reading)).collect();
    for to in heads.into_iter().chain(others) {
        if out.len() >= limit.saturating_mul(2) {
            break;
        }
        let (words, rare): (Vec<_>, Vec<_>) = words_to(table, first, to).into_iter().partition(|(entry, _)| common(entry));
        out.extend(words.into_iter().map(|(entry, reading)| found(entry, reading)));
        last.extend(rare.into_iter().map(|(entry, reading)| found(entry, reading)));
    }
    out.extend(last);
    let mut seen: HashSet<String> = HashSet::new();
    out.retain(|item| seen.insert(item.word.clone()));
    out.truncate(limit);
    for item in out.iter_mut().filter(|item| item.used == end) {
        item.used = all;
    }
    out
}

/// よく使う語 (回数が 2 以上) か、英字の混ざった語か
fn common(entry: &Entry) -> bool {
    entry.count > 1 || entry.lettered()
}

/// 2026-12-23: 打った列の全部に当たる表の語だけ (文と、英字の混ざった語は入れない)。並びは words_to
fn whole_words(table: &Table, typed: &str, limit: usize) -> Vec<Candidate> {
    if typed.len() > MAX_JUDGED || !typed.bytes().all(|b| b.is_ascii_lowercase() || b == b'\'') {
        return vec![];
    }
    table_words(table, typed, |entry| !entry.lettered()).into_iter().take(limit).map(|word| Candidate { word, used: typed.len() }).collect()
}

/// 打った列の全部に当たる表の語のうち、keep が真の物 (並びは words_to、同じ語は 1 つ)
fn table_words(table: &Table, typed: &str, keep: impl Fn(&Entry) -> bool) -> Vec<String> {
    let first = readings(table, typed, 0, false);
    let mut seen: HashSet<&str> = HashSet::new();
    words_to(table, &first, typed.len()).into_iter().map(|(entry, _)| entry).filter(|entry| keep(entry) && seen.insert(entry.word)).map(|entry| entry.word.to_string()).collect()
}

/// 2026-12-23: 打った列を、区切りに separator (' か空白) を入れて見せる形 (wo'xiang)。区切りは 1 番の候補の読み、その後ろの残りは長い音節から。
/// 利用者が打った ' はそのままで、重ねては入れない。候補の無い列は打ったまま
fn split_shown(table: &Table, keys: &str, first: Option<&Found>, separator: char) -> String {
    let Some(first) = first else { return keys.to_string() };
    let typed = &*keys.to_ascii_lowercase();
    let mut cuts = first.cuts.clone();
    let mut at = first.used;
    while at < typed.len() {
        let group = typed[at..].split('\'').next().unwrap_or("");
        let last = at + group.len() == typed.len();
        let len = (1..=group.len().min(6)).rev().find(|&len| table.syllables.contains(same_syllable(&group[..len])))
            .or_else(|| (last && !group.is_empty() && table.syllable_prefix(same_syllable(group))).then_some(group.len()))
            .unwrap_or_else(|| if group.is_empty() { 1 } else { initial(group).len() });
        at += len;
        cuts.push(at);
    }
    let bytes = typed.as_bytes();
    let mut out = String::with_capacity(typed.len() + cuts.len());
    for (i, c) in keys.char_indices() {
        if i > 0 && c != '\'' && bytes[i - 1] != b'\'' && cuts.contains(&i) {
            out.push(separator);
        }
        out.push(c);
    }
    out
}

/// 2026-12-06 (自動の見分け: 母音のある並びは日本語のローマ字か英語、母音の無い並びは中国語の簡拼): 並び全体に母音
/// (a・i・u・e・o) が無い 2 字以上の英小文字 (n だけの並びは ん なので除く) で、列の全部に当たる語があれば、その候補 (全部に当たる語だけ)。
/// 呼ぶ側は、中国語がオンで、別の入力の道を使っていないときだけ呼ぶ。大文字を含む並び (はっきり英字と示した物) は呼ぶ側で除く
pub fn auto_candidates(table: &Table, typed: &str, limit: usize) -> Vec<Candidate> {
    if typed.len() < 2 || !vowelless(typed) || typed.bytes().all(|b| b == b'n') {
        return vec![];
    }
    whole_words(table, typed, limit)
}

/// 2026-12-10 (作者の決め、まとめ役 00:16): 日本語のローマ字として読み切れる綴りか。全拼の自動の見分けは、これが偽の列 (ng・zh・iang などを含む列) だけに当てる。
/// 読み切れる = 左から、IME 本体のローマ字の表 (romaji_table::ROMAJI_TABLE の、英小文字でかなになる鍵) の綴り・ん (n の次が母音・y でない、終わり)・
/// 促音 (同じ子音の重なり) に区切り切れる。' を含む列は読み切れないとみる (自動にはしない。auto_full_candidates)。
/// (2026-12-10 点検: 前は手で並べた音節の組で、表にある qi・xka・twi・zj を読めないとみ、表に無い yi を読めるとみていた)
pub fn romaji_readable(typed: &str) -> bool {
    reads_as_kana(typed, |_, _, _| true)
}

/// 2026-12-23 (作者の決め): romaji_readable と同じで、小さいかなだけの綴り (xi・la) は、前のかなと組になるときだけ読めるとみる (texi は てぃ、
/// xiexie は ぃえぃえ なので読めない)。4 字以上の列だけで、短い列は romaji_readable と同じ。wu・su・cu と打った う・す・く のあとの ぁ・ぃ は組にしない
/// (うぃ は wi・uli、くぃ は kuli・qi と打つ。wuli・cuxiao は拼音)。ou のあとの ぁ も組にしない (houlai。おうぃ は はろうぃん がある)
pub(super) fn reads_as_japanese(typed: &str) -> bool {
    reads_as_kana(typed, |at, before, small| {
        let after = |spellings: &[&str]| spellings.iter().any(|spelling| typed[..at].ends_with(spelling));
        let pinyin = ("ぁぃ".contains(small) && "うすく".contains(before) && after(&["wu", "su", "cu"])) || (small == 'ぁ' && before == 'う' && after(&["ou"]));
        typed.len() < 4 || (!pinyin && small_kana_joins(before, small))
    })
}

/// 小さいかな small が、前のかな before と組になるか。日本語の表記で使う組 (てぃ・ふぁ・きゃ・うぃ・くゎ) と、同じ母音の伸ばし (なぁ・ねぇ)
fn small_kana_joins(before: char, small: char) -> bool {
    const ROWS: [&str; 5] = ["あかさたなはまやらわがざだばぱぁゃ", "いきしちにひみりぎじぢびぴぃ", "うくすつぬふむゆるぐずづぶぷゔぅゅ", "えけせてねへめれげぜでべぺぇ", "おこそとのほもよろごぞどぼぽをぉょ"];
    let small_vowel = "ぁぃぅぇぉ".chars().position(|c| c == small);
    small_vowel.is_some_and(|row| ROWS[row].contains(before)) || match small {
        'ぁ' | 'ぃ' | 'ぇ' | 'ぉ' if "うくぐすずつふゔ".contains(before) => true,
        'ぃ' => "てで".contains(before),
        'ぅ' => "とど".contains(before),
        'ぇ' => "いきぎしじちぢにひびぴみり".contains(before),
        'ゃ' | 'ゅ' | 'ょ' => "きぎしじちぢにひびぴみりてでふゔ".contains(before),
        'ゎ' => "くぐ".contains(before),
        // 小さい っ・ヵ・ヶ は、どのかなのあとにも付く
        'っ' | 'ゕ' | 'ゖ' => before != '\0',
        _ => false,
    }
}

/// かなに読み切れるか。小さいかなだけの綴りは、その位置・前のかな (頭なら '\0'、促音は っ) と並べて small_ok が真のときだけ読む
fn reads_as_kana(typed: &str, small_ok: impl Fn(usize, char, char) -> bool) -> bool {
    static SYLLABLES: OnceLock<HashMap<&'static str, &'static str>> = OnceLock::new();
    let syllables = SYLLABLES.get_or_init(|| {
        // かなになる鍵だけ (矢印の zh → ← などは音節でない。入れると zhongguo を zh|o|n|g|gu|o と読み切ってしまう)
        super::romaji_table::ROMAJI_TABLE.iter()
            .filter(|(key, kana)| key.bytes().all(|b| b.is_ascii_lowercase()) && kana.chars().all(|c| ('\u{3041}'..='\u{309F}').contains(&c) || c == 'ー'))
            .map(|(key, kana)| (*key, *kana)).collect()
    });
    let b = typed.as_bytes();
    if b.is_empty() || !b.iter().all(|c| c.is_ascii_lowercase()) {
        return false;
    }
    // その位置まで読めたときの、終わりのかな (読み方が 2 つ以上あれば全部)
    let mut ends: Vec<Vec<char>> = vec![vec![]; b.len() + 1];
    ends[0].push('\0');
    for i in 0..b.len() {
        let before = std::mem::take(&mut ends[i]);
        if before.is_empty() {
            continue;
        }
        if i + 1 < b.len() && b[i] == b[i + 1] && !b"aiueon".contains(&b[i]) {
            ends[i + 1].push('っ'); // 促音 (kk)
        }
        if b[i] == b'n' && (i + 1 == b.len() || !b"aiueoy".contains(&b[i + 1])) {
            ends[i + 1].push('ん'); // ん (次が子音・終わり)
        }
        for n in 1..=4 {
            let Some(kana) = typed.get(i..i + n).and_then(|key| syllables.get(key)) else { continue };
            let mut chars = kana.chars();
            let (first, only) = (chars.next().unwrap_or('\0'), chars.next().is_none());
            if !(only && "ぁぃぅぇぉゃゅょゎっゕゖ".contains(first)) || before.iter().any(|&c| small_ok(i, c, first)) {
                ends[i + n].extend(kana.chars().last());
            }
        }
    }
    !ends[b.len()].is_empty()
}

/// 2026-12-10 (作者の決め): 全拼の自動の見分け。列の全部を音節まるごとに区切れて (' を含む列は当てない)、その並びの語が表にあり、
/// しかも日本語のローマ字として読み切れない列 (reads_as_japanese が偽) のときだけ、その語 (回数の多い順、同じなら音節の少ない順)。
/// nihao・mini のようにローマ字としても読める綴りは自動では当てない (手のレーン (中) で打つ)
pub fn auto_full_candidates(table: &Table, typed: &str, limit: usize) -> Vec<Candidate> {
    // 2026-12-10 (点検): ' を含む列は自動にしない (ren'ai の n' のように日本語のローマ字でも区切りに使う。拼音の区切りは手のレーンで)
    if typed.len() < 2 || reads_as_japanese(typed) {
        return vec![];
    }
    full_candidates(table, typed, limit)
}

/// 列の全部を音節まるごとに区切れて (英小文字だけの列)、その並びの語が表にあれば、その語 (回数の多い順、同じなら音節の少ない順)
fn full_candidates(table: &Table, typed: &str, limit: usize) -> Vec<Candidate> {
    if typed.is_empty() || !typed.bytes().all(|b| b.is_ascii_lowercase()) {
        return vec![];
    }
    let mut found: Vec<Entry> = vec![];
    for reading in readings(table, typed, 0, false) {
        if reading.end == typed.len() && reading.units.iter().all(|unit| matches!(unit, Unit::Full(_))) {
            found.extend(table.matching(&reading.units).filter(|entry| !entry.lettered()));
        }
    }
    found.sort_by(|a, b| b.count.cmp(&a.count).then(a.length.cmp(&b.length)));
    let mut seen: HashSet<&str> = HashSet::new();
    let mut out = vec![];
    for entry in found {
        if seen.insert(entry.word) {
            out.push(Candidate { word: entry.word.to_string(), used: typed.len() });
            if out.len() >= limit {
                break;
            }
        }
    }
    out
}

/// 2026-12-24 (作者の決め): 変換キーで中国語として読む候補 (打った列の全部に当たる物だけ、limit まで) と、1 番の語の回数の割合 (文なら 0)。
/// japanese (日本語のローマ字としても読める列) なら全拼の語だけ。ほかの列は語 (簡拼・混ぜ打ちも) と、音節まるごとで読み切れる列なら文も。
/// 大文字のある列 (はっきり英字と示した物) は読まない
pub fn offered(typed: &str, japanese: bool, limit: usize) -> (Vec<String>, f64) {
    let table = table();
    if typed.is_empty() || typed.len() > MAX_JUDGED || !typed.bytes().all(|b| b.is_ascii_lowercase() || b == b'\'') {
        return (vec![], 0.0);
    }
    let first = readings(table, typed, 0, japanese);
    let whole = words_to(table, &first, typed.trim_end_matches('\'').len());
    let whole: Vec<&Entry> = whole.iter().filter(|(_, reading)| !japanese || reading.units.iter().all(|unit| matches!(unit, Unit::Full(_)))).map(|(entry, _)| entry).collect();
    let share = whole.first().map_or(0.0, |entry| entry.count as f64 / table.total);
    let sentence = !japanese && full_sentence_shape(table, typed);
    let mut words: Vec<String> = if japanese || (whole.is_empty() && !sentence) {
        whole.iter().map(|entry| entry.word.to_string()).collect()
    } else {
        // 並びはレーンの候補のまま (英字の候補と、語でも読み切れる文でもない当て推量の文は外す)
        lane_candidates(typed, false).iter().filter(|item| item.used == typed.len() && !item.word.is_ascii()
            && (sentence || whole.iter().any(|entry| entry.word == item.word))).map(|item| item.word.clone()).collect()
    };
    let mut seen: HashSet<String> = HashSet::new();
    words.retain(|word| seen.insert(word.clone()));
    words.truncate(limit);
    (words, share)
}

/// 音節まるごとの並び (' は区切り) として読み切れる列か (母音のある列だけ)
fn full_sentence_shape(table: &Table, typed: &str) -> bool {
    !vowelless(typed) && readable_from(table, typed, false, &[])[0]
}

/// 2026-12-24: from から始まり、音節まるごとで打った語の全部: 終わりの位置・語・割合の対数の符号を替えた値。
/// must_cut(位置) が真の所 (' の所) をまたぐ語は、そこが音節の切れ目の物だけ。typing: 列の終わりの、打ちかけの音節で終わる語も。
/// old: zh_counts.tsv で足す前の回数で引く
pub fn spelled_words<'t>(table: &'t Table, keys: &str, from: usize, typing: bool, old: bool, must_cut: impl Fn(usize) -> bool) -> Vec<(usize, &'t str, f64)> {
    let mut out = vec![];
    for reading in readings(table, keys, from, true) {
        if !typing && !reading.units.iter().all(|unit| matches!(unit, Unit::Full(_))) {
            continue;
        }
        let mut cuts = 0u64;
        let mut at = 0;
        for unit in &reading.units {
            at += unit.text().len();
            cuts |= 1u64.checked_shl(at as u32).unwrap_or(0);
        }
        if (from + 1..reading.end).any(|m| must_cut(m) && cuts >> (m - from) & 1 == 0) {
            continue;
        }
        // 回数の多い順なので、数えた語 (1 回以上) の頭だけを見る
        out.extend(table.matching(&reading.units).take_while(|entry| entry.count > 0).filter(|entry| !entry.lettered())
            .map(|entry| (entry.word, if old { entry.old } else { entry.count })).filter(|&(_, count)| count > 0).take(SPELLED_WORDS)
            .map(|(word, count)| (reading.end, word, -(count as f64 / table.total).ln())));
    }
    out
}

/// 1 つの読み方で拾う語の数 (spelled_words)
const SPELLED_WORDS: usize = 6;

/// 2026-12-24: ' をまたぎ、音節の頭の字だけの打ち方が混ざった 2〜5 音節の語 (z'gr・z'guo)。返す形は spelled_words と同じ
pub fn quoted_words<'t>(table: &'t Table, keys: &str, from: usize, quoted: &[bool]) -> Vec<(usize, &'t str, f64)> {
    let mut out = vec![];
    let mut open: Vec<(usize, Vec<Unit>)> = vec![(from, vec![])];
    while let Some((at, units)) = open.pop() {
        if units.len() >= 2 && quoted[from + 1..at].contains(&true) && units.iter().any(|unit| matches!(unit, Unit::Initial(_))) {
            out.extend(table.matching(&units).take_while(|entry| entry.count > 0).filter(|entry| !entry.lettered()).take(3)
                .map(|entry| (at, entry.word, -(entry.count as f64 / table.total).ln())));
        }
        if units.len() == 5 {
            continue;
        }
        for len in 1..=6.min(keys.len() - at) {
            if quoted[at + 1..at + len].contains(&true) {
                break;
            }
            let part = &keys[at..at + len];
            let unit = if table.spelled(part) {
                Unit::Full(part)
            } else if ["zh", "ch", "sh"].contains(&part) || (len == 1 && part.bytes().all(|b| b.is_ascii_lowercase() && !b"aeiouv".contains(&b))) {
                Unit::Initial(part)
            } else {
                continue;
            };
            let mut units = units.clone();
            units.push(unit);
            open.push((at + len, units));
        }
    }
    out
}

/// 2026-12-24: 列の全部が、音節まるごとで打った語か (数えた語だけ)
pub fn spelled_whole(table: &Table, keys: &str) -> bool {
    spelled_words(table, keys, 0, false, false, |_| false).iter().any(|(end, _, _)| *end == keys.len())
}

/// 2026-12-23 (作者の決め): 別の入力の道を使っている間に Space で中国語にする列か。4 字以上の英小文字で、列の全部が全拼の語に当たるときだけ
/// (簡拼は使わない。2〜3 字は日本語の打ちかけと重なりやすい)
pub fn full_word(table: &Table, typed: &str) -> bool {
    typed.len() >= 4 && !full_candidates(table, typed, 1).is_empty()
}

/// 2026-12-23: 同じ所で、文 (woxiangqu) として中国語にする列か。4 字以上の英小文字で、音節まるごとの並びとして読み切れ、日本語のローマ字としては読み切れないときだけ
/// (文は表のどの語にも当たらなくてよいので、語より狭くする)。英単語の表の語は、呼ぶ側で除く
pub fn full_sentence(table: &Table, typed: &str) -> bool {
    typed.len() >= 4 && typed.len() <= MAX_JUDGED && typed.bytes().all(|b| b.is_ascii_lowercase()) && readable_from(table, typed, false, &[])[0] && !romaji_readable(typed)
}

/// 2026-12-29: 打った列を ' で切った 1 つ 1 つ (' が無ければ列の全部) が、どれも音節まるごとの並びとして読めるか
fn chunks_readable(table: &Table, typed: &str) -> bool {
    typed.split('\'').all(|chunk| full_sentence_shape(table, chunk))
}

/// 2026-12-29: 音節 1 つずつを ' で区切って打った列か (ni'hao'ma)。拼音の区切り方なので、ローマ字としても読める綴りでも中国語とみる
fn split_by_syllable(table: &Table, typed: &str) -> bool {
    typed.contains('\'') && typed.split('\'').all(|chunk| spoken_syllable(table, chunk))
}

/// 2026-12-29: 別の入力の道を使っている間に、Space で中国語にする列か。' を含まない列は full_word か full_sentence (文は、英単語の表の語 (english) を除く)。
/// ' を打っていれば、' で切った全部が音節として読めて、' を除いた列が同じ条件に当たるか、音節 1 つずつを区切った列
pub fn turns_chinese(table: &Table, typed: &str, english: impl Fn(&str) -> bool) -> bool {
    let joined = typed.replace('\'', "");
    if joined.len() != typed.len() && !chunks_readable(table, typed) {
        return false;
    }
    full_word(table, &joined) || (full_sentence(table, &joined) && !english(&joined)) || (joined.len() >= 4 && split_by_syllable(table, typed))
}

/// 2026-12-29: 打っている間から中国語にする列の、音節 1 つあたりの値段 (語の回数の割合の対数の符号を替えた値) の上限。
/// 中国語の文はほとんどがこれより安く、日本語の打ち方がたまたま全拼として読める列は、めったに無い語の並びになって高い
const SHOWN_COST: f64 = 5.5;

/// 語の回数で一番安い切り方の、音節 1 つあたりの値段。音節まるごとの並びとして読めなければ None。' の所は音節の切れ目
fn cost_per_syllable(table: &Table, typed: &str) -> Option<f64> {
    let keys = typed.replace('\'', "");
    let mut cuts = vec![false; keys.len() + 1];
    let mut at = 0;
    for c in typed.chars() {
        if c == '\'' { cuts[at] = true } else { at += 1 }
    }
    let mut costs = vec![f64::INFINITY; keys.len() + 1];
    costs[0] = 0.0;
    for from in 0..keys.len() {
        if costs[from].is_finite() {
            for (end, _, cost) in spelled_words(table, &keys, from, false, !typed.contains('\''), |m| cuts[m]) {
                costs[end] = costs[end].min(costs[from] + cost);
            }
        }
    }
    Some(costs[keys.len()]).filter(|cost| cost.is_finite()).map(|cost| cost / syllable_count(table, &keys).max(1) as f64)
}

/// 音節まるごとの並びとして読んだときの、いちばん少ない音節の数 (読めなければ 0)
fn syllable_count(table: &Table, keys: &str) -> usize {
    let mut counts = vec![0usize; keys.len() + 1];
    for from in 0..keys.len() {
        if from > 0 && counts[from] == 0 {
            continue;
        }
        for end in from + 1..=keys.len().min(from + 6) {
            if table.spelled(same_syllable(&keys[from..end])) && (counts[end] == 0 || counts[from] + 1 < counts[end]) {
                counts[end] = counts[from] + 1;
            }
        }
    }
    counts[keys.len()]
}

/// ローマ字として読み切れるか。終わりの 1〜3 字は、かなになる綴りの頭なら、打ちかけとして読めるとみる (kang は かんが の途中)
fn reads_as_japanese_so_far(typed: &str) -> bool {
    reads_as_japanese(typed)
        || (1..=3).any(|n| n < typed.len() && reads_as_japanese(&typed[..typed.len() - n]) && super::hangul::romaji_key_prefix(&typed[typed.len() - n..]))
}

/// 2026-12-29: 別の入力の道を使っている間に、Space を待たずに中国語を見せる列か (shown: いま見せているか)。
/// Space で中国語にする列 (turns_chinese) のうち、語の並びとして安い (SHOWN_COST) 列で、' を打っているか、日本語の打ちかけとしても読めないか、
/// 日本語としては読み切れない 3 音節以上のとき。いちど見せたら、全拼の続き (打ちかけの音節も) として読める間は残す (1 打だけ日本語と行き来しない)
pub fn shown_while_typing(table: &Table, typed: &str, shown: bool, english: impl Fn(&str) -> bool) -> bool {
    if typed.is_empty() || typed.len() > MAX_JUDGED || !typed.bytes().all(|b| b.is_ascii_lowercase() || b == b'\'') {
        return false;
    }
    let split = typed.contains('\'');
    if !split && english(typed) {
        return false;
    }
    if shown && readable_from(table, typed, true, &[])[0] {
        return true;
    }
    if !split && reads_as_japanese(typed) {
        return false;
    }
    turns_chinese(table, typed, &english) && (split || !reads_as_japanese_so_far(typed) || syllable_count(table, typed) >= 3)
        && cost_per_syllable(table, typed).is_some_and(|cost| cost <= SHOWN_COST)
}

/// 2026-12-06: 母音の無い並びを Space で変換するときの、中国語の候補の置き方
#[derive(Debug, Clone, PartialEq)]
pub enum AutoChoice {
    /// 中国語にしない (母音がある・大文字を含む・中国語の語に当たらない)
    None,
    /// 中国語の候補が 1 番 (英字の形は一覧の 2 番目)
    ChineseFirst(Vec<Candidate>),
    /// 英字の形が 1 番 (英字の表の語で、設定が英字を優先)。英単語だけの並びの Space は今までどおり英字を確定するので、中国語はレーンのキーで読み直す
    EnglishFirst(Vec<Candidate>),
}

/// 母音の無い小文字だけの列 (簡拼の形) か
pub fn vowelless(typed: &str) -> bool {
    typed.bytes().all(|b| b.is_ascii_lowercase() && !b"aeiou".contains(&b))
}

/// 2026-12-06: 母音の無い並び全体の自動の見分け。
/// - 設定 input.chinese_vowelless が "english" (初期値): 英字の表の語 (pdf・cd など) は英字が 1 番。表に無い並びは中国語が 1 番
/// - "chinese": 母音の無い小文字の並び全体は中国語が 1 番、英字は 2 番
/// - どちらでも、大文字を含む並び (はっきり英字と示した物) は中国語にしない
/// - 母音のある列は、全拼の自動 (auto_full_candidates、ローマ字として読み切れない綴りだけ)。英単語 (timing) は設定どおりで、固有名詞の表にだけある語は
///   中国語が 1 番 (2026-12-23、作者の決め。english_word を auto_english::english_over_pinyin で決めて渡す)
/// - 2026-12-23: 設定 input.chinese_auto が "full" なら (jianpin が偽)、簡拼は中国語にせず、全拼の自動だけ
/// - 2026-12-23: 別の入力の道を使っている間は、呼ぶ側がこの見分けを使わない (部品が入っているだけなら、ふつうの入力の見分けは変わらない)
pub fn auto_choice(table: &Table, typed: &str, english_word: bool, chinese_first: bool, jianpin: bool) -> AutoChoice {
    if typed.bytes().any(|b| b.is_ascii_uppercase()) {
        return AutoChoice::None;
    }
    let mut candidates = if jianpin { auto_candidates(table, typed, SHOWN) } else { vec![] };
    if candidates.is_empty() {
        candidates = auto_full_candidates(table, typed, SHOWN);
    }
    if candidates.is_empty() {
        AutoChoice::None
    } else if english_word && !chinese_first {
        AutoChoice::EnglishFirst(candidates)
    } else {
        AutoChoice::ChineseFirst(candidates)
    }
}

/// 2026-12-06: レーン (中) の候補の窓の並びと、打ちかけを見せる形 (split_shown)。母音の無い打ちかけ (簡拼) なら、打った英字そのものも入れる
/// (英字の略語として確定できる)。2026-12-23: 当たる語を全部 (前は 9 個まで)。窓には 1 ページ (page) ずつ出す
///
/// 2026-12-23 (作者の決め): レーンで打つ英字
/// - english (英単語なら、その表記と、よく使う英単語の表にあるか): 全拼の語でない列 (offer・app。噶 + 么 と読めるだけの game も) は 1 番 (珍しい語は 2 番目)、
///   全拼の語でもある列 (you・women) は 1 ページ目の終わり
/// - 母音の無い列: 英単語 (cd・pdf) と、よく使う英字の並びは 5 番目、ほかは 1 ページ目の終わり
/// - 大文字のある列: 大文字がその字のまま残る候補 (Txu の T恤、Aban の A班) が先で、打ったままの英字がその次。英単語か、全体が全拼の語なら
///   (Offer・Beijing)、打ったままの英字が 1 番
fn candidates_and_shown(table: &Table, keys: &str, separator: char, english: &dyn Fn(&str) -> Option<(String, bool)>) -> (Vec<Candidate>, String) {
    if keys.len() > MAX_TYPED && keys.is_ascii() {
        // 上限までを文につなぎ、その終わりの区切りの手前までで引く (上限の所は音節の途中かもしれない)
        let cuts = search(table, &keys[..MAX_TYPED], 1, english).into_iter().next().map(|item| item.cuts).unwrap_or_default();
        if let Some(cut) = cuts.into_iter().rev().find(|&cut| cut < MAX_TYPED) {
            let (found, shown) = candidates_and_shown(table, &keys[..cut], separator, english);
            let rest = split_shown(table, &keys[cut..], Some(&Found { word: String::new(), used: 0, cuts: vec![] }), separator);
            let between = if keys[cut..].starts_with('\'') { String::new() } else { separator.to_string() };
            return (found, shown + &between + &rest);
        }
    }
    let mut found = search(table, keys, usize::MAX, english);
    let english = english(keys);
    let whole = |word: String| Found { word, used: keys.len(), cuts: vec![] };
    // 全体が全拼の語か
    let chinese_word = || !full_candidates(table, &keys.to_ascii_lowercase(), 1).is_empty();
    if keys.bytes().any(|b| b.is_ascii_uppercase()) {
        // 大文字の残る候補 (文は全部この形) と、ほかの全部に当たる語・頭の一部に当たる語 (並びは search のまま)
        let (whole_items, heads): (Vec<Found>, Vec<Found>) = found.into_iter().filter(|item| item.word != keys).partition(|item| item.used == keys.len());
        let (kept, others): (Vec<Found>, Vec<Found>) = whole_items.into_iter().partition(|item| keeps_capitals(&item.word, keys));
        let lower = &*keys.to_ascii_lowercase();
        let mixed_word = kept.first().is_some_and(|item| table_words(table, lower, |entry| entry.lettered()).contains(&item.word));
        let as_typed = english.is_some_and(|(_, common)| common) || kept.is_empty() || (!mixed_word && chinese_word());
        let typed = whole(keys.to_string());
        found = if as_typed {
            [typed].into_iter().chain(others).chain(kept).collect()
        } else {
            let mut kept = kept.into_iter();
            let first = kept.next();
            first.into_iter().chain([typed]).chain(kept).chain(others).collect()
        };
        found.extend(heads);
    } else if vowelless(keys) {
        if !found.is_empty() && !found.iter().any(|item| item.word == keys) {
            found.insert(0, whole(keys.to_string()));
            let known = english.is_some() || super::auto_english::latin_before_lanes(keys);
            last_of_first_page(&mut found, if known { 4 } else { usize::MAX });
        }
    } else if let Some((english, common, chinese)) = english.map(|(word, common)| (word, common, chinese_word())).filter(|(_, common, chinese)| *common || !chinese) {
        found.retain(|item| item.word != english);
        found.insert(if common { 0 } else { found.len().min(1) }, whole(english));
        if chinese {
            last_of_first_page(&mut found, usize::MAX);
        }
    }
    let shown = split_shown(table, keys, found.first(), separator);
    (found.into_iter().map(|item| Candidate { word: item.word, used: item.used }).collect(), shown)
}

/// 頭に置いた打ったままの英字を、1 ページ目の終わりへ (前の候補は多くて before 個)。ほかの候補と 1 ページに並ばない長い列でも、1 番にはしない
fn last_of_first_page(found: &mut [Found], before: usize) {
    let mut to = page(&found[1..], 0).end.min(before);
    found[..=to].rotate_left(1);
    while to > 1 && page(found, 0).end <= to {
        found.swap(to - 1, to);
        to -= 1;
    }
}

/// 日本語の入力で矢印になる打ち方 (ローマ字の表の zh・zj・zk・zl) だけの列なら、その矢印。Space で中国語の候補にするときは矢印を 1 番に出す
/// (lane_candidates の auto)
pub fn arrow(keys: &str) -> Option<&'static str> {
    match keys { "zh" => Some("←"), "zj" => Some("↓"), "zk" => Some("↑"), "zl" => Some("→"), _ => None }
}

/// 列の中の、矢印になる打ち方の位置
pub fn arrows(keys: &str) -> impl Iterator<Item = usize> + '_ {
    keys.as_bytes().windows(2).enumerate().filter(|(_, pair)| pair[0] == b'z' && b"hjkl".contains(&pair[1])).map(|(at, _)| at)
}

#[derive(Default)]
struct Lane {
    keys: String,
    auto: bool,
    separator: char,
    /// 別の入力の道の日本語の 1 番 (alt_input::set_aside_text)
    japanese: Option<String>,
    /// 自動で中国語にした所に足す、日本の漢字の語 (kanji_initials)
    kanji: Vec<String>,
    candidates: Rc<Vec<Candidate>>,
    shown: String,
}

thread_local! {
    /// 直前に引いた打ちかけと、その候補・見せる形。1 打のあいだに同じ打ちかけを何度も (受けるかの判断・キーの扱い・見せる形・窓に出す) 引くので、引くのは 1 回にする
    static LAST: RefCell<Lane> = RefCell::default();
}

fn with_lane<T>(keys: &str, auto: bool, read: impl FnOnce(&Lane) -> T) -> T {
    let separator = if super::korean_lane::spaced_pinyin() { ' ' } else { '\'' };
    let japanese = super::alt_input::set_aside_text();
    let kanji = if auto { super::kanji_initials::whole_words(keys) } else { vec![] };
    LAST.with_borrow_mut(|lane| {
        if lane.keys != keys || lane.auto != auto || lane.separator != separator || lane.japanese != japanese || lane.kanji != kanji {
            // 自動で中国語にした所の英字は、下で 2 番目に入れる
            let english = |part: &str| if auto { None } else { super::auto_english::english_in_chinese(part) };
            let (mut found, shown) = candidates_and_shown(table(), keys, separator, &english);
            if auto && !found.is_empty() {
                let word = if vowelless(keys) { keys.to_string() } else { super::auto_english::english_form(keys) };
                found.retain(|c| c.word != keys);
                found.insert(found.len().min(1), Candidate { word, used: keys.len() });
            }
            if !kanji.is_empty() && !spelled_whole(table(), &keys.replace('\'', "")) {
                let whole = found.iter().take_while(|c| c.used == keys.len()).count();
                let words: Vec<Candidate> = kanji.iter().map(|word| Candidate { word: word.clone(), used: keys.len() }).collect();
                found = super::kanji_initials::placed(found, whole, &words);
            }
            if let Some(arrow) = arrow(keys).filter(|_| auto) {
                found.insert(0, Candidate { word: arrow.to_string(), used: keys.len() });
            }
            if let Some(word) = &japanese {
                found.retain(|c| c.word != *word);
                found.insert(found.len().min(1), Candidate { word: word.clone(), used: keys.len() });
            }
            *lane = Lane { keys: keys.to_string(), auto, separator, japanese, kanji, candidates: Rc::new(found), shown };
        }
        read(lane)
    })
}

/// 母音のある 1 つの音節か
pub fn spoken_syllable(table: &Table, keys: &str) -> bool {
    !vowelless(keys) && table.syllables.contains(same_syllable(keys))
}

/// 1 つの音節か、その頭か
pub fn syllable_start(table: &Table, keys: &str) -> bool {
    table.syllable_prefix(same_syllable(keys)) || table.syllables.contains(same_syllable(keys))
}

/// 2026-12-23: いまの打ちかけの候補 (本物の表)。auto: かなの入力から自動で中国語にした所なので、日本語の側の形も並べる
/// (zh は ← を 1 番に、全拼の語は英字を 2 番目に)
pub fn lane_candidates(keys: &str, auto: bool) -> Rc<Vec<Candidate>> {
    with_lane(keys, auto, |lane| lane.candidates.clone())
}

/// 2026-12-23: いまの打ちかけを見せる形 (区切りに ' か空白を入れる。設定 input.chinese_split)。1 番の候補に合わせ、候補を選ぶ間は替えない
pub fn lane_shown(keys: &str, auto: bool) -> String {
    with_lane(keys, auto, |lane| lane.shown.clone())
}

/// 候補の窓の 1 ページに出す数 (数字の 1〜9 で選ぶ)
pub const SHOWN: usize = 9;

/// 1 ページの幅の上限と、候補 1 つの番号・余白の幅 (どちらも字の大きさの 1/10 を 1 とする)。窓は字の大きさの 60 倍でページを切るので、
/// 字を 1 字 1 字分と見積もってそれより手前で切る (窓が先に切ると、見えていない番号ができる)
const PAGE_WIDTH: usize = 580;
const ITEM_WIDTH: usize = 22;

/// 2026-12-23: selected 番の候補があるページ (頭の位置..終わりの次)。頭から詰め、SHOWN 個か幅の上限を超える所で切る
pub fn page(candidates: &[impl AsRef<str>], selected: usize) -> std::ops::Range<usize> {
    let (mut start, mut width) = (0, 0);
    for (i, candidate) in candidates.iter().enumerate() {
        let item = ITEM_WIDTH + 10 * candidate.as_ref().chars().count();
        if i > start && (i - start >= SHOWN || width + item > PAGE_WIDTH) {
            if i > selected {
                return start..i;
            }
            (start, width) = (i, 0);
        }
        width += item;
    }
    start..candidates.len()
}

/// 2026-12-23: 選ぶ動き。← → と ↑ ↓ は 1 つずつ (端のページから次・前のページへ続く)、PageUp・PageDown と - = はページの頭へ。端では止まる
fn moved(candidates: &[Candidate], selected: usize, to: Move) -> usize {
    let last = candidates.len().saturating_sub(1);
    let selected = selected.min(last);
    match to {
        Move::Left => selected.saturating_sub(1),
        Move::Right => (selected + 1).min(last),
        Move::NextPage => Some(page(candidates, selected).end).filter(|&next| next <= last).unwrap_or(selected),
        Move::PreviousPage => match page(candidates, selected).start {
            0 => selected,
            start => page(candidates, start - 1).start,
        },
    }
}

static TABLE: OnceLock<Table> = OnceLock::new();

/// 表をもう読んだか
pub fn table_loaded() -> bool {
    #[cfg(test)]
    if TEST_TABLE.get().is_some() {
        return true;
    }
    TABLE.get().is_some()
}

/// IME 本体の隣の表 (試験のビルドでは AZK_WORDS_DIR)。読めなければ空の表 (候補は出ず、打った字のまま確定できる)
pub fn table() -> &'static Table {
    #[cfg(test)]
    if let Some(table) = TEST_TABLE.get() {
        return table;
    }
    TABLE.get_or_init(|| {
        #[cfg(test)]
        let dir = std::env::var("AZK_WORDS_DIR").ok().map(std::path::PathBuf::from);
        #[cfg(not(test))]
        let dir = super::auto_english::dll_dir();
        // iPad 版の手直し (UPSTREAM.txt): 読み込む間のメモリの山を減らすため、元の表は写像で読む
        let read = |name: &str| dir.as_ref().and_then(|dir| super::next_word::map_file(&dir.join(name))).and_then(|bytes| std::str::from_utf8(bytes).ok()).unwrap_or_default();
        let mut table = Table::merged(read("zh_essay.tsv"), read("zh_counts.tsv"), read("zh_cedict.tsv"));
        // 文を選ぶ隣どうしの語の表。無い・形が合わないときは、語の回数だけで並べる
        table.pairs = dir.as_ref().and_then(|dir| super::next_word::map_file(&dir.join("zh_pairs.bin"))).and_then(super::zh_pairs::Pairs::parse);
        table
    })
}

/// 中国語がオンのとき、日本語の 1 打目か、レーン (中) に入ったときに、表を裏で読み始める (0.2 秒ほどかかるので、最初に引くときに待たせない)
pub fn prepare() {
    static STARTED: std::sync::Once = std::sync::Once::new();
    STARTED.call_once(|| {
        let _ = std::thread::Builder::new().name("haniword-pinyin".into()).spawn(|| {
            table();
            super::auto_english::loanword_sources();
        });
    });
}

#[cfg(test)]
thread_local! {
    static TEST_TABLE: std::cell::Cell<Option<&'static Table>> = const { std::cell::Cell::new(None) };
}

/// 試験: このスレッドの表を差し替える (None で元に戻す)
#[cfg(test)]
pub fn set_test_table(text: Option<&str>) {
    TEST_TABLE.set(text.map(|text| &*Box::leak(Box::new(Table::parse(text)))));
    LAST.take();
}

/// 1 キーの結果: 確定して入れる字・残す打った列・キーを受けるか (false ならアプリへそのまま渡す)・選んでいる候補の位置 (打った列が替わったら 0)
#[derive(Debug, Default, PartialEq)]
pub struct Step {
    pub commit: String,
    pub keys: String,
    pub eaten: bool,
    pub selected: usize,
}

/// 2026-12-24 (作者の決め): 中国語のレーン (中) で打つ句読点・記号の、中国語の全角の形。before は直前の字で、数字のすぐ後ろの . : は半角のまま (3.14・10:30。
/// , は「2000，」の方が多いので替える)。quoted: 直前の “ がまだ閉じていない。替えない字 (/ @ # % & * + = - など) は None
pub fn punctuation(c: char, before: Option<char>, quoted: bool) -> Option<&'static str> {
    Some(match c {
        '.' | ':' if before.is_some_and(|b| matches!(b, '0'..='9' | '０'..='９')) => return None,
        ',' => "，",
        '.' => "。",
        '?' => "？",
        '!' => "！",
        ':' => "：",
        ';' => "；",
        '\\' | '¥' => "、",
        '(' => "（",
        ')' => "）",
        '<' => "《",
        '>' => "》",
        '"' if quoted => "”",
        '"' => "“",
        '[' => "【",
        ']' => "】",
        '$' => "￥",
        '~' => "～",
        '^' => "……",
        '_' => "——",
        _ => return None,
    })
}

/// 引用符が開いたままか (text の最後の “ ” が “)
pub fn quote_open(text: &str) -> bool {
    text.chars().rev().find(|c| matches!(c, '“' | '”')) == Some('“')
}

/// レーン (中) の中・打ちかけがあるあいだの 1 キー (korean_lane::step と同じ形。変換サーバーは使わない)。candidates は今の keys の候補 (lookup)。
/// - 英字は打った列に足す (大文字は 2026-12-23 から。自動で中国語にした所 (auto) では、今までどおり下のほかの字と同じ)。' は打ちかけがあるときだけ区切りとして足す
/// - 打ちかけがあるとき: Space は選んでいる候補 (selected。動かしていなければ 1 番。候補が無ければ打った字のまま) を確定し、候補が頭の一部だけなら
///   残りを続ける。数字の 1〜9 は、いま見えているページ (page) のその番号の候補を同じく。
///   Enter は打った字のまま確定・Backspace は最後の 1 字を消す・Esc は取り消す・ほかの字 (記号・0) は選んでいる候補と残りの字を確定してからその字・
///   ほかのキー (Tab など) は選んでいる候補と残りの字を確定して食べる
/// - 2026-12-23: ← → と ↑ ↓ は選んでいる候補を 1 つ動かし (↑ が前、↓ が次)、PageDown・= は次のページ、PageUp・- は前のページの頭を選ぶ (端では止まる。候補が無いときの
///   矢印と PageUp・PageDown は何もしない)
/// - 打ちかけが無いとき: 字 (数字・記号) はそのまま入れ (句読点は呼ぶ側で全角にする。punctuation)、Space・Enter・Backspace・Esc・ほかのキーはアプリへ
pub fn step(keys: &str, key: Key, auto: bool, candidates: &[Candidate], selected: usize) -> Step {
    let selected = selected.min(candidates.len().saturating_sub(1));
    let rest_of = |used: usize| keys.get(used..).unwrap_or("").trim_start_matches('\'').to_string();
    let pick = |n: usize| candidates.get(n).map(|c| (c.word.clone(), rest_of(c.used)));
    let flush = || pick(selected).map(|(w, rest)| format!("{w}{rest}")).unwrap_or_else(|| keys.to_string());
    let eaten = |commit: String, keys: String| Step { commit, keys, eaten: true, selected: 0 };
    let choose = |selected: usize| Step { commit: String::new(), keys: keys.to_string(), eaten: true, selected };
    match key {
        Key::Char(c) if c.is_ascii_lowercase() || (c.is_ascii_uppercase() && !auto) => eaten(String::new(), format!("{keys}{c}")),
        Key::Char('\'') if !keys.is_empty() => eaten(String::new(), format!("{keys}'")),
        Key::Char(c) if keys.is_empty() => eaten(c.to_string(), String::new()),
        Key::Char(c @ '1'..='9') => {
            let page = page(candidates, selected);
            match pick(page.start + (c as usize - '1' as usize)).filter(|_| page.start + (c as usize - '1' as usize) < page.end) {
                Some((word, rest)) => eaten(word, rest),
                None => choose(selected),
            }
        }
        Key::Char('=') if !candidates.is_empty() => choose(moved(candidates, selected, Move::NextPage)),
        Key::Char('-') if !candidates.is_empty() => choose(moved(candidates, selected, Move::PreviousPage)),
        Key::Char(c) => eaten(format!("{}{c}", flush()), String::new()),
        _ if keys.is_empty() => Step::default(),
        Key::Space => match pick(selected) {
            Some((word, rest)) => eaten(word, rest),
            None => eaten(keys.to_string(), String::new()),
        },
        Key::Enter => eaten(keys.to_string(), String::new()),
        Key::Backspace => {
            let mut rest = keys.to_string();
            rest.pop();
            eaten(String::new(), rest)
        }
        Key::Escape => eaten(String::new(), String::new()),
        Key::Move(to) => choose(moved(candidates, selected, to)),
        Key::Convert { .. } | Key::Other => eaten(flush(), String::new()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    // 自作の小さな表 (回数は試しの数)
    const TABLE: &str = "# 試しの表\n\
zg\tzhong guo\t中国\t900\n\
zg\tzhong gao\t忠告\t20\n\
zg\tzhe ge\t这个\t1200\n\
zj\tzi ji\t自己\t800\n\
zj\tzai jian\t再见\t300\n\
sj\tshi jian\t时间\t700\n\
sj\tshi jian\t事件\t150\n\
nh\tni hao\t你好\t400\n\
nm\tni men\t你们\t500\n\
wm\two men\t我们\t1000\n\
zgr\tzhong guo ren\t中国人\t200\n\
x\txian\t先\t500\n\
xa\txi an\t西安\t300\n\
z\tzhong\t中\t600\n\
g\tguo\t国\t300\n\
r\tren\t人\t900\n\
h\thao\t好\t800\n\
bad\tzhong guo\t形の合わない行\t1\n";

    fn words(c: &[Candidate]) -> Vec<&str> {
        c.iter().map(|c| c.word.as_str()).collect()
    }

    #[test]
    fn the_table_skips_malformed_rows() {
        let t = Table::parse(TABLE);
        assert_eq!(t.len(), 17);
        assert_eq!(Table::parse("zg\tzhong\t中国\t1\nzg\tqq guo\t何か\t1\n").len(), 0);
        // 並びのそろっていない表・CRLF・説明の行・空の行・回数の無い行・終わりの改行の無い行。形の合わない行 (欄が足りない・語が無い) は飛ばす
        let t = Table::parse("# 説明\tzhong\t中\t9\r\nzg\tzhong guo\t中国\t5\r\n\r\nzg\tzhong\r\nn\tni\t\t3\r\nn\tni\t泥\r\nn\tni\t你\t7\r\nzg\tzhe ge\t这个\t8");
        assert_eq!((t.len(), t.total), (4, 20.0));
        assert_eq!(words(&lookup(&t, "ni", 9)), ["你", "泥"]);
        assert_eq!(words(&lookup(&t, "zg", 9))[..2], ["这个", "中国"]);
    }

    /// 配る 3 つの表を合わせた物。隣どうしの語の表も
    fn shipped_table() -> Table {
        let mut table = Table::merged(include_str!(concat!(env!("CARGO_MANIFEST_DIR"), "/../AzooKeyCore/Sources/HaniWordEnglish/Tables/zh_essay.tsv")), include_str!(concat!(env!("CARGO_MANIFEST_DIR"), "/../AzooKeyCore/Sources/HaniWordEnglish/Tables/zh_counts.tsv")),
                                      include_str!(concat!(env!("CARGO_MANIFEST_DIR"), "/../AzooKeyCore/Sources/HaniWordEnglish/Tables/zh_cedict.tsv")));
        table.pairs = super::super::zh_pairs::Pairs::parse(include_bytes!(concat!(env!("CARGO_MANIFEST_DIR"), "/../AzooKeyCore/Sources/HaniWordEnglish/Tables/zh_pairs.bin")));
        table
    }

    /// 2026-12-23: 2 つの表の合わせ方 (tools/zh_pinyin/zh_tables.md)
    #[test]
    fn two_tables_are_merged_by_word() {
        let essay = "# 説明\nzg\tzhong guo\t中国\t9\ncg\tchong guo\t中国\t4\nzg\tzhe ge\t这个\t20\nh\thao\t好\t30\nk\tke\t好\t10\n\t\t好\t5\n\t\t谁\t7\nl\tle\t了\t1\n";
        let cedict = "# 説明\nh\thao\t好\ns\tshei\t谁\nl\tle\t了\nl\tliao\t了\nzg\tzhong guo\t中国\nzg\tzhong gao\t忠告\n";
        let rows = |t: &Table| -> Vec<String> { t.text.lines().map(|line| line.split('\t').skip(1).collect::<Vec<_>>().join(" ")).collect() };
        // CC-CEDICT にある語は、その読みだけ。2 字以上はいちばん大きい回数、1 字は合計を読みに分けて 1 より小さくしない。essay に無ければ 0
        let t = Table::merged(essay, "", cedict);
        assert_eq!(rows(&t), ["hao 好 45", "le 了 1", "liao 了 1", "shei 谁 7", "zhe ge 这个 20", "zhong guo 中国 9", "zhong gao 忠告 0"]);
        assert_eq!(t.total, 83.0);
        // 片方だけでも動く
        assert_eq!(rows(&Table::merged("", "", cedict)), ["hao 好 0", "le 了 0", "liao 了 0", "shei 谁 0", "zhong guo 中国 0", "zhong gao 忠告 0"]);
        assert_eq!(rows(&Table::merged(essay, "", "")), ["chong guo 中国 4", "hao 好 30", "ke 好 10", "le 了 1", "zhe ge 这个 20", "zhong guo 中国 9"]);
        assert_eq!(Table::merged("", "", "").len(), 0);
    }

    /// 2026-12-29: zh_essay.tsv に回数の無い語 (扫码・朋友圈) は、zh_counts.tsv の回数で並ぶ。zh_essay.tsv に回数のある語は替わらない
    #[test]
    fn words_missing_from_the_old_counts_get_counts() {
        // zh_counts.tsv の行は読みが空 (回数だけに使う)。CC-CEDICT に無い語の行は使わない
        let t = Table::merged("sm\tsao ma\t扫马\t2\n", "\t\t扫码\t90\n\t\t無い語\t50\n", "sm\tsao ma\t扫码\n");
        assert_eq!(words(&lookup(&t, "saoma", 9))[..2], ["扫码", "扫马"]);
        assert_eq!(t.len(), 2);
        let shipped = shipped_table();
        for (typed, first) in [("saoma", "扫码"), ("pengyouquan", "朋友圈"), ("xinnengyuan", "新能源"), ("pyq", "朋友圈")] {
            assert_eq!(words(&lookup(&shipped, typed, 9)).first(), Some(&first), "{typed}");
        }
        let counts = include_str!(concat!(env!("CARGO_MANIFEST_DIR"), "/../AzooKeyCore/Sources/HaniWordEnglish/Tables/zh_counts.tsv"));
        let essay: HashMap<&str, u64> = include_str!(concat!(env!("CARGO_MANIFEST_DIR"), "/../AzooKeyCore/Sources/HaniWordEnglish/Tables/zh_essay.tsv")).lines().filter_map(parse_row).map(|row| (row.word, row.count)).collect();
        let rows: Vec<Row> = counts.lines().filter_map(parse_row).collect();
        assert!(rows.len() > 8000);
        assert!(rows.iter().all(|row| row.spelling.is_empty() && row.count > 0 && essay.get(row.word).is_none_or(|&count| count <= 1)));
    }

    /// 2026-12-23: 配る表で、2 つの表の両方の語が引ける
    #[test]
    fn shipped_tables_hold_both_vocabularies() {
        let t = shipped_table();
        assert!(t.len() > 250_000, "{}", t.len());
        // 谁 の shei は CC-CEDICT、回数は essay。一点儿 は er と r のどちらでも。我想 は essay だけの語
        for (typed, word) in [("shei", "谁"), ("yidianer", "一点儿"), ("yidianr", "一点儿"), ("woxiang", "我想"), ("zhongguo", "中国"), ("woxiangqu", "我想去"), ("wxhn", "我喜欢你")] {
            assert_eq!(words(&candidates_and_shown(&t, typed, '\'', &|_| None).0)[0], word, "{typed}");
        }
    }

    /// 2026-12-24: 文は、隣どうしの語の表で前後に合う語を選ぶ (全拼は同じ音の語、簡拼は同じ頭の字の語)。表が無ければ前の並び。列の全部に当たる語は 1 番のまま
    #[test]
    fn neighbouring_words_choose_between_homophones() {
        let mut t = shipped_table();
        assert!(t.pairs.is_some());
        let read = |t: &Table, typed: &str| candidates_and_shown(t, typed, '\'', &|_| None).0.into_iter().map(|c| c.word).collect::<Vec<_>>();
        let same = ["zaijian", "ta"];
        let before: Vec<Vec<String>> = same.iter().map(|typed| read(&t, typed)).collect();
        for (typed, word) in [("nh", "你好"), ("wxhn", "我喜欢你"), ("zg'r", "中国人")] {
            assert_eq!(read(&t, typed)[0], word, "{typed}");
        }
        for (typed, sentence) in [("nijiaoshenmemingzi", "你叫什么名字"), ("wozoubukuai", "我走不快"), ("xiexien", "谢谢你"),
            // 印の取り違えで 下雪马・在那里煎面 になっていた文
            ("mingtianhuixiaxuema", "明天会下雪吗"), ("zainalijianmian", "在哪里见面"),
            // 簡拼と混ぜ打ち
            ("jttqhh", "今天天气很好"), ("wxhkf", "我喜欢咖啡"), ("wxhhekafei", "我喜欢喝咖啡")] {
            assert_eq!(read(&t, typed)[0], sentence, "{typed}");
        }
        // 簡拼・混ぜ打ちの長い列では使わない
        let long = "jttqhh".repeat(11);
        let long_before = read(&t, &long);
        assert!(read(&t, &long[..60])[0].starts_with("今天天气很好"));
        t.pairs = None;
        assert_eq!(read(&t, &long), long_before);
        assert_eq!(read(&t, "nijiaoshenmemingzi")[0], "泥脚什么名字");
        assert_eq!(read(&t, "jttqhh")[0], "今天碳氢化合");
        assert!(same.iter().map(|typed| read(&t, typed)).eq(before));
    }

    #[test]
    fn jianpin_reads_zh_ch_sh_both_ways() {
        let t = Table::parse(TABLE);
        // 1 字の z は z と zh の両方に当たる。回数の多い順
        assert_eq!(&words(&lookup(&t, "zg", 9))[..3], &["这个", "中国", "忠告"]);
        // zh と打てば zh の頭だけ (z の 自己・再见 は出ない)
        assert_eq!(&words(&lookup(&t, "zhg", 9))[..3], &["这个", "中国", "忠告"]);
        assert!(!words(&lookup(&t, "zhj", 9)).contains(&"自己"));
        // s は s と sh の両方
        assert_eq!(&words(&lookup(&t, "sj", 9))[..2], &["时间", "事件"]);
    }

    /// 2026-12-23: 全拼の打ちかけとして読める間だけ真 (かなの入力で、打った字のまま見せる間)
    #[test]
    fn full_prefix_needs_whole_syllables_and_an_unfinished_one() {
        let t = Table::parse(TABLE);
        for typed in ["zh", "zho", "zhong", "zhongg", "zhongguo", "zhongguoren", "zhe", "zheg", "zaijian"] {
            assert!(full_prefix(&t, typed), "{typed}");
        }
        for typed in ["", "zhk", "zhkousin", "zhongk", "zhonguo", "zhong'", "zhong1", "Zhong", "zhg", "zhongi"] {
            assert!(!full_prefix(&t, typed), "{typed}");
        }
        assert!(!full_prefix(&Table::default(), "zh"));
    }

    /// 2026-12-23: かなの入力の zh を Space で中国語の候補にした所だけ、← が 1 番 (レーンの中の zh・打ち足した列には足さない)。
    /// 同じ所の全拼は、英字の形が 2 番目 (レーンの中では足さない)
    #[test]
    fn the_arrow_leads_only_for_zh_from_the_kana_input() {
        set_test_table(Some(TABLE));
        let list = |keys: &str, arrow: bool| lane_candidates(keys, arrow).iter().map(|c| (c.word.clone(), c.used)).collect::<Vec<_>>();
        let plain = list("zh", false);
        let with_arrow = list("zh", true);
        assert_eq!(with_arrow[0], ("←".to_string(), 2));
        // 残りは同じで、打ったままの英字だけは 2 番目 (レーンでは 1 ページ目の終わり)
        let without = |list: &[(String, usize)]| list.iter().filter(|(word, _)| word != "zh").cloned().collect::<Vec<_>>();
        assert_eq!(without(&with_arrow[1..]), without(&plain));
        assert_eq!((with_arrow[2].0.as_str(), plain.last().unwrap().0.as_str()), ("zh", "zh"));
        assert_eq!(list("zh", false), plain);
        let (zhong, mut with_latin) = (list("zhong", false), list("zhong", true));
        assert_eq!(with_latin.remove(1), ("zhong".to_string(), 5));
        assert_eq!(with_latin, zhong);
        set_test_table(None);
    }

    #[test]
    fn full_pinyin_and_mixed_typing() {
        let t = Table::parse(TABLE);
        // 全拼
        assert_eq!(words(&lookup(&t, "nihao", 9))[0], "你好");
        assert_eq!(words(&lookup(&t, "zhongguo", 9))[0], "中国");
        // 混ぜ打ち (全拼 + 簡拼・簡拼 + 全拼)
        assert_eq!(words(&lookup(&t, "nih", 9))[0], "你好");
        assert_eq!(words(&lookup(&t, "nhao", 9))[0], "你好");
        // 全拼で合った語が、回数の多い簡拼の語より上 (zhongg は 中国 (zhong + g) が 这个 (zh… は合わない) より上)
        assert_eq!(words(&lookup(&t, "zhongg", 9))[0], "中国");
        // 終わりの打ちかけの音節 (zhon・zhonggu)
        assert!(words(&lookup(&t, "zhon", 9)).contains(&"中"));
        assert_eq!(words(&lookup(&t, "zhonggu", 9))[0], "中国");
    }

    #[test]
    fn ambiguous_boundaries_and_the_apostrophe() {
        let t = Table::parse(TABLE);
        // xian は 先 (xian) と 西安 (xi + an) の両方。どちらも全拼で合うので回数の多い 先 が上。簡拼の xa でも 西安
        let found = lookup(&t, "xian", 9);
        assert_eq!(&words(&found)[..2], &["先", "西安"]);
        assert_eq!(words(&lookup(&t, "xa", 9))[0], "西安");
        // ' で区切れば xi + an だけ
        let c = lookup(&t, "xi'an", 9);
        assert_eq!(c[0], Candidate { word: "西安".into(), used: 5 });
        // 列の全部に当たる候補に 先 は無い (頭の x だけの候補としては出る)
        assert!(!c.iter().any(|x| x.word == "先" && x.used == 5));
    }

    #[test]
    fn whole_matches_come_first_then_shorter_heads() {
        let t = Table::parse(TABLE);
        let c = lookup(&t, "zgr", 9);
        assert_eq!(c[0], Candidate { word: "中国人".into(), used: 3 });
        // 簡拼は、つないだ文 (这个 + 人) が並び、頭の 2 字 (zg) の語、頭の 1 字 (z) の語が続く
        assert_eq!(c[1], Candidate { word: "这个人".into(), used: 3 });
        let heads: Vec<(&str, usize)> = c.iter().filter(|x| x.used < 3).map(|x| (x.word.as_str(), x.used)).collect();
        assert_eq!(heads, [("这个", 2), ("中国", 2), ("忠告", 2), ("中", 1)]);
        // 全部に当たる語も、つないだ文も無ければ、頭の一部の語だけ
        let c = lookup(&t, "wmx'", 9);
        assert_eq!((c[0].word.as_str(), c[0].used), ("我们先", 4));
        let c = lookup(&t, "wmb", 9);
        assert_eq!(c[0], Candidate { word: "我们".into(), used: 2 });
        assert_eq!(lookup(&t, "wmb", 1).len(), 1);
        // 英小文字と ' 以外を含む列は引かない
        assert!(lookup(&t, "w1", 9).is_empty() && lookup(&t, "", 9).is_empty());
    }

    /// 2026-12-06: 自動の見分けは、並び全体に母音の無い 2 字以上の英小文字で、列の全部に当たる語があるときだけ
    #[test]
    fn auto_candidates_only_for_vowelless_runs() {
        let t = Table::parse(TABLE);
        assert_eq!(words(&auto_candidates(&t, "zg", 9))[..3], ["这个", "中国", "忠告"]);
        assert_eq!(words(&auto_candidates(&t, "zgr", 9)), ["中国人"]);
        // 母音がある (全拼・日本語のローマ字)・1 字・n だけ・大文字・全部に当たる語が無い
        for typed in ["nihao", "zhongguo", "z", "nn", "zG", "wmh"] {
            assert!(auto_candidates(&t, typed, 9).is_empty(), "{typed}");
        }
    }

    /// 2026-12-06: 英字を優先 (初期値) と中国語を優先の両方。大文字・母音のある並びは中国語にしない
    #[test]
    fn vowelless_runs_follow_the_priority_setting() {
        let t = Table::parse(TABLE);
        let zg = auto_candidates(&t, "zg", SHOWN);
        // 英字を優先: 英字の表の語なら英字が 1 番 (中国語は後ろ)、表に無ければ中国語が 1 番
        assert_eq!(auto_choice(&t, "zg", true, false, true), AutoChoice::EnglishFirst(zg.clone()));
        assert_eq!(auto_choice(&t, "zg", false, false, true), AutoChoice::ChineseFirst(zg.clone()));
        // 中国語を優先: 英字の表の語でも中国語が 1 番
        assert_eq!(auto_choice(&t, "zg", true, true, true), AutoChoice::ChineseFirst(zg.clone()));
        assert_eq!(auto_choice(&t, "zg", false, true, true), AutoChoice::ChineseFirst(zg));
        for chinese_first in [false, true] {
            // 大文字を含む・母音がある・中国語の語に当たらない
            assert_eq!(auto_choice(&t, "ZG", false, chinese_first, true), AutoChoice::None);
            assert_eq!(auto_choice(&t, "nihao", false, chinese_first, true), AutoChoice::None);
            assert_eq!(auto_choice(&t, "qq", false, chinese_first, true), AutoChoice::None);
        }
    }

    /// 2026-12-10 (作者の決め): 全拼の自動は、日本語のローマ字として読み切れない綴りだけ
    #[test]
    fn full_pinyin_auto_only_for_spellings_romaji_cannot_read() {
        // ローマ字として読み切れる (ふつうの日本語・ローマ字にも読める拼音) と、読み切れない
        // 2026-12-10 (点検): 読み切れるかは IME 本体のローマ字の表で決める (表にある qi・xka・twi は読める、表に無い yi・矢印の zj は読めない)
        for typed in ["kaite", "naru", "suru", "kyouhahayaine", "shinbunwoyonda", "maccha", "nihao", "xian", "mini", "n",
                      "tsu", "shi", "chi", "xtu", "ltsu", "la", "nn", "qi", "xka", "twi", "kanji"] {
            assert!(romaji_readable(typed), "{typed}");
        }
        for typed in ["zhongguo", "xiang", "qing", "zhongguoren", "ni'hao", "kw", "Nihao", "", "yige", "ra-men", "zj"] {
            assert!(!romaji_readable(typed) && !reads_as_japanese(typed), "{typed}");
        }
        // 2026-12-23: 4 字以上では、小さいかなは前のかなと組になるか、同じ母音の伸ばしのときだけ日本語 (頭の ぃ・えぁ は日本語でない)
        for typed in ["texi", "delisuku", "fuxa", "kixya", "sixyoxtu", "toxu", "uxi", "gulwa", "naxa", "nele", "maxaxa", "yoxo", "kaxtu", "ixtukagetu", "kuxatu", "kulitu", "uliki", "ouxiki", "uxaa",
                      "la", "xi", "xia", "nihao", "kanji", "maccha", "shinbunwoyonda"] {
            assert!(reads_as_japanese(typed) && romaji_readable(typed), "{typed}");
        }
        for typed in ["xiexie", "xian", "xianzai", "keneluo", "naxi", "kalya", "xtuka", "kela", "wuli", "cuxiao", "suliao", "houlai"] {
            assert!(!reads_as_japanese(typed) && romaji_readable(typed), "{typed}");
        }
        let t = Table::parse(TABLE);
        assert_eq!(words(&auto_full_candidates(&t, "zhongguo", 9)), ["中国"]);
        assert_eq!(words(&auto_full_candidates(&t, "zhongguoren", 9)), ["中国人"]);
        assert!(!auto_full_candidates(&t, "xian", 9).is_empty());
        // ローマ字にも読める綴り (nihao) は自動で当てない。区切りの一部が頭だけ (zhongg) も当てない。' を含む列も当てない
        for typed in ["nihao", "zhongg", "zg", "zhong'guo", "ni'hao"] {
            assert!(auto_full_candidates(&t, typed, 9).is_empty(), "{typed}");
        }
        for chinese_first in [false, true] {
            assert_eq!(words(&match auto_choice(&t, "zhongguo", false, chinese_first, true) {
                AutoChoice::ChineseFirst(c) => c, other => panic!("{other:?}"),
            }), ["中国"]);
        }
    }

    /// 2026-12-23: 前の版 (2026-12-22) の自動の見分け。別の入力の部品が入っている PC での形 (簡拼は見ない)
    fn auto_choice_before(table: &Table, typed: &str, english_word: bool, chinese_first: bool) -> AutoChoice {
        fn full(table: &Table, typed: &str, limit: usize) -> Vec<Candidate> {
            if typed.len() < 2 || typed.contains('\'') || reads_as_japanese(typed) || typed.bytes().any(|b| b.is_ascii_uppercase()) {
                return vec![];
            }
            let mut found: Vec<Entry> = vec![];
            for Reading { units, end } in readings(table, typed, 0, false) {
                if end != typed.len() || !units.iter().all(|u| matches!(u, Unit::Full(_))) {
                    continue;
                }
                found.extend(table.matching(&units));
            }
            found.sort_by(|a, b| b.count.cmp(&a.count).then(a.length.cmp(&b.length)));
            let mut seen: HashSet<&str> = HashSet::new();
            found.into_iter().filter(|entry| seen.insert(entry.word)).take(limit)
                .map(|entry| Candidate { word: entry.word.to_string(), used: typed.len() }).collect()
        }
        if typed.bytes().any(|b| b.is_ascii_uppercase()) {
            return AutoChoice::None;
        }
        let candidates = full(table, typed, 9);
        if candidates.is_empty() {
            AutoChoice::None
        } else if english_word && !chinese_first {
            AutoChoice::EnglishFirst(candidates)
        } else {
            AutoChoice::ChineseFirst(candidates)
        }
    }

    /// 2026-12-23: 「全拼だけ」の設定は、前の版の見分けと 1 つも違わない (小さいかなの読み方の決まり reads_as_japanese だけは両方に当てる)。配る表の回数の多い 3,000 語の簡拼・全拼と、' ・大文字・打ちかけ・ローマ字の列で見る
    #[test]
    fn full_pinyin_only_is_exactly_the_previous_behaviour() {
        let t = shipped_table();
        let mut rows: Vec<(u64, &str, &str)> = t.text.lines().map(|line| {
            let f: Vec<&str> = line.split('\t').collect();
            (f[3].parse().unwrap(), f[0], f[1])
        }).collect();
        rows.sort_by(|a, b| b.cmp(a));
        let mut typed: Vec<String> = ["ren'ai", "Zhongguo", "zhonggu", "zhong1", "", "z", "suru", "nihongo", "kaiwa"].map(str::to_string).to_vec();
        for (_, key, syllables) in rows.iter().take(3000) {
            typed.extend([key.to_string(), syllables.replace(' ', "")]);
        }
        typed.sort();
        typed.dedup();
        let (mut full, mut jianpin) = (0, 0);
        for typed in &typed {
            for (english, chinese_first) in [(false, false), (false, true), (true, false), (true, true)] {
                let now = auto_choice(&t, typed, english, chinese_first, false);
                assert_eq!(now, auto_choice_before(&t, typed, english, chinese_first), "{typed}");
                full += (now != AutoChoice::None) as u32;
                jianpin += (now == AutoChoice::None && auto_choice(&t, typed, english, chinese_first, true) != AutoChoice::None) as u32;
            }
        }
        // 見分けが両方の側に分かれる組で見ている
        assert!(full > 1000 && jianpin > 1000, "{full} {jianpin}");
    }

    /// 2026-12-23: 別の入力の道の間は、4 字以上で列の全部が全拼の語に当たるときだけ。ローマ字として読める綴り (nihao) も当てる
    #[test]
    fn full_word_needs_four_letters_and_whole_syllables() {
        let t = Table::parse(TABLE);
        for typed in ["zhongguo", "nihao", "xian", "zhongguoren", "women"] {
            assert!(full_word(&t, typed), "{typed}");
        }
        // 3 字以下・簡拼・混ぜ打ち・打ちかけ・' や大文字や数字を含む列・表に無い並び
        for typed in ["", "ren", "guo", "zgrz", "zhgr", "nihk", "nhao", "zhonggu", "zhong'guo", "Nihao", "nihao1", "haoni"] {
            assert!(!full_word(&t, typed), "{typed}");
        }
    }

    /// 2026-12-23: 文は、音節まるごとで読み切れて、日本語のローマ字としては読み切れない列だけ
    #[test]
    fn full_sentence_needs_whole_syllables_that_romaji_cannot_read() {
        let t = Table::parse(SENTENCES_TABLE);
        for typed in ["woxiangqu", "woxianghe", "woxiangheshui"] {
            assert!(full_sentence(&t, typed), "{typed}");
        }
        // ローマ字として読める・打ちかけ・簡拼と混ぜ打ち・3 字以下・' や大文字や数字を含む・長すぎる
        for typed in ["nihaoma", "tamahe", "woxiangq", "woxh", "wxq", "qu", "", "wo'xiang", "Woxiangqu", "woxiangqu1", &"woxiangqu".repeat(8)] {
            assert!(!full_sentence(&t, typed), "{typed}");
        }
    }

    /// 2026-12-29: 拼音の区切りの ' を打った列の Space。' で切った全部が音節として読めるときだけ
    #[test]
    fn separators_may_be_typed_before_turning_chinese() {
        let t = Table::parse(SENTENCES_TABLE);
        let turns = |typed: &str| turns_chinese(&t, typed, |word| word == "woxianghe");
        for typed in ["nihao", "ni'hao", "xi'an", "woxiangqu", "wo'xiang'qu", "wo'xiangqu", "ni'hao'ma", "wo'xiang'he", "ta'he"] {
            assert!(turns(typed), "{typed}");
        }
        // 英単語の表の語・3 字以下・音節として読めない切れ・空の切れ・ローマ字としても読める文を音節ごとに切っていない・大文字
        for typed in ["woxianghe", "n'i", "t'a", "nih'ao", "ni'h", "ni'", "'nihao", "ni''hao", "nihao'", "tashi'ma", "nihaoma", "Ni'hao"] {
            assert!(!turns(typed), "{typed}");
        }
    }

    /// 2026-12-29: Space を待たずに中国語を見せる列 (配る表で)
    #[test]
    fn chinese_shows_while_typing_only_when_it_cannot_be_japanese() {
        let t = shipped_table();
        let english = |word: &str| word == "xiexie";
        let first = |typed: &'static str| (1..=typed.len()).find(|&n| shown_while_typing(&t, &typed[..n], false, |_| false)).map(|n| &typed[..n]);
        for (typed, at) in [("zhongguo", "zhongguo"), ("xiexie", "xiexie"), ("womenqubeijing", "womenqubeijing"), ("ni'hao", "ni'hao"), ("zhong'guo", "zhong'guo"), ("ni'hao'ma", "ni'hao")] {
            assert_eq!(first(typed), Some(at), "{typed}");
        }
        // ローマ字として読める・打ちかけの字で終わるだけ (kang は かんが の途中、hong は ほんが の途中)・めったに無い語の並び・英単語の表の語・簡拼・大文字と数字
        for typed in ["nihao", "women", "kangaeru", "kang", "hong", "kaer", "sang'gatu", "mu'ke", "zgr", "Xiexie"] {
            assert_eq!(first(typed), None, "{typed}");
        }
        assert!(!shown_while_typing(&t, "xiexie", false, english) && !shown_while_typing(&t, "xiexie", true, english));
        // いちど見せたら、続きの打ちかけの音節・区切りの ' でも、続きの字で日本語として読み切れるようになっても (rongyo) 残す。全拼の続きでなくなったら残さない
        for typed in ["zhongguor", "zhongguore", "zhong'", "zhong'gu", "zhongguo'", "neirongyo"] {
            assert!(shown_while_typing(&t, typed, true, |_| false), "{typed}");
        }
        for typed in ["zhongguok1", "zhongguo1", "zhongguovk", "zhongguonota", ""] {
            assert!(!shown_while_typing(&t, typed, true, |_| false), "{typed}");
        }
    }

    /// 2026-12-29 (測りだけ): 手元の数えの組 (AZK_PINYIN_OVER_DIR の *.txt、1 行 1 列) を頭から 1 字ずつ打ったとき、打っている間に中国語を見せる列と打鍵の数
    /// (back は、いちど見せたあとで続きの字のために見せなくなった列。AZK_PINYIN_OVER_SHOW があれば、その列と戻った所を出す)
    #[test]
    fn shown_while_typing_counts_from_files() {
        let Ok(dir) = std::env::var("AZK_PINYIN_OVER_DIR") else { return };
        let t = shipped_table();
        let mut files: Vec<_> = std::fs::read_dir(dir).unwrap().map(|file| file.unwrap().path()).filter(|path| path.extension().is_some_and(|e| e == "txt")).collect();
        files.sort();
        for path in files {
            let text = std::fs::read_to_string(&path).unwrap();
            let name = path.file_stem().unwrap().to_string_lossy().to_string();
            let (mut rows, mut taken, mut keys, mut at_end, mut spaces, mut back) = (0, 0, 0, 0, 0, 0);
            for typed in text.lines().filter(|line| !line.is_empty()) {
                let (mut shown, mut any, mut lost) = (false, false, false);
                for n in 1..=typed.len() {
                    let before = shown;
                    shown = shown_while_typing(&t, &typed[..n], shown, |_| false);
                    if before && !shown {
                        lost = true;
                        if std::env::var("AZK_PINYIN_OVER_SHOW").is_ok() { println!("BACK {name} {} | {}", &typed[..n], &typed[n..]); }
                    }
                    keys += shown as usize;
                    any |= shown;
                    spaces += turns_chinese(&t, &typed[..n], |_| false) as usize;
                }
                rows += 1;
                taken += any as usize;
                at_end += shown as usize;
                back += lost as usize;
            }
            println!("OVER {name} rows {rows} taken {taken} keys {keys} at_end {at_end} back {back} space {spaces}");
        }
    }

    /// 2026-12-10 (測りだけ): 手元の数えの組 (AZK_PINYIN_COUNT_DIR の alt_bun.txt・romaji_bun.txt・top2000.txt、1 行 1 列) と
    /// 配る表で、見分けの取り違えを数える。別の入力の道の打ち方の組は full_word で 4 以下・ふつうのローマ字は自動で 0、
    /// 表の上位 2,000 語の 28% 以上が全拼の自動
    #[test]
    fn auto_counts_from_files() {
        let Ok(dir) = std::env::var("AZK_PINYIN_COUNT_DIR") else { return };
        let t = shipped_table();
        let read = |name: &str| -> Vec<String> {
            std::fs::read_to_string(std::path::Path::new(&dir).join(name)).unwrap().lines().filter(|l| !l.is_empty()).map(str::to_string).collect()
        };
        let chinese = |typed: &str| matches!(auto_choice(&t, typed, false, false, true), AutoChoice::ChineseFirst(_) | AutoChoice::EnglishFirst(_));
        let alt = read("alt_bun.txt");
        let romaji = read("romaji_bun.txt");
        let top = read("top2000.txt");
        let u_alt = alt.iter().filter(|s| full_word(&t, s) || full_sentence(&t, s)).count();
        let r_no = romaji.iter().filter(|s| chinese(s)).count();
        let top_auto = top.iter().filter(|s| !auto_full_candidates(&t, s, 1).is_empty()).count();
        eprintln!("pinyin counts: alt-input set {}: full word {u_alt}; romaji {}: auto {r_no}; top {}: full auto {top_auto}", alt.len(), romaji.len(), top.len());
        assert!(u_alt <= 4, "alt-input set {u_alt}");
        assert_eq!(r_no, 0);
        // 2026-12-10: 読み切れるかを IME 本体のローマ字の表で決めるようにして、上位 2,000 語の自動は 31.7% → 28.1% (表の q・x の行を読めるとみる)
        assert!(top_auto * 100 >= top.len() * 28, "top {top_auto}");
    }

    /// 母音の無い打ちかけの候補には、打った英字も入れる (英字の略語として確定できる)。全拼には入れない
    #[test]
    fn typed_letters_come_second_for_vowelless_keys() {
        let t = Table::parse(TABLE);
        let c = candidates_and_shown(&t, "zg", '\'', &|_| None).0;
        // 2026-12-24 (作者の決め): レーンでは 1 ページ目の終わり (Enter でも入る)。かなの入力から自動で中国語にした列では 2 番目
        let end = page(&c, 0).end;
        assert_eq!(c[end - 1], Candidate { word: "zg".into(), used: 2 });
        assert!(end > 2 && c[1].word != "zg");
        let digit = char::from_digit(end as u32, 10).unwrap();
        assert_eq!(step("zg", Key::Char(digit), false, &c, 0), commits("zg", ""));
        // 英単語・よく使う英字の並びは 5 番目。中国語の候補が 4 つより少なければ、その後ろ
        let many = Table::parse(&format!("{TABLE}zg\tzheng ge\t整个\t9\nzg\tzui gao\t最高\t8\nzg\tzi ge\t资格\t7\n"));
        let at = |table: &Table, english: Option<bool>| {
            candidates_and_shown(table, "zg", '\'', &|_| english.map(|common| ("zg".to_string(), common))).0.iter().position(|item| item.word == "zg").unwrap()
        };
        assert_eq!((at(&many, Some(true)), at(&many, Some(false))), (4, 4));
        assert!(at(&many, None) > 4 && at(&t, Some(true)) == at(&t, None));
        super::super::auto_english::set_latin_before_lanes_for_tests(&["zg"]);
        assert_eq!(at(&many, None), 4);
        super::super::auto_english::set_latin_before_lanes_for_tests(&[]);
        // ほかの候補と 1 ページに並ばない長い列でも、1 番にはしない
        for keys in ["zg".repeat(10), "zg".repeat(16), "zg".repeat(30)] {
            let c = candidates_and_shown(&t, &keys, '\'', &|_| None).0;
            let at = c.iter().position(|item| item.word == keys).unwrap();
            assert!(at == 1 || at == page(&c, 0).end - 1 && at > 0, "{} {at}", keys.len());
        }
        set_test_table(Some(TABLE));
        assert_eq!(lane_candidates("zg", true)[1], Candidate { word: "zg".into(), used: 2 });
        set_test_table(None);
        assert!(!words(&candidates_and_shown(&t, "nihao", '\'', &|_| None).0).contains(&"nihao"));
        assert!(candidates_and_shown(&t, "qq", '\'', &|_| None).0.is_empty());
    }

    #[test]
    fn punctuation_in_the_lane_is_chinese() {
        let typed = |text: &str| {
            let mut out = String::new();
            for c in text.chars() {
                match punctuation(c, out.chars().last(), quote_open(&out)) {
                    Some(wide) => out += wide,
                    None => out.push(c),
                }
            }
            out
        };
        assert_eq!(typed("你好,你好吗?好!"), "你好，你好吗？好！");
        assert_eq!(typed("3.14 10:30 2000,人: 他;5?6!(7)"), "3.14 10:30 2000，人： 他；5？6！（7）");
        assert_eq!(typed("[一]$5~6"), "【一】￥5～6");
        assert_eq!(typed("他说:\"好\".\"好\""), "他说：“好”。“好”");
        assert_eq!(typed("(一\\二)<三>^_"), "（一、二）《三》……——");
        assert_eq!(typed("a@b/c+d=e-f%#&*"), "a@b/c+d=e-f%#&*");
    }

    /// 2026-12-23 (作者の決め): レーンで打つ英字。漢字と英字の混ざった語・英単語・大文字
    #[test]
    fn letters_in_the_lane() {
        let t = Table::merged("x\txu\t许\t500\ntx\tte xu\t特许\t1000\ncw\tcheng wei\t成为\t39000\nb\tban\t班\t900\nb\tbei\t北\t800\nj\tjing\t京\t700\nbj\tbei jing\t北京\t5000\n\
a\ta\t啊\t300\nd\tde\t的\t9000\ny\tyou\t有\t9000\nn\tni\t你\t9000\no\tou\t欧\t20\nf\tfa\t发\t70\ne\ter\t而\t60\nw\twang\t王\t400\nwt\twang tong\t网通\t90\n", "",
            "tx\tT xu\tT恤\ncw\tC wei\tC位\naaz\tA A zhi\tAA制\nup\tU pan\tU盘\nap\tA pian\tA片\n");
        let list = |keys: &str, english: Option<(&str, bool)>| {
            let (c, shown) = candidates_and_shown(&t, keys, '\'', &|part| english.filter(|_| part == keys).map(|(word, common)| (word.to_string(), common)));
            (c.into_iter().map(|c| c.word).collect::<Vec<_>>(), shown)
        };
        // 混ざった語: まるごと打った列では、よく使う語の回数とみる
        assert_eq!(list("txu", None), (vec!["T恤".to_string(), "特许".to_string()], "t'xu".to_string()));
        assert_eq!(list("cwei", None).0[..2], ["成为", "C位"]);
        assert_eq!(list("aazhi", None).0[0], "AA制");
        assert_eq!(list("upan", None).0[0], "U盘");
        // 自動の見分けには使わない
        assert!(auto_candidates(&t, "tx", 9).iter().all(|c| c.word != "T恤") && !full_word(&t, "aazhi") && !t.syllables.contains("t"));
        // 英単語: 全拼として読めない列は 1 番 (区切りは入れない)、珍しい語は 2 番目、全拼でも読める列は 1 ページ目の終わり
        assert_eq!((list("offer", Some(("offer", true))).0[0].as_str(), list("offer", Some(("offer", true))).1.as_str()), ("offer", "offer"));
        assert_eq!(list("txu", Some(("txu", false))).0[..2], ["T恤", "txu"]);
        assert_eq!(list("you", Some(("you", true))), (vec!["有".to_string(), "you".to_string()], "you".to_string()));
        assert_eq!(list("you", Some(("you", false))).0, ["有"]);
        assert_eq!(list("fani", Some(("fani", true))), (vec!["fani".to_string(), "发你".to_string(), "发".to_string()], "fani".to_string()));
        assert_eq!(list("iphone", Some(("iPhone", true))), (vec!["iPhone".to_string()], "iphone".to_string()));
        // 大文字: その字の残る候補、打ったままの英字の順。英単語・全体が全拼の語なら、打ったままの英字が 1 番
        assert_eq!(list("Txu", None).0[..2], ["T恤", "Txu"]);
        assert_eq!((list("Aban", None).0[..2].to_vec(), list("Aban", None).1), (vec!["A班".to_string(), "Aban".to_string()], "A'ban".to_string()));
        assert_eq!(list("niyouTxu", None).0[..2], ["你有T恤", "niyouTxu"]);
        assert_eq!((list("Beijing", None).0[..2].to_vec(), list("Beijing", None).1), (vec!["Beijing".to_string(), "北京".to_string()], "Beijing".to_string()));
        assert_eq!(list("Offer", Some(("Offer", true))).0[0], "Offer");
        assert_eq!((list("Apian", None).0[0].as_str(), list("USAde", None).0[0].as_str(), list("wangT", None).0[0].as_str()), ("A片", "USA的", "王T"));
        assert_eq!(list("VIP", None), (vec!["VIP".to_string()], "VIP".to_string()));
        // 大文字も打ちかけに入る。自動で中国語にした所では、選んでいる候補を確定してからその字
        assert_eq!(step("wo", Key::Char('T'), false, &[], 0), commits("", "woT"));
        assert_eq!(step("", Key::Char('T'), false, &[], 0), commits("", "T"));
        assert_eq!(step("zg", Key::Char('T'), true, &lookup(&t, "zg", SHOWN), 0), commits("zgT", ""));
    }

    fn commits(commit: &str, keys: &str) -> Step {
        Step { commit: commit.into(), keys: keys.into(), eaten: true, selected: 0 }
    }

    fn list(words: &[&str]) -> Vec<Candidate> {
        words.iter().map(|w| Candidate { word: w.to_string(), used: 2 }).collect()
    }

    /// 2026-12-23: ページは 9 個か幅の上限まで。どの位置を選んでいても、切り方は頭から同じ
    #[test]
    fn pages_hold_nine_or_what_fits() {
        let short: Vec<Candidate> = list(&["字"; 20]);
        for (selected, want) in [(0, 0..9), (8, 0..9), (9, 9..18), (17, 9..18), (18, 18..20), (19, 18..20)] {
            assert_eq!(page(&short, selected), want, "{selected}");
        }
        assert_eq!(page(&[] as &[Candidate], 0), 0..0);
        // 10 字の語は 4 つで 488、5 つ目で上限の 580 を超える
        let long: Vec<Candidate> = list(&["一二三四五六七八九十"; 10]);
        for (selected, want) in [(0, 0..4), (3, 0..4), (4, 4..8), (9, 8..10)] {
            assert_eq!(page(&long, selected), want, "{selected}");
        }
        // 1 つで上限を超える語も 1 ページに 1 つは出す
        let huge = "字".repeat(80);
        let mixed = list(&["字", &huge, "字"]);
        assert_eq!((page(&mixed, 0), page(&mixed, 1), page(&mixed, 2)), (0..1, 1..2, 2..3));
        // ページは切れ目なく続き、全部の候補がどれかのページに入る
        for list in [&short, &long, &mixed] {
            let mut next = 0;
            while next < list.len() {
                let page = page(list, next);
                assert_eq!(page.start, next);
                assert!(page.len() <= SHOWN && !page.is_empty());
                next = page.end;
            }
            assert_eq!(next, list.len());
        }
    }

    /// 2026-12-23: ← → ↑ ↓ で選ぶ・PageUp PageDown - = でページ・数字は見えているページの番号・Space は選んでいる候補
    #[test]
    fn choosing_and_paging() {
        let names: Vec<String> = (0..20).map(|i| format!("語{i}")).collect();
        let c = list(&names.iter().map(String::as_str).collect::<Vec<_>>());
        let at = |selected: usize, key: Key| {
            let s = step("zg", key, false, &c, selected);
            assert_eq!((s.commit.as_str(), s.keys.as_str(), s.eaten), ("", "zg", true), "{key:?}");
            s.selected
        };
        for (from, key, to) in [
            (0, Key::Move(Move::Right), 1), (8, Key::Move(Move::Right), 9), (19, Key::Move(Move::Right), 19),
            (1, Key::Move(Move::Left), 0), (9, Key::Move(Move::Left), 8), (0, Key::Move(Move::Left), 0),
            (3, Key::Move(Move::NextPage), 9), (9, Key::Char('='), 18), (18, Key::Move(Move::NextPage), 18), (19, Key::Char('='), 19),
            (12, Key::Move(Move::PreviousPage), 0), (19, Key::Char('-'), 9), (0, Key::Move(Move::PreviousPage), 0), (5, Key::Char('-'), 5),
        ] {
            assert_eq!(at(from, key), to, "{from} {key:?}");
        }
        // Space・記号・ほかのキーは選んでいる候補、数字は見えているページの番号
        assert_eq!(step("zg", Key::Space, false, &c, 11), commits("語11", ""));
        assert_eq!(step("zg", Key::Char(','), false, &c, 11), commits("語11,", ""));
        assert_eq!(step("zg", Key::Other, false, &c, 11), commits("語11", ""));
        assert_eq!(step("zg", Key::Char('1'), false, &c, 11), commits("語9", ""));
        assert_eq!(step("zg", Key::Char('9'), false, &c, 11), commits("語17", ""));
        // 終わりのページ (2 個) の 3 は、番号が見えていないので何もしない (選んでいる位置も動かない)
        assert_eq!(step("zg", Key::Char('2'), false, &c, 19), commits("語19", ""));
        assert_eq!(at(19, Key::Char('3')), 19);
        // 打った列が替わったら 1 番に戻る
        assert_eq!(step("zg", Key::Char('r'), false, &c, 11), commits("", "zgr"));
        assert_eq!(step("zg", Key::Backspace, false, &c, 11), commits("", "z"));
        // 頭の一部だけの候補を選んでも、残りを続ける
        assert_eq!(step("zgr", Key::Space, false, &c, 3), commits("語3", "r"));
        // 候補が無いとき、選ぶキーは何もしない。- と = は記号
        for to in [Move::Left, Move::Right, Move::NextPage, Move::PreviousPage] {
            assert_eq!(step("qq", Key::Move(to), false, &[], 0), commits("", "qq"));
            assert_eq!(step("", Key::Move(to), false, &[], 0), Step::default());
        }
        assert_eq!((step("qq", Key::Char('-'), false, &[], 0), step("", Key::Char('='), false, &[], 0)), (commits("qq-", ""), commits("=", "")));
    }

    // 自作の文の試しの表 (回数は試しの数)
    const SENTENCES_TABLE: &str = "w\two\t我\t9000\n\
x\txiang\t想\t900\n\
x\txiang\t向\t800\n\
wx\two xuan\t斡旋\t50\n\
q\tqu\t去\t3000\n\
h\the\t喝\t300\n\
s\tshui\t水\t700\n\
xh\txi huan\t喜欢\t2000\n\
n\tni\t你\t8000\n\
nh\tni hao\t你好\t700\n\
m\tma\t吗\t4000\n\
t\tta\t他\t6000\n\
s\tshi\t是\t9000\n\
ts\tta shi\t踏实\t40\n\
x\txian\t先\t500\n\
xa\txi an\t西安\t300\n\
h\thm\t噷\t1\n\
xsd\txiang shui dian\t試し\t1\n\
wj\two jiang\t我讲\t9\n\
j\tjia\t家\t900\n";

    /// 2026-12-23: 全拼は、列の全部に当たる語が無いときだけ文が 1 番。終わりの音節は打ちかけでもよい。頭の一部は音節の切れ目で終わる物だけ
    #[test]
    fn full_pinyin_reads_whole_sentences() {
        let t = Table::parse(SENTENCES_TABLE);
        let list = |typed: &str| lookup(&t, typed, 9).into_iter().map(|c| (c.word, c.used)).collect::<Vec<_>>();
        let first = |typed: &str| list(typed)[0].clone();
        // 文は FULL_SENTENCES 個まで
        assert_eq!(list("woxiang"), [("我想".to_string(), 7), ("我向".into(), 7), ("我".into(), 2)]);
        for (typed, sentence) in [("woxiangqu", "我想去"), ("woxianghe", "我想喝"), ("woxiangheshui", "我想喝水"), ("nihaoma", "你好吗"), ("woxihuanni", "我喜欢你"),
            // 終わりが打ちかけ
            ("woxiangq", "我想去"), ("woxiangheshu", "我想喝水"), ("woxih", "我喜欢"),
            // ' はどこに打ってもよい
            ("wo'xiang'qu", "我想去"), ("woxiang'", "我想"), ("woxiang'qu", "我想去")] {
            assert_eq!(first(typed).0, sentence, "{typed}");
        }
        // 列の全部に当たる語があれば、語が先で文は後ろ
        assert_eq!(list("tashi")[..2], [("踏实".to_string(), 5), ("他是".into(), 5)]);
        // 全拼で読める列では、音節の途中 (wox) で切った語 (斡旋) を出さない。簡拼の wx では出る
        assert!(list("woxiang").iter().all(|(word, _)| word != "斡旋"));
        assert!(list("wx").iter().any(|(word, used)| word == "斡旋" && *used == 2));
        // 音節まるごとで読み切れる列は、残りに打ちかけを作る切り方をしない (nihe + n)。打ちかけの列でも、1 番の区切り (xian) と違う切り方 (xi + an) は後ろ
        assert!(list("woxian").iter().all(|(_, used)| [2, 4, 6].contains(used)));
        assert!(list("wojia").iter().all(|(word, _)| word != "我讲"));
        let heads: Vec<usize> = lookup(&t, "xianni", usize::MAX).iter().map(|c| c.used).filter(|&used| used < 6).collect();
        assert_eq!(heads, [4, 4]);
        // 列の全部に当たる語が無ければ、終わりの n を次の音節の頭と読む文とも点で比べる (語があれば語だけ)
        let ends = Table::parse("xx\txie xie\t谢谢\t90\nxx\txie xi\t歇息\t2\ne\ten\t恩\t3\nn\tni\t你\t80\nzj\tzai jian\t再见\t5\nzj\tzai jia\t在家\t90\nt\tta\t他\t50\nh\then\t很\t60\nh\the\t和\t70");
        let top = |typed: &str| lookup(&ends, typed, 1)[0].word.clone();
        assert_eq!(["xiexien", "xiexieni", "xiexie", "zaijian", "tahen"].map(top), ["谢谢你", "谢谢你", "谢谢", "再见", "他很"]);
        // 1 番と点の遠い文は並べない
        assert!(lookup(&ends, "xiexien", 9).iter().all(|c| c.word != "歇息恩") && lookup(&ends, "zaijian", 9).iter().all(|c| c.word != "在家你"));
        // 長い列も引く (上限 MAX_TYPED まで)
        assert_eq!(first(&"woxiangqu".repeat(5)).0, "我想去".repeat(5));
        // 上限を超えた列は、頭の方だけの文。残りは打った列に残り、見せる字は全部
        for times in [22, 23, 60] {
            let typed = "woxiangqu".repeat(times);
            let (found, shown) = candidates_and_shown(&t, &typed, '\'', &|_| None);
            assert_eq!((found[0].word.as_str(), found[0].used), ("我想去".repeat(22).as_str(), 198));
            assert_eq!(shown, vec!["wo'xiang'qu"; times].join("'"));
        }
    }

    /// 2026-12-24 (作者の決め): 終わりの '・ü の打ち方・音節の途中の大文字・回数の無い語・打ちかけの文の置き方
    #[test]
    fn odd_spellings_and_rare_words() {
        let t = Table::parse("w\two\t我\t900\nz\tzhong\t中\t60\nz\tzhe\t这\t700\no\tou\t欧\t2\nl\tlve\t略\t9\nl\tlu\t路\t70\ne\te\t额\t3\nq\tqu\t去\t500\nxx\txue xi\t学习\t80\n\
wz\two zhou\t沃州\t2\nn\tni\t你\t900\nnn\tni ni\t妳妳\t1\nnh\tni hao\t你好\t70\nh\thao\t好\t300\ng\tge\t个\t800\nxxz\txue xi zhe\t学习者\t60\nz\tzai\t在\t800\nh\the\t和\t600\n");
        let list = |typed: &str| candidates_and_shown(&t, typed, '\'', &|_| None);
        let first = |typed: &str| list(typed).0[0].clone();
        // 終わりの ' は区切りだけ (手前までの列と同じ候補で、使った列に ' も含める)
        assert_eq!(first("zho'"), Candidate { word: "中".into(), used: 4 });
        assert_eq!(first("wo'"), Candidate { word: "我".into(), used: 3 });
        assert_eq!(list("nihao'").0.iter().map(|c| &c.word).collect::<Vec<_>>(), list("nihao").0.iter().map(|c| &c.word).collect::<Vec<_>>());
        // ü: lue・nue と、jv・qv・xv・yv
        assert_eq!((first("lue").word.as_str(), first("lve").word.as_str(), first("qv").word.as_str(), first("xvexi").word.as_str()), ("略", "略", "去", "学习"));
        assert_eq!((list("xvexi").1.as_str(), list("lue").1.as_str()), ("xve'xi", "lue"));
        // 音節の途中を大文字で打った列は、打った字が 1 番で、大文字を切り離した文 (Z和个) は出さない
        let words = |typed: &str| list(typed).0.into_iter().map(|c| c.word).collect::<Vec<_>>();
        assert_eq!(words("Zhegehao")[..2], ["Zhegehao", "这个好"]);
        assert!(words("Zhegehao").iter().all(|word| !word.starts_with('Z') || word == "Zhegehao"));
        // 回数の無い語は、文と頭の一部の語より後ろ
        assert_eq!(words("nini"), ["你你", "你", "妳妳"]);
        // 打ちかけ: 語より点の高い文は語のすぐ後ろに、3 音節からは文も足す
        assert_eq!(words("wozho")[..3], ["沃州", "我中", "我"]);
        assert_eq!(words("xuexiz")[..2], ["学习者", "学习在"]);
    }

    /// 2026-12-23: 文の途中の英単語。音節に区切れる物・よく使う語でない物・2 字の物は見ず、簡拼・混ぜ打ちの読みとは点で比べる
    #[test]
    fn english_words_inside_a_sentence() {
        let t = Table::parse("w\two\t我\t9000\ny\tyong\t用\t5000\nn\tni\t你\t9000\ny\tyou\t有\t8000\nm\tma\t吗\t4000\nm\tma\t马\t900\nl\tli\t里\t800\nn\tnu\t奴\t30\nx\txing\t性\t300\n\
gm\tga ma\t伽马\t90\nm\tme\t么\t800\ng\tga\t噶\t9\nbd\tbai du\t百度\t900\ngx\tguan xi\t关系\t2000\nb\tbai\t白\t500\nx\txia\t下\t3000\n");
        let english = |part: &str| match part {
            "iphone" => Some(("iPhone".to_string(), true)),
            "linux" | "wifi" | "game" | "dug" | "tv" => Some((part.to_string(), true)),
            "iPhone" => Some((part.to_string(), true)),
            "yongiph" => Some((part.to_string(), false)),
            _ => None,
        };
        let read = |keys: &str| {
            let (found, shown) = candidates_and_shown(&t, keys, '\'', &english);
            (found[0].word.clone(), shown)
        };
        for (keys, sentence, shown) in [("woyongiphone", "我用iPhone", "wo'yong'iphone"), ("woyongiPhone", "我用iPhone", "wo'yong'iPhone"), ("niyouwifima", "你有wifi吗", "ni'you'wifi'ma"),
            ("woyonglinux", "我用linux", "wo'yong'linux"), ("woyong'linux", "我用linux", "wo'yong'linux"), ("linuxma", "linux吗", "linux'ma"),
            // 音節に区切れる英単語は拼音、混ぜ打ちの 百度 + 关系 は 白 + dug + 下 より先
            ("woyonggame", "我用噶么", "wo'yong'ga'me"), ("baidugx", "百度关系", "bai'du'g'x")] {
            assert_eq!(read(keys), (sentence.to_string(), shown.to_string()), "{keys}");
        }
        assert!(!read("woyoutv").0.contains("tv") && !read("woyongiph").0.contains("iph"));
        // 列の全体が英単語なら、文の側では見ない
        assert!(english_parts(&t, "linux", "linux", &english).is_empty());
        // 頭の一部の語は、英単語の手前の区切りの物
        assert_eq!(candidates_and_shown(&t, "woyongiphone", '\'', &english).0.last().map(|c| (c.word.as_str(), c.used)), Some(("我", 2)));
    }

    /// 2026-12-23: 簡拼・混ぜ打ちは、語と、つないだ文の上から数個を、回数の割合の順に混ぜる
    #[test]
    fn jianpin_reads_sentences_too() {
        let t = Table::parse(SENTENCES_TABLE);
        let list = |typed: &str| lookup(&t, typed, 9).into_iter().map(|c| c.word).collect::<Vec<_>>();
        assert_eq!(list("wxhn")[0], "我喜欢你");
        assert_eq!(list("wxq")[..2], ["我想去", "我向去"]);
        for (typed, sentence) in [("nihm", "你好吗"), ("nhm", "你好吗"), ("nhaoma", "你好吗"), ("woxhn", "我喜欢你"), ("wxiangqu", "我想去")] {
            assert_eq!(list(typed)[0], sentence, "{typed}");
        }
        // 混ぜ打ちの頭の一部の候補は、音節の途中 (wox) で切った語が後ろ
        let heads = list("woxiangbb");
        assert_eq!((heads[0].as_str(), heads.last().map(String::as_str)), ("我", Some("斡旋")));
        // つないだ文は SENTENCES 個まで
        assert!(lookup(&t, "wxqs", usize::MAX).iter().filter(|c| c.used == 4).count() <= SENTENCES);
    }

    /// 2026-12-23: 打ちかけを見せる形。区切りは 1 番の候補の読みに合わせ、利用者の ' と重ねない
    #[test]
    fn separators_follow_the_first_candidate() {
        let t = Table::parse(SENTENCES_TABLE);
        let shown = |typed: &str, separator: char| candidates_and_shown(&t, typed, separator, &|_| None).1;
        for (typed, apostrophe, space) in [
            ("w", "w", "w"), ("wo", "wo", "wo"), ("wox", "wo'x", "wo x"), ("woxiangqu", "wo'xiang'qu", "wo xiang qu"), ("woxiangq", "wo'xiang'q", "wo xiang q"),
            // 1 番が 先 なら xian のまま。利用者が ' を打てば、その ' だけ
            ("xian", "xian", "xian"), ("xi'an", "xi'an", "xi'an"), ("woxi'an", "wo'xi'an", "wo xi'an"), ("woxiang'", "wo'xiang'", "wo xiang'"),
            // 簡拼・混ぜ打ち
            ("wxq", "w'x'q", "w x q"), ("nihm", "ni'h'm", "ni h m"), ("sh", "sh", "sh"),
            // 頭の一部だけに当たる列の残りも、長い音節から区切る
            ("wobxiang", "wo'b'xiang", "wo b xiang"),
            // 候補の無い列は打ったまま
            ("bbb", "bbb", "bbb"), ("", "", ""),
        ] {
            assert_eq!((shown(typed, '\'').as_str(), shown(typed, ' ').as_str()), (apostrophe, space), "{typed}");
        }
        // 長い列も
        assert_eq!(shown(&"woxiangqu".repeat(30), ' '), vec!["wo xiang qu"; 30].join(" "));
    }

    #[test]
    fn keys_in_the_lane() {
        let t = Table::parse(TABLE);
        let mut keys = String::new();
        for c in "wmh".chars() {
            let s = step(&keys, Key::Char(c), false, &lookup(&t, &keys, SHOWN), 0);
            assert!(s.eaten && s.commit.is_empty());
            keys = s.keys;
        }
        assert_eq!(keys, "wmh");
        // Space は 1 番 (我们好) を確定する。2 番の 我们 を選ぶと残りの h が続き、続けて Space で 好
        assert_eq!(step(&keys, Key::Space, false, &lookup(&t, &keys, SHOWN), 0), commits("我们好", ""));
        let s = step(&keys, Key::Char('2'), false, &lookup(&t, &keys, SHOWN), 0);
        assert_eq!(s, commits("我们", "h"));
        let s = step(&s.keys, Key::Space, false, &lookup(&t, &s.keys, SHOWN), 0);
        assert_eq!(s, commits("好", ""));
        // ' は打ちかけがあるときだけ区切り。選んだ語の後ろの ' は残りに持ち越さない
        assert_eq!(step("xi", Key::Char('\''), false, &[], 0).keys, "xi'");
        assert_eq!(step("", Key::Char('\''), false, &[], 0).commit, "'");
        let c = lookup(&t, "wm'h", SHOWN);
        assert_eq!(step("wm'h", Key::Char('2'), false, &c, 0), commits("我们", "h"));
        // 数字はその番号の候補。候補の無い番号は何もしない
        let c = lookup(&t, "zg", SHOWN);
        assert_eq!(step("zg", Key::Char('2'), false, &c, 0), commits("中国", ""));
        assert_eq!(step("zg", Key::Char('9'), false, &c, 0), commits("", "zg"));
        // Enter は打った字のまま・Backspace は 1 字・Esc は取り消し・記号は 1 番と残りを確定してから
        assert_eq!(step("zg", Key::Enter, false, &c, 0).commit, "zg");
        assert_eq!(step("zg", Key::Backspace, false, &c, 0).keys, "z");
        assert_eq!(step("zg", Key::Escape, false, &c, 0), commits("", ""));
        assert_eq!(step("zg", Key::Char(','), false, &c, 0).commit, "这个,");
        assert_eq!(step("wmb", Key::Other, false, &lookup(&t, "wmb", SHOWN), 0).commit, "我们b");
        // 候補が無い列の Space は打った字のまま
        assert_eq!(step("qq", Key::Space, false, &[], 0), commits("qq", ""));
        // 打ちかけが無ければ、Space・Enter・Backspace・Esc・ほかのキーはアプリへ。数字・記号はそのまま
        for key in [Key::Space, Key::Enter, Key::Backspace, Key::Escape, Key::Other] {
            assert!(!step("", key, false, &[], 0).eaten, "{key:?}");
        }
        assert_eq!(step("", Key::Char('3'), false, &[], 0), commits("3", ""));
    }
}
