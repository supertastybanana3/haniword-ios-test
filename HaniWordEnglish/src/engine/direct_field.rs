//! Windows 版の direct_field の差し替え (iPad 版)。
//!
//! Windows 版は、パスワードなど覚えてはいけない欄 (IS_PRIVATE) を TSF から見分けて、学習・ログを書かない。
//! iPad では、パスワードの欄 (secureTextEntry) にはほかのアプリのキーボードが出ない (OS が純正に替える)。
//! それ以外で覚えない欄 (ユーザー名・ワンタイムコードなど、入力欄の種類 textContentType で見分ける) はキーボードが
//! hw_english_set_private_field で知らせる。

use std::sync::atomic::{AtomicBool, Ordering};

static PRIVATE_FIELD: AtomicBool = AtomicBool::new(false);

pub fn private_field() -> bool {
    PRIVATE_FIELD.load(Ordering::Relaxed)
}

pub fn set_private_field(on: bool) {
    PRIVATE_FIELD.store(on, Ordering::Relaxed);
}
