//! Windows 版の guard (互換の記録 compat_log.txt) の差し替え。iPad 版はファイルに書かず、debug_log に回すだけ

/// 出来事を 1 行記録する (Windows 版は %APPDATA%\HaniWord\compat_log.txt)
pub fn record(event: &str) {
    crate::debug_log::write(event);
}
