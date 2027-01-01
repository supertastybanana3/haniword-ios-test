//! 2026-11-25: 韓国語の 2 ボル式 (두벌식、KS X 5002 の配列) の組み立て。打った英字の列を、ハングルの音節 (完成形) にする。
//!
//! 打った列を毎回頭から組み立て直す (書きかけの状態を持たない)。Backspace は呼ぶ側が打った列の最後の 1 字を消すだけで、字母 1 つずつ戻る
//! (二重の母音・二重の終声も、打った 1 字ずつ戻る)。組み立ての決まり:
//! - 子音 + 母音で音節を始める。母音のあとの子音は、次が母音でなければ終声。次が母音なら次の音節の初声 (終声が次の音節の頭に移る)
//! - 母音 2 つで二重の母音 (ㅗ+ㅏ = ㅘ など 7 つ)、終声 2 つで二重の終声 (ㄱ+ㅅ = ㄳ など 11 個)。二重の終声の 2 つ目も、次が母音なら次の音節へ
//! - 終声になれない子音 (ㄸ・ㅃ・ㅉ) は次の音節の頭へ。母音の前に子音が無ければ母音だけ、母音の続かない子音は子音だけ (互換の字母) で見せる
//! - 配列の英字でない字 (数字・記号・空白) はそのまま出し、そこで音節を切る
//!
//! 大文字の Q W E R T O P は濃音と ㅒ ㅖ (ㅃ ㅉ ㄸ ㄲ ㅆ ㅒ ㅖ)、ほかの大文字は小文字と同じ字母。
//! 字母の並びと音節の番号は Unicode のハングル音節の決まり (U+AC00 + (初声 × 21 + 中声) × 28 + 終声) による

/// 初声 (19)。Unicode のハングル音節の初声の並び
const INITIALS: [char; 19] = ['ㄱ', 'ㄲ', 'ㄴ', 'ㄷ', 'ㄸ', 'ㄹ', 'ㅁ', 'ㅂ', 'ㅃ', 'ㅅ', 'ㅆ', 'ㅇ', 'ㅈ', 'ㅉ', 'ㅊ', 'ㅋ', 'ㅌ', 'ㅍ', 'ㅎ'];
/// 中声 (21)
const VOWELS: [char; 21] = ['ㅏ', 'ㅐ', 'ㅑ', 'ㅒ', 'ㅓ', 'ㅔ', 'ㅕ', 'ㅖ', 'ㅗ', 'ㅘ', 'ㅙ', 'ㅚ', 'ㅛ', 'ㅜ', 'ㅝ', 'ㅞ', 'ㅟ', 'ㅠ', 'ㅡ', 'ㅢ', 'ㅣ'];
/// 終声 (27。番号は 1 から。0 は終声なし)
const FINALS: [char; 27] = ['ㄱ', 'ㄲ', 'ㄳ', 'ㄴ', 'ㄵ', 'ㄶ', 'ㄷ', 'ㄹ', 'ㄺ', 'ㄻ', 'ㄼ', 'ㄽ', 'ㄾ', 'ㄿ', 'ㅀ', 'ㅁ', 'ㅂ', 'ㅄ', 'ㅅ', 'ㅆ', 'ㅇ', 'ㅈ', 'ㅊ', 'ㅋ', 'ㅌ', 'ㅍ', 'ㅎ'];
/// 二重の母音 (前, 後, 合わせた形)
const COMPOUND_VOWELS: [(char, char, char); 7] = [
    ('ㅗ', 'ㅏ', 'ㅘ'), ('ㅗ', 'ㅐ', 'ㅙ'), ('ㅗ', 'ㅣ', 'ㅚ'), ('ㅜ', 'ㅓ', 'ㅝ'), ('ㅜ', 'ㅔ', 'ㅞ'), ('ㅜ', 'ㅣ', 'ㅟ'), ('ㅡ', 'ㅣ', 'ㅢ'),
];
/// 二重の終声 (前, 後, 合わせた形)
const COMPOUND_FINALS: [(char, char, char); 11] = [
    ('ㄱ', 'ㅅ', 'ㄳ'), ('ㄴ', 'ㅈ', 'ㄵ'), ('ㄴ', 'ㅎ', 'ㄶ'), ('ㄹ', 'ㄱ', 'ㄺ'), ('ㄹ', 'ㅁ', 'ㄻ'), ('ㄹ', 'ㅂ', 'ㄼ'),
    ('ㄹ', 'ㅅ', 'ㄽ'), ('ㄹ', 'ㅌ', 'ㄾ'), ('ㄹ', 'ㅍ', 'ㄿ'), ('ㄹ', 'ㅎ', 'ㅀ'), ('ㅂ', 'ㅅ', 'ㅄ'),
];

