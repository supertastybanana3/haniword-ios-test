//! 2027-01-01: 打つ間で見分ける、英単語と日本語の境目 (id + おぼえてる・web + あげた)。
//! 終わりの子音が後ろの母音に取られる短い英単語は、字の並びだけでは見分けられない。境目で手が止まっていれば、そこを手がかりにする。
//! 間だけでは切らない。間は日本語の文の途中にも空くので (1 音の子音と母音の間にも)、知っている英単語がそこで終わり、かつ、全部をかなで読んだ値より
//! 「前 + 英単語 + 後ろ」の値の方が良い所だけで切る。値は settle_vowel_boundary と同じ KanaLattice と、日本語の文の中に英字のまま出る割合
use super::*;

/// 区切りの仕方
#[derive(Clone, Copy, PartialEq)]
enum Mode {
    /// 打っている途中 (segment)
    Typing,
    /// 打っている途中の、変換サーバーへ入れる形 (segment_with_products)
    Products,
    /// 打ち終え (segment_finishing_with_spaces)
    Finishing,
}

/// segment_shown に、間の空いた所 (打った列のバイトの位置。その字の前が空いた。小さい順) の手がかりを足した形
pub fn segment_shown_paused(raw: &str, shown: Option<&ShownPhrase>, pauses: &[usize]) -> Vec<Token> {
    shown.and_then(|shown| held_phrase(raw, shown)).unwrap_or_else(|| split(raw, pauses, Mode::Typing).0)
}

/// segment_shown_with_products の同じ形
pub fn segment_shown_with_products_paused(raw: &str, shown: Option<&ShownPhrase>, pauses: &[usize]) -> (Vec<Token>, Vec<usize>) {
    match shown.and_then(|shown| held_phrase(raw, shown)) {
        Some(tokens) => (tokens, vec![]),
        None => split(raw, pauses, Mode::Products),
    }
}

/// segment_finishing_with_spaces の同じ形
pub fn segment_finishing_paused(raw: &str, pauses: &[usize]) -> (Vec<Token>, Vec<usize>) {
    split(raw, pauses, Mode::Finishing)
}

/// 頭から見て、条件に合った最初の間で切り、前は打ち終えた並びとして、後ろは残りの間を使って区切る
fn split(raw: &str, pauses: &[usize], mode: Mode) -> (Vec<Token>, Vec<usize>) {
    let (tokens, spaces, phrase) = match mode {
        Mode::Typing => (segment(raw), vec![], false),
        Mode::Products => { let (tokens, spaces) = segment_with_products(raw); let product = !spaces.is_empty(); (tokens, spaces, product) }
        Mode::Finishing => { let (tokens, spaces, last) = finishing_phrases(raw); (tokens, spaces, last.is_some()) }
    };
    // 英語の句・製品名として読めた列は、そのまま (語の間の空白を失わない)
    if phrase { return (tokens, spaces); }
    for (k, &at) in pauses.iter().enumerate() {
        let front = front_before(raw, at, &tokens, mode);
        let parted = front.is_none().then(|| english_on_both_sides(&tokens, at)).flatten();
        if front.is_none() && parted.is_none() { continue; }
        let rest: Vec<usize> = pauses[k + 1..].iter().map(|next| next - at).collect();
        let (rear, rear_gaps) = split(&raw[at..], &rest, mode);
        let (mut front, mut gaps) = match (front, parted) {
            (Some(front), _) => front,
            // もう切れていて、後ろが英単語の続きに読めている所 (gps + [age]ta): 後ろだけで読んで日本語から始まるなら、そちらにする
            (None, Some(count)) if rear.first().is_some_and(|token| token.kind == TokenKind::Romaji) =>
                (tokens[..count].to_vec(), spaces.iter().copied().filter(|gap| *gap < at).collect()),
            _ => continue,
        };
        front.extend(rear);
        gaps.extend(rear_gaps.iter().map(|gap| gap + at));
        return (front, gaps);
    }
    (tokens, spaces)
}

