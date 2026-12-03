//! Windows でない所の置き場 (iPad 版)。表のフォルダはキーボードの拡張の bundle の中、書くフォルダは拡張が渡したもの。

use std::path::PathBuf;
use std::sync::Mutex;

static RESOURCE_DIR: Mutex<Option<PathBuf>> = Mutex::new(None);

/// 表 (english_*.txt など) を置いたフォルダ。Windows 版の DLL の隣 (auto_english::dll_dir) にあたる
pub fn resource_dir() -> Option<PathBuf> {
    RESOURCE_DIR.lock().unwrap_or_else(|e| e.into_inner()).clone()
}

pub fn set_resource_dir(dir: Option<PathBuf>) {
    *RESOURCE_DIR.lock().unwrap_or_else(|e| e.into_inner()) = dir;
}
