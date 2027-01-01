//! 2026-12-24 (作者の決め): 変換キーで、打った列を韓国語 (2 ボル式)・中国語 (拼音・簡拼) としても読む。どちらかの言語がオンの人だけ。
//! 変換キーを押したことを利用者の印とみて、Space の自動の見分け (hangul::auto_verdict・pinyin::auto_choice) の守り (短い列・打ち間違いに近い列など) は当てない。
//!
//! - 日本語のローマ字としても読める列 (so・nihao) と 1 打の列: 1 番は日本語のまま、韓国語・中国語は 4 番目から
//! - 英単語でもある列 (song・with): 1 番は英字のまま、韓国語・中国語は 2 番目から
//! - ほかの列: 韓国語・中国語が 1 番、打ったままの英字がその次
//! - 両方の言語に読める列は、語の回数の割合の高い方が先
//! - 一度選んで確定した列は覚え (auto_english::learned_lane)、次からは 1 段前に出す。日本語としても英単語としても読めない列なら、Space の自動の見分けにも効く
use super::korean_lane::{lane_enabled, Lane};
use super::{auto_english, hangul, pinyin};

/// 一覧の中の置き場
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Place {
    First,
    Second,
    Fourth,
}

/// 打った列の、韓国語・中国語の読み
#[derive(Debug, Clone, PartialEq)]
pub struct Offer {
    pub typed: String,
    pub place: Place,
    /// 英単語とみる列か
    pub english: bool,
    /// 言語ごとの 1 番 (words の頭の 1〜2 個)。残りは中国語のほかの候補と、中国語にも読める列の字母だけの並び (zgr の ㅋㅎㄱ)
    pub heads: usize,
    pub words: Vec<(String, Lane)>,
    /// 2026-12-24: かなの入力の中で自動で見分けた範囲の文節 (embedded_shown)。変換キーで足した物なら偽
    pub automatic: bool,
    /// 範囲の終わりが違う候補と、その終わり (打った列の中の位置)。選んだら範囲もそこまでにする (embedded_shown::ends)
    pub ends: Vec<(String, usize)>,
}

impl Offer {
    /// 言語ごとの 1 番に、語の表の語があるか (日本語のローマ字としても読める列の中国語は、いつも語)
    pub fn known(&self) -> bool {
        self.words[..self.heads].iter().any(|(word, lane)| *lane == Lane::Chinese || korean_count(korean_words(), word).is_some())
    }

    /// この読みの中の字なら、その言語
    pub fn lane_of(&self, text: &str) -> Option<Lane> {
        self.words.iter().find(|(word, _)| word == text).map(|(_, lane)| *lane)
    }
}

/// 一覧に足す中国語の候補の数 (1 ページに、ほかの候補の場所も残す)
const CHINESE_WORDS: usize = 6;
/// 韓国語の語の表 (ko_words.tsv) の、数えた語ののべ
const KOREAN_TOTAL: f64 = 11_880_346.0;

/// 打った列の読み。どちらの言語にも読めなければ words は空
pub fn offer(typed: &str) -> Offer {
    let lower = typed.to_ascii_lowercase();
    let one = typed.chars().count() == 1;
    let chinese_on = lane_enabled(Lane::Chinese);
    let automatic = chinese_on && !pinyin::auto_full_candidates(pinyin::table(), typed, 1).is_empty();
    let japanese = one || (pinyin::romaji_readable(&lower) && !automatic);
    let korean = lane_enabled(Lane::Korean).then(|| hangul::offered(typed)).flatten()
        // 字母だけの列は、日本語としても読めるなら同じ字の並び (ㅋㅋ) だけ
        // 日本語としても読める列では、語の表に無い音の並びは出さない (表が無いときは絞らない)
        .filter(|text| !japanese || one || hangul::one_key(typed) || (hangul::has_syllable(text) && {
            let table = korean_words();
            table.is_empty() || korean_count(table, text).is_some()
        }));
    let (chinese, chinese_share) = if chinese_on { pinyin::offered(typed, japanese, CHINESE_WORDS) } else { (vec![], 0.0) };
    let english = !japanese && english(typed, &lower);
    let mut place = if japanese { Place::Fourth } else if english { Place::Second } else { Place::First };

    let learned = auto_english::learned_lane(typed);
    if learned.is_some_and(lane_enabled) && !one {
        place = if place == Place::Fourth { Place::Second } else { Place::First };
    }
    let mut words: Vec<(String, Lane)> = vec![];
    let mut heads = 0;
    let mut chinese = chinese.into_iter().map(|word| (word, Lane::Chinese));
    if let Some(text) = korean {
        let korean_first = match learned {
            Some(lane) if lane_enabled(lane) => lane == Lane::Korean,
            // 同じ字母を 3 つ以上続けた列 (ㅋㅋㅋ・ㅠㅠㅠ) は韓国語
            _ => (typed.len() >= 3 && hangul::one_key(typed)) || korean_share(&text) > chinese_share,
        };
        if !korean_first {
            words.extend(chinese.next());
        }
        let jamo = !words.is_empty() && !hangul::has_syllable(&text) && !hangul::one_key(typed);
        words.push((text, Lane::Korean));
        heads = words.len() - usize::from(jamo);
    }
    if words.len() < 2 {
        words.extend(chinese.next());
        heads = words.len();
    }
    words.extend(chinese);
    Offer { typed: typed.to_string(), place, english, heads, words, automatic: false, ends: vec![] }
}

