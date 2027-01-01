//! 2026-12-25 (作者の決め): 日本の漢字の語を、字ごとの拼音の頭の字で引く (夜空 = yk)。中国語がオンの人だけ。
//! 表 (作り方は tools/kanji_initials) は、頭の字の並び<TAB>語<TAB>読み<TAB>値段 を並びの順に置いた物で、同じ並びの中は値段の安い順。2 つある:
//! - kanji_initials.tsv: 字ごとの代表の読みの並び
//! - kanji_initials_zh.tsv: 中国語のふつうの読みでは並びが違う語。後ろに簡体字の形の欄がある
//! 並びの終わりに ' のある行は、区切りの ' を打ったときだけ引く (2・3 字の語と、英字の語としても使う並び)
use std::sync::OnceLock;

/// 並びの長さ
pub const LENGTHS: std::ops::RangeInclusive<usize> = 2..=6;
/// 1 つの範囲で比べる語の数 (表にある数)
pub const KEPT: usize = 30;

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Word<'t> {
    pub text: &'t str,
    /// ひらがな
    pub reading: &'t str,
    /// 出にくさ (自然対数)
    pub cost: f64,
    /// 中国語のふつうの読みでだけ当たる語の、簡体字の形 (無ければ空)
    pub simplified: &'t str,
}

impl<'t> Word<'t> {
    /// 候補に並べる字。簡体字の形があれば、その次に日本の漢字
    pub fn shown(&self) -> impl Iterator<Item = &'t str> {
        [self.simplified, self.text].into_iter().filter(|text| !text.is_empty())
    }
}

/// 2 つの表 (代表の読み・中国語のふつうの読み)。無ければ空で、何も出さない
#[derive(Debug, Clone, Copy, Default, PartialEq)]
pub struct Table<'t>(pub &'t str, pub &'t str);

static TABLE: OnceLock<Table<'static>> = OnceLock::new();

#[cfg(test)]
thread_local! {
    static TEST_TABLE: std::cell::Cell<Option<Table<'static>>> = const { std::cell::Cell::new(Some(Table("", ""))) };
}

/// この試験で使う表 (初めは空。None なら IME 本体の隣の表)
#[cfg(test)]
pub(crate) fn set_test_table(table: Option<Table<'static>>) {
    TEST_TABLE.set(table);
}

/// IME 本体の隣の表
pub fn table() -> Table<'static> {
    #[cfg(test)]
    if let Some(table) = TEST_TABLE.get() { return table; }
    let read = |name: &str| super::embedded::file(name).and_then(|bytes| std::str::from_utf8(bytes).ok()).unwrap_or_default();
    *TABLE.get_or_init(|| Table(read("kanji_initials.tsv"), read("kanji_initials_zh.tsv")))
}

pub fn loaded() -> bool {
    TABLE.get().is_some()
}

/// 並びの順に置いた表の、keys の行
fn rows<'t>(table: &'t str, keys: &str) -> impl Iterator<Item = Word<'t>> {
    let head = |at: usize| table[at..].split('\t').next().unwrap_or_default();
    // [low, high) の行の頭を、二分して狭める
    let (mut low, mut high) = (0, table.len());
    while low < high {
        let middle = low + (high - low) / 2;
        let start = table.as_bytes()[low..middle].iter().rposition(|&b| b == b'\n').map_or(low, |at| low + at + 1);
        if head(start) < keys {
            low = table.as_bytes()[start..high].iter().position(|&b| b == b'\n').map_or(high, |at| start + at + 1);
        } else {
            high = start;
        }
    }
    let keys = keys.to_string();
    table[low..].lines().map_while(move |line| {
        let mut fields = line.split('\t');
        (fields.next()? == keys).then_some(())?;
        Some(Word { text: fields.next()?, reading: fields.next()?, cost: fields.next()?.parse().ok()?, simplified: fields.next().unwrap_or_default() })
    })
}

/// 打った列の全部を頭の字の並びとみた行 (表ごと・印のあるなしごとに、値段の安い順)
fn found<'t>(table: Table<'t>, keys: &str, quoted: bool) -> Vec<impl Iterator<Item = Word<'t>>> {
    if !LENGTHS.contains(&keys.len()) || !keys.bytes().all(|b| b.is_ascii_lowercase()) { return vec![]; }
    let marked = quoted.then(|| format!("{keys}'"));
    [Some(keys), marked.as_deref()].into_iter().flatten().flat_map(|keys| [rows(table.0, keys), rows(table.1, keys)]).collect()
}

/// 打った列の全部を頭の字の並びとして引いた語 (値段の安い順)。quoted: 区切りの ' を打ったか (keys には入れない)
pub fn words<'t>(table: Table<'t>, keys: &str, quoted: bool) -> Vec<Word<'t>> {
    let mut words: Vec<Word> = found(table, keys, quoted).into_iter().flatten().collect();
    words.sort_by(|a, b| a.cost.total_cmp(&b.cost));
    words
}