/// at で、知っている英単語が終わって、次の英単語が始まっているか。前の区切りの数を返す
fn english_on_both_sides(tokens: &[Token], at: usize) -> Option<usize> {
    let mut to = 0;
    let count = 1 + tokens.iter().position(|token| { to += token.raw.len(); to >= at })?;
    let english = |token: &Token| token.kind == TokenKind::English;
    (to == at && english(&tokens[count - 1]) && known(&tokens[count - 1].raw.to_ascii_lowercase()) && tokens.get(count).is_some_and(english)).then_some(count)
}

/// 間の空いた所 at で切ってよければ、その前の区切り。whole は、切らないときの区切り
fn front_before(raw: &str, at: usize, whole: &[Token], mode: Mode) -> Option<(Vec<Token>, Vec<usize>)> {
    let b = raw.as_bytes();
    if at == 0 || at >= b.len() || !b[at - 1].is_ascii_alphabetic() || !b[at].is_ascii_alphabetic() { return None; }
    // 知っている英単語 (打ちかけも) の途中。どちらでもない英字のまとまり (pcaru) は、読めないので英字にしてあるだけ。
    // もうそこで終わっている英単語があれば (ends はその長さ)、前だけを打ち終えたときの方が長い英単語になるとき (un + written) だけ切る
    let (mut from, mut ends) = (0, 0);
    for token in whole {
        let to = from + token.raw.len();
        if token.kind == TokenKind::English && from < at && at <= to {
            let word = token.raw.to_ascii_lowercase();
            if at == to { ends = word.len(); } else if known(&word) || known_repair_word(&word) || is_word_prefix(&word) { return None; }
        }
        from = to;
    }
    let begin = b[..at].iter().rposition(|c| !c.is_ascii_alphabetic()).map_or(0, |p| p + 1);
    let end = b[at..].iter().position(|c| !c.is_ascii_alphabetic()).map_or(b.len(), |p| at + p);
    let run = raw[begin..end].to_ascii_lowercase();
    let cut = at - begin;
    if !(2..=cut).any(|len| known(&run[cut - len..cut])) { return None; }
    let (mut tokens, mut spaces) = finished_front(&raw[..at], mode);
    let last = tokens.last().filter(|token| token.kind == TokenKind::English).map(|token| token.raw.to_ascii_lowercase());
    let word = match last.filter(|word| word.len() <= cut && word.len() > ends && known(word)) {
        Some(word) => word,
        // 前だけを読んでも英単語にならない所 (asita + web): 子音と母音の間で止まったのなら、3 字からの知っている英単語の終わりとみてよい
        None => {
            if ends > 0 || !inside_mora(run.as_bytes(), cut) { return None; }
            // 語の頭は、前を読んだ区切りの切れ目で、そこから先はかな読み。英単語のまとまりの尻尾 (noticeable + w の blew) は数えない
            let kana = tokens.iter().rev().take_while(|token| token.kind == TokenKind::Romaji);
            let starts: Vec<usize> = kana.scan(0, |sum, token| { *sum += token.raw.len(); Some(*sum) }).collect();
            // 日本語の中に英字のままよく書かれる語だけ。n で終わる語は、「ん」で止まっただけのことがある (hon + iku)
            let plain = |word: &str| !word.ends_with('n') && known(word) && written_in_japanese(word);
            let len = starts.into_iter().rev().find(|len| (3..=cut).contains(len) && plain(&run[cut - len..cut]))?;
            (tokens, spaces) = finished_front(&raw[..at - len], mode);
            tokens.push(Token { raw: raw[at - len..at].to_string(), kind: TokenKind::English });
            run[cut - len..cut].to_string()
        }
    };
    // 止まった所をまたぐ、もっと長い英単語 (wind + ow) がある。打ちかけも。短い略語 (pc + aru の pca) は数えない
    let through = &run[cut - word.len()..];
    if (5.max(word.len() + 1)..=through.len().min(24)).any(|len| is_word(&through[..len])) || (mode != Mode::Finishing && end == b.len() && is_word_prefix(through)) { return None; }
    let open = mode != Mode::Finishing && end == b.len();
    let kana = kana_region_price(&run, 0, run.len(), open);
    // 2027-01-02: っ・てぃ の音の途中で止まった所 (ted + ひべあ) は、その音を含む読みの表も使う。すぐ後ろに長音が続く読みまでは見ない
    // (見ると、英単語 + いー〜 の方が崩れる)
    let kana = KanaLattice::new(&run, 0, run.len(), open).map_or(kana, |lattice| {
        let small_tsu = lattice.with_small_tsu(cut, open).and_then(|found| found.1);
        // 「英字 1 字＋語」の英字の後ろで止まった所 (numadeb + bubunn) も、前の字と合わせた英単語 (deb) とは読まない
        let letter = lattice.with_letter_word(cut, run.as_bytes()[cut - 1], open, b.get(end) == Some(&b'-'));
        kana.min(lattice.with_th_dh(open, false)).min(small_tsu.unwrap_or(i64::MAX)).min(letter.unwrap_or(i64::MAX))
    });
    let parts = kana_region_price(&run, 0, cut - word.len(), false) + word_price(&word) + kana_region_price(&run, cut, run.len(), open);
    (kana > parts).then_some((tokens, spaces))
}