/// 打った英字 1 字の字母 (互換の字母)。配列に無い字は None
pub fn jamo_for_key(key: char) -> Option<char> {
    Some(match key {
        'Q' => 'ㅃ', 'W' => 'ㅉ', 'E' => 'ㄸ', 'R' => 'ㄲ', 'T' => 'ㅆ', 'O' => 'ㅒ', 'P' => 'ㅖ',
        c if c.is_ascii_uppercase() => return jamo_for_key(c.to_ascii_lowercase()),
        'q' => 'ㅂ', 'w' => 'ㅈ', 'e' => 'ㄷ', 'r' => 'ㄱ', 't' => 'ㅅ', 'y' => 'ㅛ', 'u' => 'ㅕ', 'i' => 'ㅑ', 'o' => 'ㅐ', 'p' => 'ㅔ',
        'a' => 'ㅁ', 's' => 'ㄴ', 'd' => 'ㅇ', 'f' => 'ㄹ', 'g' => 'ㅎ', 'h' => 'ㅗ', 'j' => 'ㅓ', 'k' => 'ㅏ', 'l' => 'ㅣ',
        'z' => 'ㅋ', 'x' => 'ㅌ', 'c' => 'ㅊ', 'v' => 'ㅍ', 'b' => 'ㅠ', 'n' => 'ㅜ', 'm' => 'ㅡ',
        _ => return None,
    })
}

pub fn is_vowel(jamo: char) -> bool {
    VOWELS.contains(&jamo)
}

fn compound(table: &[(char, char, char)], a: char, b: char) -> Option<char> {
    table.iter().find(|(x, y, _)| *x == a && *y == b).map(|(_, _, c)| *c)
}

fn syllable(initial: char, vowel: char, last: Option<char>) -> char {
    let l = INITIALS.iter().position(|&c| c == initial).unwrap() as u32;
    let v = VOWELS.iter().position(|&c| c == vowel).unwrap() as u32;
    let t = last.map_or(0, |f| FINALS.iter().position(|&c| c == f).unwrap() as u32 + 1);
    char::from_u32(0xAC00 + (l * 21 + v) * 28 + t).unwrap()
}

/// 字母の並びを音節に組み立てる (母音の続かない子音・子音の無い母音は互換の字母のまま)
pub fn compose_jamo(jamo: &[char]) -> String {
    let mut out = String::new();
    let n = jamo.len();
    let vowel_at = |i: usize| i < n && is_vowel(jamo[i]);
    let mut i = 0;
    while i < n {
        let initial = (!is_vowel(jamo[i]) && vowel_at(i + 1)).then(|| jamo[i]);
        if !is_vowel(jamo[i]) && initial.is_none() {
            out.push(jamo[i]);
            i += 1;
            continue;
        }
        if initial.is_some() {
            i += 1;
        }
        let mut vowel = jamo[i];
        i += 1;
        if i < n {
            if let Some(c) = compound(&COMPOUND_VOWELS, vowel, jamo[i]) {
                vowel = c;
                i += 1;
            }
        }
        let Some(initial) = initial else {
            out.push(vowel);
            continue;
        };
        // 終声: 次が母音でない子音で、終声になれる字
        let mut last = None;
        if i < n && !is_vowel(jamo[i]) && FINALS.contains(&jamo[i]) && !vowel_at(i + 1) {
            last = Some(jamo[i]);
            i += 1;
            if i < n && !vowel_at(i + 1) {
                if let Some(c) = compound(&COMPOUND_FINALS, last.unwrap(), jamo[i]) {
                    last = Some(c);
                    i += 1;
                }
            }
        }
        out.push(syllable(initial, vowel, last));
    }
    out
}

/// 打った列 (英字・数字・記号) を組み立てる。配列の英字でない字はそのまま出し、そこで音節を切る
pub fn compose(keys: &str) -> String {
    let mut out = String::new();
    let mut run: Vec<char> = vec![];
    for c in keys.chars() {
        match jamo_for_key(c) {
            Some(j) => run.push(j),
            None => {
                out.push_str(&compose_jamo(&run));
                run.clear();
                out.push(c);
            }
        }
    }
    out.push_str(&compose_jamo(&run));
    out
}

