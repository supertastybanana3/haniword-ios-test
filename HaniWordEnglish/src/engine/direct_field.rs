//! Windows 版の direct_field の差し替え (iPad 版)。
//!
//! Windows 版は、パスワードなど覚えてはいけない欄 (IS_PRIVATE) を TSF から見分けて、学習・ログを書かない。
//! iPad では、パスワードの欄にはほかのアプリのキーボードが出ない (OS が純正に替える) ので、いつも false。

pub fn private_field() -> bool {
    false
}