/// 切る所の前を、打ち終えた並びとして区切る
fn finished_front(front: &str, mode: Mode) -> (Vec<Token>, Vec<usize>) {
    match mode {
        _ if front.is_empty() => (vec![], vec![]),
        Mode::Finishing => segment_finishing_with_spaces(front),
        Mode::Typing => (keep_trailing_stray(front, finishing_tokens(front)), vec![]),
        Mode::Products => {
            let (tokens, spaces, _, _) = product_phrases(front, keep_trailing_stray(front, finishing_tokens(front)));
            (tokens, spaces)
        }
    }
}

/// at の前が子音、後ろが母音か y (ローマ字なら 1 音の途中)
fn inside_mora(run: &[u8], at: usize) -> bool {
    !b"aiueo".contains(&run[at - 1]) && b"aiueoy".contains(&run[at])
}

/// そこで手が止まっていれば切ってよい、知っている英単語・略語か
fn known(word: &str) -> bool {
    word.len() >= 2 && !learned_kana(word)
        && (is_word(word) || TWO_LETTER_DP.contains(&word) || short_abbreviation(word) || sorted_table_count(LATIN_JA, word) > 0)
}

/// 英単語の値: 日本語の文の中に英字のまま出る割合 (KanaLattice の値と同じ物差し)。表に無ければ 0.5 回とみる
fn word_price(word: &str) -> i64 {
    const TOTAL: f64 = 7_498_502.0;
    (-100.0 * ((f64::from(sorted_table_count(LATIN_JA, word)) + 0.5) / TOTAL).ln()).round() as i64
}

#[cfg(test)]
mod tests {
    use super::*;

    fn text(tokens: &[Token]) -> String {
        tokens.iter().map(|t| if t.kind == TokenKind::English { format!("[{}]", t.raw) } else { t.raw.clone() }).collect::<Vec<_>>().join("|")
    }

    fn words() {
        set_test_words(&["google", "test", "hello", "windows", "home", "game", "sushi", "python", "ken", "anki", "shop", "check", "think", "github", "youtube", "type", "main", "push", "chat", "two", "able", "tests", "login"]);
    }

    fn finished(line: &str) -> String {
        let (front, rear) = line.split_once(' ').unwrap();
        text(&segment_finishing_paused(&format!("{front}{rear}"), &[front.len()]).0)
    }

    /// 境目で手が止まったら、英単語と日本語に分ける。は・を・が で始まる後ろも
    #[test]
    fn a_pause_after_an_english_word_ends_it() {
        words();
        for (line, expected) in [("web ageta", "[web]|a|ge|ta"), ("git okuru", "[git]|o|ku|ru"), ("usb ireru", "[usb]|i|re|ru"), ("pc aru", "[pc]|a|ru"), ("shop ageta", "[shop]|a|ge|ta"),
            ("web wookuru", "[web]|wo|o|ku|ru"), ("id gaaru", "[id]|ga|a|ru")] {
            assert_eq!(finished(line), expected, "{line}");
            let raw = line.replace(' ', "");
            assert_eq!(text(&segment_finishing_paused(&raw, &[]).0), text(&segment_finishing(&raw)), "{raw}");
            assert_eq!(segment_shown_paused(&raw, None, &[]), segment(&raw), "{raw}");
        }
    }