/// 2026-12-06 (段 1b): 打った列が 2 ボル式として形が整うか (配列の英字だけで、組み立てて余る字母 (初声のない母音・母音のない子音) が無い)
pub fn well_formed(keys: &str) -> bool {
    !keys.is_empty() && keys.chars().all(|c| jamo_for_key(c).is_some()) && compose(keys).chars().all(is_syllable)
}

fn is_syllable(c: char) -> bool {
    ('\u{AC00}'..='\u{D7A3}').contains(&c)
}

/// 組み立てた音節 (字母だけでない) があるか
pub fn has_syllable(text: &str) -> bool {
    text.chars().any(is_syllable)
}

/// 同じ字の並び (zzz) か (2 打以上)
pub fn one_key(keys: &str) -> bool {
    keys.len() >= 2 && keys.bytes().all(|b| b == keys.as_bytes()[0])
}

/// 2026-12-24 (作者の決め): 変換キーで韓国語として読む形。全部が音節に組み立つ列と、チャットで使う字母だけの列: 同じ字母の並び (ㅋㅋㅋ・ㅠㅠ)・
/// 字母の子音が並んだだけの列 (ㅇㅋ・ㅋㅋㅎㅎ。違う字母は 4 つまで)・音節の後ろに同じ字母が 2 つ以上 (안녕ㅋㅋ)。自動の見分け (auto_verdict) の守りは当てない
pub fn offered(keys: &str) -> Option<String> {
    if keys.is_empty() || !keys.chars().all(|c| jamo_for_key(c).is_some() && (c.is_ascii_lowercase() || "QWERTOP".contains(c))) {
        return None;
    }
    let text = compose(keys);
    let syllables = text.chars().take_while(|&c| is_syllable(c)).count();
    let tail: Vec<char> = text.chars().skip(syllables).collect();
    let same = tail.windows(2).all(|pair| pair[0] == pair[1]);
    let turns = tail.windows(2).filter(|pair| pair[0] != pair[1]).count();
    let fits = tail.is_empty() || (same && (syllables == 0 || tail.len() >= 2)) || (syllables == 0 && turns <= 3 && !tail.iter().any(|&c| is_vowel(c) || is_syllable(c)));
    fits.then_some(text)
}

/// 2026-12-06 (段 1b の案。probe/korean/out/overlap.md の数から): 自動の見分けで韓国語とみる並びか。3 打鍵以上・2 ボル式として整う・
/// ローマ字として読めない (日本語の打鍵はローマ字として読めるので、日本語の文には当たらない)・英字の表の語でない (英字が勝つ)。
/// ローマ字として読めるか・英字の表の語かは呼ぶ側 (auto_english) が決める。韓国語がオンのときだけ呼ぶ
pub fn auto_korean(keys: &str, romaji_readable: bool, english_word: bool) -> bool {
    keys.chars().count() >= 3 && !romaji_readable && !english_word && well_formed(keys)
}

/// 2026-12-18 (韓国語の自動の見分け): 打った列の見分けの結果。韓国語でないときは、最初に当たった守り (並びは auto_verdict の順)
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum AutoVerdict {
    Korean,
    /// 配列の英字だけの列でない (数字・記号・空白・かなを含む)
    NotLetters,
    /// 韓国語の大文字 (Q W E R T O P) でない大文字を含む (はっきり英字と示した形)
    OtherCapital,
    /// 3 打鍵より短い
    Short,
    /// 2 ボル式として整わない (余る字母がある)
    NotWellFormed,
    /// 1 音節 (so・go・to のような短い語は自動にしない)
    OneSyllable,
    /// ローマ字として読める (終わりの打ちかけ (n・子音 1 つなど) も読めるとみる)
    Readable,
    /// 英字の表の語 (大文字小文字を区別しない)
    EnglishWord,
    /// 打ち終えの区切りで英字の語を含む (英語の句・製品名・語の続き)
    EnglishPhrase,
    /// 1 打鍵直すとローマ字として読める (日本語の打ち間違いとみる)
    NearReadable,
    /// この IME の間に、自動の韓国語を確定の直後に戻した列
    Declined,
}

thread_local! {
    /// 2026-12-18: 自動で韓国語にした確定を、直後の Backspace で戻した列 (この IME の間は同じ列を自動にしない。ファイルには書かない)
    static DECLINED: std::cell::RefCell<std::collections::HashSet<String>> = std::cell::RefCell::new(std::collections::HashSet::new());
}

