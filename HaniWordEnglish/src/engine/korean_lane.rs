//! Windows 版の korean_lane (中国語・韓国語を使うかの設定と、レーンのキー) の、設定の所だけを iPad 版の形にしたもの。
//! 右 Alt は無いので、レーンは持たない。オンかどうかはキーボードの側が hw_lanes_set で渡す

use super::embedded::pause::Limits;
use std::sync::atomic::{AtomicBool, Ordering};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Lane {
    /// 韓国語の 2 ボル式
    Korean,
    /// 中国語の拼音・簡拼
    Chinese,
}

static KOREAN: AtomicBool = AtomicBool::new(false);
static CHINESE: AtomicBool = AtomicBool::new(false);

pub fn set_lanes(korean: bool, chinese: bool) {
    KOREAN.store(korean, Ordering::Release);
    CHINESE.store(chinese, Ordering::Release);
}

pub fn lane_enabled(lane: Lane) -> bool {
    match lane {
        Lane::Korean => KOREAN.load(Ordering::Acquire),
        Lane::Chinese => CHINESE.load(Ordering::Acquire),
    }
}

/// どれかの言語を使うか
pub fn enabled() -> bool {
    lane_enabled(Lane::Korean) || lane_enabled(Lane::Chinese)
}

// 細かな設定は、Windows 版の初期値
/// 母音の無い並びで中国語を優先
pub fn chinese_first() -> bool { false }
/// 日本語の文の中で、' を入れて頭の字だけを打った語は、日本の漢字の語を中国語より先に
pub fn kanji_first() -> bool { true }
/// 自動で中国語にするのは全拼だけ
pub fn full_pinyin_only() -> bool { false }
/// 中国語の打ちかけの区切りを空白で見せる (偽なら ')
pub fn spaced_pinyin() -> bool { false }
/// 打つ間は使わない
pub fn pauses() -> bool { false }
pub fn pause_limits() -> Limits { Limits::default() }

/// 候補を選ぶ動き
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Move {
    Left,
    Right,
    NextPage,
    PreviousPage,
}

/// レーンの中で受けるキー (pinyin.rs の step が読む。iPad 版ではレーンを使わないので呼ばない)
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Key {
    Char(char),
    Space,
    Convert { back: bool },
    Enter,
    Backspace,
    Escape,
    Move(Move),
    Other,
}

#[cfg(test)]
pub fn set_lanes_for_tests(korean: bool, chinese: bool, _ralt: bool) { set_lanes(korean, chinese); }
