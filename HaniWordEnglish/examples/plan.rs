//! 打った文字の列ごとに、iPad 版のキーボードが入力中の文字列をどう入れ直すかを出す (試験でない組み立てで、本物の表を読む)。
//! 使い方: cargo run --example plan -- <表のフォルダ> <打った文字の列>...
//! 1 字ずつ打ったときの途中の形 (english_active を引き継ぐ) と、次候補を押したとき (finishing) の形を出す。
//! かなの表示は Windows 版のローマ字の表 (romaji_style::simulate) で作る目安。

use haniword_english::engine::{auto_english, romaji_style};
use haniword_english::ffi::{insertion_plan, roman_piece_form, Piece};

fn show(pieces: &[Piece], typed: &str) -> String {
    let mut out = String::new();
    for piece in pieces {
        match piece {
            Piece::Direct(text) => out.push_str(text),
            Piece::Roman(text) => out.extend(romaji_style::simulate(text).iter().map(|u| u.kana.clone())),
        }
    }
    if pieces.is_empty() && !typed.is_empty() {
        // 入れ直さないときは、iPad のキーが入れた字のまま (、。ー と設定の形の記号) をローマ字かな変換したもの
        out.extend(romaji_style::simulate(&roman_piece_form(typed)).iter().map(|u| u.kana.clone()));
    }
    out
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let dir = &args[1];
    let c = std::ffi::CString::new(dir.as_str()).unwrap();
    unsafe { haniword_english::ffi::hw_english_init(c.as_ptr(), std::ptr::null(), true) };
    while !haniword_english::ffi::hw_english_ready() {
        std::thread::sleep(std::time::Duration::from_millis(10));
    }
    for typed in &args[2..] {
        // 入力欄の頭から打つ (Windows 版の試験の set_text_before(Some(("", true))) と同じ)
        auto_english::note_commit(None);
        auto_english::set_text_before(Some(("", true)));
        let mut active = false;
        let mut steps = vec![];
        for end in typed.char_indices().map(|(i, c)| i + c.len_utf8()) {
            let prefix = &typed[..end];
            let numbers = haniword_english::ffi::has_number_marks(prefix, None);
            match insertion_plan(prefix, false, active || numbers, None) {
                Some(plan) => {
                    active = plan.english || numbers;
                    steps.push(show(&plan.pieces, prefix));
                }
                None => steps.push(show(&[], prefix)),
            }
        }
        let plan = insertion_plan(typed, true, active || haniword_english::ffi::has_number_marks(typed, None), None);
        let finishing = plan.as_ref().map(|p| show(&p.pieces, typed)).unwrap_or_else(|| show(&[], typed));
        // 大文字小文字のもう一方の形 (候補の一覧の 2〜3 番に出す形。入れた形→もう一方)
        let alternates: Vec<String> = plan.iter().flat_map(|p| p.case_alternates.iter().map(|(a, b)| format!("{a}→{b}"))).collect();
        let alternates = if alternates.is_empty() { String::new() } else { format!("\t[大小] {}", alternates.join(" ")) };
        println!("{typed}\t{}{alternates}\t[次候補] {finishing}", steps.join(" → "));
    }
}
