"""Windows 版の embedded_shown.rs から、打った列だけから見せる範囲を決める所を切り出す (sync_upstream.sh が呼ぶ)。標準入力から標準出力へ"""
import sys

HEAD = """//! Windows 版の crates/client/src/engine/embedded_shown.rs のうち、打った列だけから見せる範囲を決める所 (入力中の文字列の構造体に触らない所) を写したもの。
//! scripts/sync_upstream.sh が切り出す。ここは手で直さない

use super::auto_english::{SegmentLearning, Token, TokenKind};
use super::embedded::{self, ready};
use super::korean_lane::{self, Lane};
use super::{kanji_initials, pinyin};
use std::cell::RefCell;
use std::collections::HashSet;

"""
# (始まりの見出し, 終わりの手前の見出し)
PARTS = [
    ("/// 打った列の中の範囲と、その見せ方", "/// いまの未確定で、範囲を見分けるか"),
    ("/// 母音の無い列の全体を", "/// 字の並びの中の、英字の並びの (頭, 終わり)"),
    ("/// 範囲の外は split で", "/// 消したあと: 字を消された範囲は"),
]

source = sys.stdin.read()
out = HEAD
for start, end in PARTS:
    for mark in (start, end):
        if source.count(mark) != 1:
            sys.exit(f"embedded_shown.rs の見出しが 1 つではない: {mark}")
    out += source[source.index(start):source.index(end)]
sys.stdout.write(out.rstrip() + "\n")
