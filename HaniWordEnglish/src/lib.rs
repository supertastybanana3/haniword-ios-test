//! HaniWord の英字の打ち分け (iPad 版)。
//!
//! 判定そのものは Windows 版の Rust (upstream/engine、出どころは UPSTREAM.txt) をそのまま使う。
//! この crate が足すのは、Windows でない所の差し替え (shim/shared・debug_log・guard・engine/direct_field・platform) と、
//! キーボードの拡張 (Swift) から呼ぶ C の関数 (ffi) だけ。

pub mod debug_log;
pub mod engine;
pub mod ffi;
pub mod guard;
pub mod lanes;
pub mod platform;