/// 覚えた言語を、Space の自動の見分けにも使ってよい列か (日本語のローマ字としても英単語としても読めない列だけ)
pub fn automatic_when_learned(typed: &str) -> bool {
    let lower = typed.to_ascii_lowercase();
    typed.len() >= 2 && !pinyin::romaji_readable(&lower) && !english(typed, &lower)
}

/// 英単語とみる列か。母音の無い列は auto_english::known_latin (pdf・cmd。rm・th は違う)、ほかの列は Space の自動の見分けと同じ
/// (auto_english::english_over_pinyin)。中国語・韓国語より英字を先にする一覧の並び (nhk) と、空白なしの英語の句 (changename)・縮約 (it's) も
fn english(typed: &str, lower: &str) -> bool {
    if let Some((left, right)) = lower.split_once('\'') {
        return ["s", "t", "re", "ll", "ve", "d", "m"].contains(&right) && (auto_english::english_table_word(left) || (right == "t" && left.ends_with('n')));
    }
    let word = if pinyin::vowelless(lower) { auto_english::known_latin(lower) } else { auto_english::english_over_pinyin(lower) };
    word || auto_english::latin_before_lanes(lower) || (typed != lower && (auto_english::english_table_word(lower) || auto_english::english_name_case(lower).is_some()))
        || !auto_english::segment_finishing_with_spaces(typed).1.is_empty()
}

/// 韓国語の語の、回数の割合。表に無い語は、表のどの語よりも低い値。字母だけの列は 0 (同じように読める中国語が先)
fn korean_share(text: &str) -> f64 {
    if !hangul::has_syllable(text) {
        return 0.0;
    }
    (korean_count(korean_words(), text).unwrap_or(0) as f64 + 0.5) / KOREAN_TOTAL
}

/// 表 (語<TAB>回数、# の行は注釈) の語の回数。引くのは両方の言語に読める列だけなので、並べ直さずに頭から探す
fn korean_count(table: &str, word: &str) -> Option<u64> {
    table.match_indices(word).find_map(|(at, _)| {
        let rest = &table[at + word.len()..];
        (table[..at].ends_with('\n') && rest.starts_with('\t')).then(|| rest[1..].lines().next()?.trim().parse().ok())?
    })
}

/// IME 本体の隣の ko_words.tsv。無ければ空 (両方に読める列は中国語が先になる)
fn korean_words() -> &'static str {
    static WORDS: std::sync::OnceLock<&'static str> = std::sync::OnceLock::new();
    WORDS.get_or_init(|| {
        auto_english::words_dir().and_then(|dir| super::next_word::map_file(&dir.join("ko_words.tsv")))
            .and_then(|bytes| std::str::from_utf8(bytes).ok()).unwrap_or_default()
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::engine::korean_lane::set_lanes_for_tests;

    #[test]
    fn korean_words_are_found_by_whole_lines() {
        let table = "# 注釈\n수\t59376\n한국\t120\n한국어\t30\n";
        assert_eq!(korean_count(table, "한국"), Some(120));
        assert_eq!(korean_count(table, "한국어"), Some(30));
        assert_eq!(korean_count(table, "국"), None);
        assert_eq!(korean_count("", "수"), None);
    }

    /// どちらの言語もオフなら、どの列にも読みを足さない
    #[test]
    fn nothing_is_offered_while_both_languages_are_off() {
        set_lanes_for_tests(false, false, false);
        for typed in ["dkssud", "nihao", "zzz", "so", "zgr"] {
            assert!(offer(typed).words.is_empty(), "{typed}");
        }
    }

    /// 2026-12-24 (手動、窓なし): 列ごとの置き場と読み。set AZK_OFFER_IN=<1 行 1 列の一覧>・AZK_OFFER_OUT=<出力>・AZK_OFFER_LANES=ko,zh & <試験の exe> lane_offer_probe --ignored
    #[test]
    #[ignore = "probe: reads a list of key runs"]
    fn lane_offer_probe() {
        let lanes = std::env::var("AZK_OFFER_LANES").unwrap_or_else(|_| "ko,zh".into());
        set_lanes_for_tests(lanes.contains("ko"), lanes.contains("zh"), false);
        let list = std::fs::read_to_string(std::env::var("AZK_OFFER_IN").unwrap()).unwrap();
        let mut out = String::new();
        for typed in list.lines() {
            let offer = offer(typed);
            let words: Vec<&str> = offer.words.iter().map(|(word, _)| word.as_str()).collect();
            out += &format!("{typed}\t{:?}\t{}\t{}\n", offer.place, offer.heads, words.join(" "));
        }
        std::fs::write(std::env::var("AZK_OFFER_OUT").unwrap(), out).unwrap();
    }
}