/// 2026-12-18: 自動の韓国語を戻した列を覚える (この IME の間だけ)
pub fn decline_auto(keys: &str) {
    DECLINED.with(|d| d.borrow_mut().insert(keys.to_string()));
}

/// 2026-12-18 (韓国語の自動の見分け、0.2.0。考え方は probe/korean/a_auto_wiring_1218.md): 打った列 (かなの書きかけの全体) が韓国語の語とみられるか。
/// 守りは安い順に、配列の英字だけ・ほかの大文字なし・3 打鍵以上・2 ボル式として整う・2 音節以上・ローマ字として読めない・英字の表の語でない・
/// 打ち終えの区切りに英字の語が無い・1 打鍵直してもローマ字として読めない。韓国語がオンか・欄・中国語の自動が先かは呼ぶ側 (composition の korean_auto)
pub fn auto_verdict(keys: &str) -> AutoVerdict {
    use AutoVerdict as V;
    if keys.is_empty() || !keys.chars().all(|c| jamo_for_key(c).is_some()) {
        return V::NotLetters;
    }
    if keys.chars().any(|c| c.is_ascii_uppercase() && !"QWERTOP".contains(c)) {
        return V::OtherCapital;
    }
    if keys.len() < 3 {
        return V::Short;
    }
    if !well_formed(keys) {
        return V::NotWellFormed;
    }
    if compose(keys).chars().count() < 2 {
        return V::OneSyllable;
    }
    let lower = keys.to_ascii_lowercase();
    if readable_with_tail(&lower) {
        return V::Readable;
    }
    if super::auto_english::english_table_word(keys) || super::auto_english::latin_before_lanes(keys) {
        return V::EnglishWord;
    }
    // 打ち終えの区切りが英語の句の空白を入れるか、表の英単語を区切り出すなら英字 (読めない並びを丸ごと英字にしただけの区切りは見ない)
    let (tokens, spaces) = super::auto_english::segment_finishing_with_spaces(keys);
    if !spaces.is_empty()
        || tokens.iter().any(|t| t.kind == super::auto_english::TokenKind::English && super::auto_english::english_table_word(&t.raw)) {
        return V::EnglishPhrase;
    }
    if near_readable(&lower) {
        return V::NearReadable;
    }
    if DECLINED.with(|d| d.borrow().contains(keys)) {
        return V::Declined;
    }
    V::Korean
}

/// 打った列の全部が、韓国語の字 2 つ以上に組み上がるか (終わりの字は打ちかけでもよい)
pub fn composes(keys: &str) -> bool {
    let shown: Vec<char> = compose(keys).chars().collect();
    let syllable = |c: &char| ('\u{AC00}'..='\u{D7A3}').contains(c);
    shown.len() >= 2 && shown.split_last().is_some_and(|(_, head)| head.iter().all(syllable))
}

/// ローマ字として読めるか。終わりの 1〜3 字は、表の綴りの頭なら打ちかけとして読めるとみる (頭の残りは読めること)
fn readable_with_tail(lower: &str) -> bool {
    use super::pinyin::romaji_readable;
    if romaji_readable(lower) {
        return true;
    }
    (1..=3).any(|j| j < lower.len() && romaji_readable(&lower[..lower.len() - j]) && romaji_key_prefix(&lower[lower.len() - j..]))
}

/// 表のかなになる綴りの頭か (pinyin::romaji_readable と同じ綴りの集まり)
pub(super) fn romaji_key_prefix(tail: &str) -> bool {
    super::romaji_table::ROMAJI_TABLE.iter().any(|(key, kana)| {
        key.starts_with(tail) && key.bytes().all(|b| b.is_ascii_lowercase())
            && kana.chars().all(|c| ('\u{3041}'..='\u{309F}').contains(&c) || c == 'ー')
    })
}