/// words の 1 つ目
pub fn best<'t>(table: Table<'t>, keys: &str, quoted: bool) -> Option<Word<'t>> {
    found(table, keys, quoted).into_iter().filter_map(|mut rows| rows.next()).min_by(|a, b| a.cost.total_cmp(&b.cost))
}

/// 打った列 (区切りの ' も入った物) の語。候補に並べる数まで。quoted: ' が無くても、打ったときと同じに引く
pub fn typed_words(typed: &str, quoted: bool) -> Vec<Word<'static>> {
    let mut words = words(table(), &typed.replace('\'', ""), quoted || typed.contains('\''));
    words.truncate(KEPT);
    words
}

/// 中国語の候補の 1 ページ目の終わりに並べる、日本の漢字の語の数
const SLOTS: usize = 3;

/// 2026-12-25: 中国語の候補の一覧に、日本の漢字の語を足す。1 番は替えず、頭の 3 つを 1 ページ目の終わりに、残りを、打った列の全部に当たる候補
/// (頭から whole 個) の後ろに置く。押し出した候補は消さない
pub fn placed<T: AsRef<str> + Clone>(list: Vec<T>, whole: usize, kanji: &[T]) -> Vec<T> {
    let mut at = whole.min(super::pinyin::SHOWN - SLOTS);
    if kanji.is_empty() || at == 0 { return list; }
    loop {
        let has = |items: &[T], word: &str| items.iter().any(|item| item.as_ref() == word);
        let mut out = list[..at].to_vec();
        out.extend(kanji.iter().filter(|word| !has(&list[..at], word.as_ref())).take(SLOTS).cloned());
        let front = out.len();
        // 字の多い候補で幅が足りなければ、中国語の候補を減らす
        if at > 1 && super::pinyin::page(&out, 0).end < front {
            at -= 1;
            continue;
        }
        for word in list[at..whole].iter().chain(kanji).chain(&list[whole..]) {
            if !has(&out, word.as_ref()) { out.push(word.clone()); }
        }
        return out;
    }
}

thread_local! {
    /// 左の文で比べて並べた、打った列と語 (列の全体が中国語のとき。note_order)
    static ORDER: std::cell::RefCell<(String, Vec<String>)> = std::cell::RefCell::default();
}

/// 打った列の全体が中国語で、変換キーで候補の一覧にするとき、その列の語を比べた順に並べておく
pub fn note_order(typed: &str, words: Vec<String>) {
    ORDER.set((typed.to_string(), words));
}

/// 打っている間の並び (値段の安い順) に戻す。前に同じ列を変換したときの順を残さない
pub fn forget_order() {
    ORDER.take();
}

/// 打った列の全体が中国語のときの一覧に足す語 (比べてあればその順、無ければ値段の安い順)
pub fn whole_words(typed: &str) -> Vec<String> {
    let noted = ORDER.with_borrow(|(keys, words)| (keys == typed).then(|| words.clone()));
    noted.unwrap_or_else(|| typed_words(typed, false).iter().map(|word| word.text.to_string()).collect())
}