    /// 日本語の語の途中で手が止まっても、英単語の途中で止まっても、切らない
    #[test]
    fn a_pause_inside_a_word_changes_nothing() {
        words();
        for raw in ["asita", "okasi", "onegai", "itadakimasu", "amedama", "isu", "uwagi", "google", "windows", "kyouhaamega"] {
            for at in 1..raw.len() {
                assert_eq!(segment_finishing_paused(raw, &[at]), segment_finishing_with_spaces(raw), "{raw} {at}");
            }
        }
        // 打ちかけの英単語の途中
        for at in 1..6 { assert_eq!(segment_shown_paused("window", None, &[at]), segment("window"), "{at}"); }
    }

    /// っ・てぃ の音の途中で止まっても、その音を含む日本語の読みの方が良いなら切らない。英単語と日本語に読める列は、今までどおり切る
    #[test]
    fn a_pause_inside_a_small_tsu_or_a_th_sound_is_weighed_with_its_readings() {
        words();
        for (line, expected) in [("bit tirinuru", "bi|t|ti|ri|nu|ru"), ("ted hibea", "te|d|hi|be|a"),
            ("net tawanuma", "[net]|ta|wa|nu|ma"), ("bod hirou", "[bod]|hi|ro|u")] {
            assert_eq!(finished(line), expected, "{line}");
            let (front, rear) = line.split_once(' ').unwrap();
            assert_eq!(text(&segment_shown_paused(&format!("{front}{rear}"), None, &[front.len()])), expected, "{line}");
        }
    }

    /// 間が 2 か所あれば、境目の方だけを使う。切ったあとの後ろの間は、後ろの中の位置で見る
    #[test]
    fn each_pause_is_judged_by_itself() {
        words();
        let raw = "kyouhagitokuru";
        let at = raw.find("okuru").unwrap();
        assert_eq!(text(&segment_finishing_paused(raw, &[2, at]).0), text(&segment_finishing_paused(raw, &[at]).0));
        let twice = "gitokurugitokuru";
        assert_eq!(text(&segment_finishing_paused(twice, &[3, 11]).0), "[git]|o|ku|ru|[git]|o|ku|ru");
        // 文の途中の英単語も。前だけでは英単語に読めない所 (asita + web) は、子音と母音の間で止まったときだけ
        assert_eq!(text(&segment_finishing_paused("asitawebageta", &[8]).0), "a|si|ta|[web]|a|ge|ta");
        assert_eq!(text(&segment_finishing_paused("asitawebageta", &[10]).0), text(&segment_finishing("asitawebageta")));
        // もう切れていて、後ろが英単語 (age) に読めている所は、後ろだけで読み直す
        assert_eq!(text(&segment_finishing_paused("gpsageta", &[3]).0), "[gps]|a|ge|ta");
        // 列の端・範囲の外の位置は見ない
        for at in [0, raw.len(), raw.len() + 3] { assert_eq!(segment_finishing_paused(raw, &[at]), segment_finishing_with_spaces(raw)); }
    }

    /// 書き出し (AZK_PAUSE_PROBE に 1 行 1 入力、入力<TAB>間の空いた位置 (, で区切る)。結果は <path>.out.tsv に 入力<TAB>位置<TAB>途中<TAB>打ち終え<TAB>空白の位置)
    #[test]
    fn pause_probe() {
        let Ok(path) = std::env::var("AZK_PAUSE_PROBE") else { return };
        let mut out = String::new();
        for line in std::fs::read_to_string(&path).unwrap().lines().filter(|l| !l.is_empty()) {
            let (raw, at) = line.split_once('\t').unwrap_or((line, ""));
            let pauses: Vec<usize> = at.split(',').filter_map(|n| n.parse().ok()).collect();
            let (tokens, spaces) = segment_finishing_paused(raw, &pauses);
            out.push_str(&format!("{raw}\t{at}\t{}\t{}\t{spaces:?}\n", text(&segment_shown_paused(raw, None, &pauses)), text(&tokens)));
        }
        std::fs::write(format!("{path}.out.tsv"), out).unwrap();
    }
}
