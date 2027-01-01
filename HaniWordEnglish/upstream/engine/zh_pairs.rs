//! 2026-12-24: 中国語の隣どうしの語の表 (zh_pairs.bin。FineWeb-2 から数えた、許諾は DATA_LICENSES.md。形と作り方は tools/zh_pinyin/pairs)。
//! 文 (pinyin::sentences) で、同じ音の語 (在・再、他・她) や、簡拼で同じ頭の字の語 (很好・呵呵) を前後の語で選び分けるのに使う。
//!
//! - 表には、見込みより多く続けて出る 2 語の組だけが、16 段の点で入っている。語の字は持たず、組の印 (20 ビット) で引く
//!   (無い組を有ると取り違えるのは 1 回の引きで約 0.0007%。12 ビットの表では 0.2% で、1 文に千回以上引くので、下雪吗 が 下雪马 になっていた)
//! - ファイルは写像して使い、アプリの間で分け合う。表が無い・形が合わないときは None で、pinyin.rs は表を使わない引きのまま

/// 点の 1 段の大きさ (実際の回数と見込みの回数の比の対数)
const STEP: f64 = 0.8;
/// 表の点を、語の回数の割合の対数に足すときの重み (全拼。簡拼・混ぜ打ちでは pinyin::sentences がこれで割り、重みなしで足す)
pub const WEIGHT: f64 = 0.7;
/// 使う段の上限 (印が 20 ビットの表では、上限なしの 15 でも当たりは同じ)
const TOP: u32 = 8;
/// 1 組に足す点のいちばん大きい値
pub const MOST: f64 = WEIGHT * STEP * (TOP as f64 + 0.5);
/// 表に無い組に足す点
const ABSENT: f64 = -0.5;
/// 組の始まりの位置を持つ桶の間隔 (間は桶ごとの数を足して出す)
const GROUP: usize = 16;

#[derive(Debug)]
pub struct Pairs {
    bits: u32,
    /// 桶ごとの組の数
    counts: &'static [u8],
    /// 桶 GROUP 個ごとの、組の始まり
    starts: Vec<u32>,
    /// 組 (3 バイト、小さい桁が先: 上 20 ビットが印、下 4 ビットが点)
    pairs: &'static [u8],
}

/// 語の印。0 は「組を見ない」(英字の並び・列の頭)
pub fn word_key(word: &str) -> u64 {
    word.bytes().fold(0xcbf2_9ce4_8422_2325, |hash, b| (hash ^ b as u64).wrapping_mul(0x100_0000_01B3))
}

fn mix(x: u64) -> u64 {
    let x = (x ^ (x >> 32)).wrapping_mul(0x9E37_79B9_7F4A_7C15);
    x ^ (x >> 29)
}

impl Pairs {
    /// ファイル: 許諾の行 (#)、0 の 1 バイト、"HWB2"、桶の数の指数と組の数 (u32)、桶ごとの組の数 (u8)、組 (3 バイト)
    pub fn parse(bytes: &'static [u8]) -> Option<Pairs> {
        let body = bytes[bytes.iter().position(|&b| b == 0)? + 1..].strip_prefix(b"HWB2")?;
        let number = |at: usize| body.get(at..at + 4).map(|b| u32::from_le_bytes([b[0], b[1], b[2], b[3]]));
        let (bits, len) = (number(0)?, number(4)? as usize);
        if !(1..=24).contains(&bits) {
            return None;
        }
        let (counts, pairs) = body.get(8..)?.split_at_checked(1 << bits)?;
        let mut total = 0u32;
        let starts = counts.chunks(GROUP).map(|group| {
            let start = total;
            total += group.iter().map(|&count| count as u32).sum::<u32>();
            start
        }).collect();
        (total as usize == len && pairs.len() == len.checked_mul(3)?).then_some(Pairs { bits, counts, starts, pairs })
    }

    /// 前の語・後ろの語 (word_key) の組に足す点
    pub fn score(&self, before: u64, after: u64) -> f64 {
        if before == 0 || after == 0 {
            return 0.0;
        }
        let key = mix(before.wrapping_mul(0xD6E8_FEB8_6659_FD93).wrapping_add(after));
        let bucket = (key >> (64 - self.bits)) as usize;
        let start = self.starts[bucket / GROUP] as usize
            + self.counts[bucket - bucket % GROUP..bucket].iter().map(|&count| count as usize).sum::<usize>();
        let found = self.pairs[start * 3..(start + self.counts[bucket] as usize) * 3].chunks_exact(3)
            .map(|pair| u32::from_le_bytes([pair[0], pair[1], pair[2], 0])).find(|pair| pair >> 4 == (key & 0xF_FFFF) as u32);
        found.map_or(ABSENT, |pair| WEIGHT * STEP * ((pair & 15).min(TOP) as f64 + 0.5))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn file(pairs: &[(&str, &str, u32)]) -> Vec<u8> {
        let bits = 3;
        let mut rows: Vec<(usize, u32)> = pairs.iter().map(|(a, b, level)| {
            let key = mix(word_key(a).wrapping_mul(0xD6E8_FEB8_6659_FD93).wrapping_add(word_key(b)));
            ((key >> (64 - bits)) as usize, (((key & 0xF_FFFF) as u32) << 4) | level)
        }).collect();
        rows.sort();
        let mut out = b"# x\n\0HWB2".to_vec();
        out.extend((bits as u32).to_le_bytes());
        out.extend((rows.len() as u32).to_le_bytes());
        out.extend((0..1usize << bits).map(|bucket| rows.iter().filter(|row| row.0 == bucket).count() as u8));
        out.extend(rows.iter().flat_map(|row| row.1.to_le_bytes()[..3].to_vec()));
        out
    }

    #[test]
    fn pairs_are_found_and_broken_files_are_refused() {
        let bytes = file(&[("他", "在", 3), ("在", "家", 15), ("我", "再", 0)]);
        let leaked: &'static [u8] = Box::leak(bytes.clone().into_boxed_slice());
        let pairs = Pairs::parse(leaked).unwrap();
        let score = |a: &str, b: &str| pairs.score(word_key(a), word_key(b));
        assert_eq!((score("他", "在"), score("在", "家"), score("我", "再")), (WEIGHT * STEP * 3.5, MOST, WEIGHT * STEP * 0.5));
        assert_eq!((score("在", "他"), pairs.score(0, word_key("在")), pairs.score(word_key("在"), 0)), (ABSENT, 0.0, 0.0));
        // 途中で切れた・余りのある・数の合わない・頭の違うファイル
        for broken in [&bytes[..bytes.len() - 1], &bytes[..12], &[&bytes[..], &[0, 0]].concat(), &[], b"HWB2", &[&bytes[..5], &[60][..], &bytes[5..]].concat(), &{
            let mut other = bytes.clone();
            let at = other.len() - 10;
            other[at] ^= 1;
            other
        }] {
            assert!(Pairs::parse(Box::leak(broken.to_vec().into_boxed_slice())).is_none(), "{broken:?}");
        }
    }
}