/// 1 打鍵の直し (1 字の抜け・足し・置き換え・隣どうしの入れ替え) のどれかで、ローマ字として読めるようになるか
fn near_readable(lower: &str) -> bool {
    fn readable(buf: &[u8]) -> bool {
        !buf.is_empty() && std::str::from_utf8(buf).is_ok_and(readable_with_tail)
    }
    let b = lower.as_bytes();
    let n = b.len();
    let mut buf: Vec<u8> = Vec::with_capacity(n + 1);
    for i in 0..n {
        buf.clear();
        buf.extend_from_slice(&b[..i]);
        buf.extend_from_slice(&b[i + 1..]);
        if readable(&buf) {
            return true;
        }
        for c in b'a'..=b'z' {
            if c == b[i] {
                continue;
            }
            buf.clear();
            buf.extend_from_slice(b);
            buf[i] = c;
            if readable(&buf) {
                return true;
            }
        }
        if i + 1 < n && b[i] != b[i + 1] {
            buf.clear();
            buf.extend_from_slice(b);
            buf.swap(i, i + 1);
            if readable(&buf) {
                return true;
            }
        }
    }
    for i in 0..=n {
        for c in b'a'..=b'z' {
            buf.clear();
            buf.extend_from_slice(&b[..i]);
            buf.push(c);
            buf.extend_from_slice(&b[i..]);
            if readable(&buf) {
                return true;
            }
        }
    }
    false
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn words_compose_into_syllables() {
        for (keys, want) in [
            ("dkssud", "안녕"), ("dkssudgktpdy", "안녕하세요"), ("gksrmf", "한글"), ("rkatk", "감사"), ("rhdqn", "공부"),
            // 二重の母音・濃音 (Shift)
            ("dhkd", "왕"), ("dmlfh", "의로"), ("Tkd", "쌍"), ("Rk", "까"), ("Ek", "따"), ("dPq", "옙"), ("dO", "얘"),
            // 二重の終声と、次が母音なら 2 つ目が次の音節の頭へ
            ("rkqt", "값"), ("rkqtdl", "값이"), ("dlfrdj", "읽어"), ("dlfrek", "읽다"), ("akfgks", "말한"), ("dksgek", "않다"),
            // 終声が次の音節の頭へ
            ("rkdmf", "가을"), ("ekfk", "다라"),
        ] {
            assert_eq!(compose(keys), want, "{keys}");
        }
    }

    #[test]
    fn lone_jamo_and_other_characters() {
        assert_eq!(compose("r"), "ㄱ");
        assert_eq!(compose("k"), "ㅏ");
        assert_eq!(compose("rr"), "ㄱㄱ");
        assert_eq!(compose("hk"), "ㅘ");
        // 終声になれない ㄸ は次の頭 (母音が無ければ字母のまま)
        assert_eq!(compose("gkE"), "하ㄸ");
        assert_eq!(compose("gkEk"), "하따");
        // 大文字の Shift の要らない字は小文字と同じ
        assert_eq!(compose("Dkssud"), "안녕");
        // 数字・記号・空白はそのまま、そこで音節を切る
        assert_eq!(compose("dkssud, rhdqn 2"), "안녕, 공부 2");
        assert_eq!(compose(""), "");
    }

    /// 2026-12-18: 自動の見分けの守り (自作の語)。英字の表は試験の表 (どの試験とも同じ一覧)
    #[test]
    fn the_auto_verdict_guards() {
        super::super::auto_english::set_test_words(&["google", "test", "hello", "windows", "home", "game", "sushi", "python", "ken", "anki", "shop", "check", "think", "github", "youtube", "type", "main", "push", "chat", "two", "able", "tests", "login"]);
        use AutoVerdict as V;
        // 2 音節以上で、ローマ字として読めず、1 打鍵直しても読めない列は韓国語
        for (keys, want) in [("dkssudgktpdy", "안녕하세요"), ("rkatkgkqslek", "감사합니다"), ("gksrmf", "한글"), ("rhdqn", "공부"), ("tkfkd", "사랑"), ("gkrry", "학교")] {
            assert_eq!(auto_verdict(keys), V::Korean, "{keys}");
            assert_eq!(compose(keys), want);
        }
        assert_eq!(auto_verdict("gksrmf1"), V::NotLetters);
        assert_eq!(auto_verdict("gks rmf"), V::NotLetters);
        assert_eq!(auto_verdict("Gksrmf"), V::OtherCapital);
        assert_eq!(auto_verdict("dk"), V::Short);
        assert_eq!(auto_verdict("rrrk"), V::NotWellFormed);
        assert_eq!(auto_verdict("Tkd"), V::OneSyllable);
        // ローマ字として読める (する)
        assert_eq!(auto_verdict("suru"), V::Readable);
        // 1 字直すと読める (日本語の打ち間違いとみる)
        assert_eq!(auto_verdict("gksi"), V::NearReadable);
        // 戻した列は、この IME の間は自動にしない
        decline_auto("tkfkd");
        assert_eq!(auto_verdict("tkfkd"), V::Declined);
        assert_eq!(auto_verdict("rhdqn"), V::Korean);
    }

    /// 2026-12-18 (韓国語の自動の見分け、段 1 の測り): AZK_KOREAN_AUTO_PROBE に 1 行 1 入力 (印<TAB>打った列) を渡したときだけ、見分けの結果を
    /// <path>.out.tsv に 印<TAB>打った列<TAB>結果<TAB>組んだ字<TAB>見分けにかかった時間 (マイクロ秒) で書く。英字の表は AZK_WORDS_DIR (配る表)
    #[test]
    fn korean_auto_probe() {
        let Ok(path) = std::env::var("AZK_KOREAN_AUTO_PROBE") else { return };
        let mut out = String::new();
        for line in std::fs::read_to_string(&path).unwrap().lines() {
            let Some((tag, keys)) = line.split_once('\t') else { continue };
            let start = std::time::Instant::now();
            let verdict = auto_verdict(keys);
            let micros = start.elapsed().as_micros();
            out.push_str(&format!("{tag}\t{keys}\t{verdict:?}\t{}\t{micros}\n", compose(keys)));
        }
        std::fs::write(format!("{path}.out.tsv"), out).unwrap();
    }

    /// 打った列の最後の 1 字を消すと、字母 1 つずつ戻る (二重の母音・二重の終声・頭へ移った終声も)
    #[test]
    fn backspace_removes_one_jamo() {
        let keys = "dlfrdj";
        let shown: Vec<String> = (0..=keys.len()).rev().map(|k| compose(&keys[..k])).collect();
        assert_eq!(shown, ["읽어", "읽ㅇ", "읽", "일", "이", "ㅇ", ""]);
        let keys = "dhk";
        assert_eq!((compose(keys), compose(&keys[..2])), ("와".to_string(), "오".to_string()));
    }

    /// 2026-12-24: 変換キーで読む列。余る字母のある列・ほかの大文字のある列は読まない
    #[test]
    fn the_convert_key_reads_syllables_and_chat_jamo() {
        for (keys, text) in [("dkssud", "안녕"), ("so", "내"), ("Rk", "까"), ("zzz", "ㅋㅋㅋ"), ("bb", "ㅠㅠ"), ("dz", "ㅇㅋ"), ("z", "ㅋ"), ("dkssudzz", "안녕ㅋㅋ"), ("zzzgg", "ㅋㅋㅋㅎㅎ"), ("dwse", "ㅇㅈㄴㄷ")] {
            assert_eq!(offered(keys).as_deref(), Some(text), "{keys}");
        }
        for keys in ["", "hello", "dkssudz", "with me", "Dkssud", "pdf", "kyou", "zzhk1", "dwser"] {
            assert_eq!(offered(keys), None, "{keys}");
        }
    }

    #[test]
    fn every_key_of_the_layout_maps() {
        for c in ('a'..='z').chain('A'..='Z') {
            assert!(jamo_for_key(c).is_some(), "{c}");
        }
        assert_eq!(jamo_for_key('1'), None);
        assert_eq!(jamo_for_key('-'), None);
        // 字母の表と、組み立てた音節の範囲
        let all: String = (0..19).flat_map(|l| (0..21).map(move |v| (l, v))).map(|(l, v)| syllable(INITIALS[l], VOWELS[v], None)).collect();
        assert_eq!(all.chars().next(), Some('가'));
        assert_eq!(all.chars().last(), Some('히'));
        assert_eq!(syllable('ㅎ', 'ㅣ', Some('ㅎ')), '힣');
    }

    /// 2026-12-06 (段 1b): 形が整うか・自動の見分けの線 (自作の語)
    #[test]
    fn well_formed_runs_and_the_auto_rule() {
        assert!(well_formed("dkssud") && well_formed("dks") && well_formed("Tkd"));
        // 余る字母 (母音のない子音・初声のない母音) があれば整わない。配列の外の字 (数字) も
        assert!(!well_formed("rrr") && !well_formed("kkk") && !well_formed("dkssu1") && !well_formed(""));
        // 3 打鍵以上・ローマ字として読めない・英字の表の語でない
        assert!(auto_korean("dkssud", false, false));
        assert!(!auto_korean("dk", false, false));
        assert!(!auto_korean("dkssud", true, false));
        assert!(!auto_korean("dkssud", false, true));
        assert!(!auto_korean("rrr", false, false));
    }
}
