//! ローマ字の打ち方 (し を si と打つか ci と打つかなど) を、確定のたびに数えて、英字の打ち分けに使うこと。
//! 書く所まで通すので、1 つのプロセスで順に流す (試験は 1 つだけ)

use haniword_english::ffi::*;
use std::ffi::{CStr, CString};
use std::path::PathBuf;

fn c(text: &str) -> CString {
    CString::new(text).unwrap()
}

fn commit(typed: &str, committed: &str, reading: Option<&str>, active: bool, explicit_latin: bool, learn: bool) {
    let (typed, committed, reading) = (c(typed), c(committed), reading.map(c));
    unsafe {
        hw_english_did_commit(typed.as_ptr(), committed.as_ptr(), reading.as_ref().map_or(std::ptr::null(), |r| r.as_ptr()), active, explicit_latin, learn, false);
    }
}

fn english(typed: &str) -> bool {
    let typed = c(typed);
    unsafe {
        let plan = hw_english_plan(typed.as_ptr(), false, false);
        if plan.is_null() {
            return false;
        }
        let text = CStr::from_ptr(plan).to_string_lossy().into_owned();
        hw_english_free(plan);
        text.starts_with("english=1")
    }
}

#[test]
fn commits_are_counted_and_used() {
    let tables = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../AzooKeyCore/Sources/HaniWordEnglish/Tables");
    let dir = std::env::temp_dir().join(format!("haniword_romaji_style_{}", std::process::id()));
    let file = dir.join("romaji_style_stats.json");
    unsafe { hw_english_init(c(tables.to_str().unwrap()).as_ptr(), c(dir.to_str().unwrap()).as_ptr(), true) };
    for _ in 0..600 {
        if hw_english_ready() {
            break;
        }
        std::thread::sleep(std::time::Duration::from_millis(100));
    }
    assert!(hw_english_ready());

    // はじめての人には、かなで読める cinnamon は英字にしない
    assert!(!english("cinnamon"));

    // 数えない確定: 読みを渡さない・利用者の選びでない・英字を選んだ・読みと合わない・覚えない欄
    commit("sinario", "シナリオ", None, false, false, true);
    commit("sinario", "シナリオ", Some("しなりお"), false, false, false);
    commit("cinnamon", "cinnamon", Some("しんなもん"), false, true, true);
    commit("sinario", "シナリオ", Some("しなもの"), false, false, true);
    hw_english_set_private_field(true);
    commit("sinario", "シナリオ", Some("しなりお"), false, false, true);
    hw_english_set_private_field(false);
    assert!(!file.exists());

    // し を si とだけ打つ人には、cinnamon は英字。英字に決まった所 (python) は数えず、そのほかのローマ字だけを数える
    for _ in 0..60 {
        commit("sikasiatarasiisinamono", "しかし新しい品物", Some("しかしあたらしいしなもの"), false, false, true);
        commit("pythondesirabesita", "Pythonで調べした", Some("pythonでしらべした"), true, false, true);
    }
    assert!(file.exists());
    assert!(english("cinnamon"));
    assert!(!english("sinnamon"));

    // ci とも打つ人では、日本語に戻る
    for _ in 0..60 {
        commit("cikaciatarasiicinamono", "しかし新しい品物", Some("しかしあたらしいしなもの"), false, false, true);
    }
    assert!(!english("cinnamon"));
    let _ = std::fs::remove_dir_all(&dir);
}