/// 日本の漢字の語が 1 番の範囲の一覧の、日本の漢字の語と中国語の候補の並び: 選んだ語 (頭の chosen 個)・中国語の 1 番 (first)・
/// 1 ページ目の終わりまで日本の漢字の語・ほかの中国語の候補・残りの日本の漢字の語
pub fn led<T: PartialEq>(mut kanji: Vec<T>, chosen: usize, first: Option<T>, chinese: Vec<T>) -> Vec<T> {
    let mut after = kanji.split_off(kanji.len().min(chosen));
    after.retain(|word| Some(word) != first.as_ref());
    // 1 ページ目には、打ったままの英字も入る
    let rest = after.split_off(after.len().min((super::pinyin::SHOWN - 1).saturating_sub(kanji.len() + usize::from(first.is_some()))));
    kanji.into_iter().chain(first).chain(after).chain(chinese).chain(rest).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    /// 並びの全部が合う行だけを、2 つの表を合わせた値段の順に返す。印のある行は ' を打ったときだけ
    #[test]
    fn rows_are_found_by_the_whole_key() {
        let table = Table("# 注\nab\t甲\tこう\t1.00\nabcd\t乙\tおつ\t2.50\nabcd\t丙\tへい\t3.00\nabcde\t丁\tてい\t4.00\nabce'\t戊\tぼ\t5.00\nyk'\t夜空\tよぞら\t8.00\n",
            "# 注\nabcd\t己\tき\t2.70\t\nyk'\t遠客\tえんかく\t7.00\t远客\n");
        let texts = |keys: &str, quoted| words(table, keys, quoted).iter().map(|word| word.text).collect::<String>();
        assert_eq!(["ab", "abcd", "abcde", "abce", "yk", "abc", "a", "z", "Ab", "#"].map(|keys| texts(keys, false)), ["甲", "乙己丙", "丁", "", "", "", "", "", "", ""]);
        assert_eq!(["ab", "abce", "yk", "zz"].map(|keys| texts(keys, true)), ["甲", "戊", "遠客夜空", ""]);
        assert_eq!(words(table, "abcd", false)[0], Word { text: "乙", reading: "おつ", cost: 2.5, simplified: "" });
        assert_eq!(["abcd", "yk", "abc"].map(|keys| best(table, keys, true)), ["abcd", "yk", "abc"].map(|keys| words(table, keys, true).first().copied()));
        assert_eq!(texts("ab", false), words(Table("ab\t甲\tこう\t1", ""), "ab", false)[0].text);
        // 簡体字の形があれば、その次に日本の漢字
        let shown = |keys: &str| words(table, keys, true).iter().flat_map(Word::shown).collect::<Vec<_>>();
        assert_eq!((shown("yk"), shown("abcd")), (vec!["远客", "遠客", "夜空"], vec!["乙", "己", "丙"]));
    }

    /// 拼音の頭の字にならない i・u・v で始まる行は、配る表に無い (英語の i'm・i'd は、2 字でも日本の漢字の語にならない)
    #[test]
    fn no_row_begins_with_a_letter_that_begins_no_syllable() {
        for table in [include_str!("../../../AzooKeyCore/Sources/HaniWordEnglish/Tables/kanji_initials.tsv"), include_str!("../../../AzooKeyCore/Sources/HaniWordEnglish/Tables/kanji_initials_zh.tsv")] {
            assert!(table.lines().count() > 100 && !table.lines().any(|line| line.starts_with(['i', 'u', 'v'])));
        }
    }

    /// 日本の漢字の語が 1 番なら、選んだ語のすぐ後ろに中国語の 1 番、2 ページ目の頭からほかの中国語の候補
    #[test]
    fn chinese_words_follow_the_first_page_of_japanese_ones() {
        let led = |kanji: &str, chosen: usize, first: Option<char>, chinese: &str| super::led(kanji.chars().collect(), chosen, first, chinese.chars().collect()).into_iter().collect::<String>();
        assert_eq!(led("甲乙丙丁戊己庚辛壬癸", 1, Some('一'), "二三"), "甲一乙丙丁戊己庚二三辛壬癸");
        // 簡体字の形で選んだ語は、日本の漢字の形のあと
        assert_eq!(led("甲乙丙丁戊己庚辛壬癸", 2, Some('一'), "二三"), "甲乙一丙丁戊己庚二三辛壬癸");
        // 同じ字の語は 1 つだけ。中国語の候補が無ければ、日本の漢字の語だけの 1 ページ目
        assert_eq!((led("甲乙一丙", 1, Some('一'), "二"), led("甲乙丙丁戊己庚辛壬癸", 1, None, "二")), ("甲一乙丙二".into(), "甲乙丙丁戊己庚辛二壬癸".into()));
        assert_eq!((led("甲", 2, Some('一'), ""), led("", 1, None, "")), ("甲一".into(), String::new()));
    }

    /// 中国語の一覧の頭 6 つのあとに 3 つ、残りは全部に当たる候補の後ろ。少なければその次から。1 番は替えず、押し出した候補も残す
    #[test]
    fn japanese_words_follow_the_first_chinese_ones() {
        let placed = |list: &str, whole: usize, kanji: &str| {
            let split = |text: &str| text.chars().map(String::from).collect::<Vec<_>>();
            super::placed(split(list), whole, &split(kanji)).concat()
        };
        assert_eq!(placed("一二三四五六七八九十", 10, "甲乙丙丁"), "一二三四五六甲乙丙七八九十丁");
        assert_eq!(placed("一二三", 2, "甲乙丙丁"), "一二甲乙丙丁三");
        // 頭の 6 つにある語は足さず、後ろにある語は繰り上げる
        assert_eq!(placed("一二三四五六七八九十", 10, "二七甲乙丙"), "一二三四五六七甲乙八九十丙");
        assert_eq!((placed("一二", 2, ""), placed("", 0, "甲"), placed("一二", 0, "甲")), ("一二".into(), "".into(), "一二".into()));
        // 幅が足りなければ、中国語の候補を減らして 1 ページ目に入れる
        let long: Vec<String> = (0..9).map(|n| format!("{n}{}", "字".repeat(9))).collect();
        let list = super::placed(long, 9, &["甲".to_string(), "乙".to_string()]);
        let page = crate::engine::pinyin::page(&list, 0);
        assert!(list[0].starts_with('0') && list[page.clone()].ends_with(&["甲".to_string(), "乙".to_string()]) && page.len() < 8, "{:?}", &list[page]);
        assert_eq!(list.len(), 11);
    }
}
