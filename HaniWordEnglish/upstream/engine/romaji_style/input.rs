use crate::engine::romaji_table::ROMAJI_TABLE;
use std::collections::HashMap;
use std::sync::OnceLock;

/// かなの 1 まとまり (または、まだかなになっていない英字 1 字) と、それを作った打鍵
#[derive(Debug, Clone, PartialEq)]
pub struct Unit {
    pub kana: String,
    pub keys: String,
    /// まだかなになっていない英字 (打ちかけ、またはローマ字表にない文字)
    pub pending: bool,
}

fn table() -> &'static HashMap<&'static str, &'static str> {
    static TABLE: OnceLock<HashMap<&'static str, &'static str>> = OnceLock::new();
    TABLE.get_or_init(|| ROMAJI_TABLE.iter().copied().collect())
}

/// 打った文字の列を、変換サーバーと同じ規則でかなに直す (打鍵とかなの対応つき)
pub fn simulate(typed: &str) -> Vec<Unit> {
    let mut units: Vec<Unit> = vec![];
    for added in typed.chars().map(|c| c.to_ascii_lowercase()) {
        // 末尾のまだかなになっていない英字 (最大 3 字) + 今の 1 字 がローマ字表にあればかなにする (長いほうから)
        let trailing = units.iter().rev().take_while(|u| u.pending && u.kana.is_ascii()).count();
        let mut done = false;
        for k in (1..=trailing.min(3)).rev() {
            let start = units.len() - k;
            let key: String = units[start..].iter().map(|u| u.kana.as_str()).chain(std::iter::once(added.encode_utf8(&mut [0; 4]) as &str)).collect();
            if let Some(kana) = table().get(key.as_str()) {
                let keys: String = units[start..].iter().map(|u| u.keys.as_str()).collect::<String>() + &added.to_string();
                units.truncate(start);
                units.push(Unit { kana: kana.to_string(), keys, pending: false });
                done = true;
                break;
            }
        }
        if done {
            continue;
        }
        let last = units.last().filter(|u| u.pending).map(|u| u.kana.clone());
        // t + ch は っ + ch (matcha = まっちゃ。変換サーバーの Roman2Kana と同じ。2026-10-13)
        if added == 'h' && last.as_deref() == Some("c") && units.len() >= 2
            && units[units.len() - 2].pending && units[units.len() - 2].kana == "t" {
            let at = units.len() - 2;
            units[at] = Unit { kana: "っ".into(), keys: "t".into(), pending: false };
            units.push(Unit { kana: added.to_string(), keys: added.to_string(), pending: true });
            continue;
        }
        // 同じ子音の重ね (kk) は っ
        if last.as_deref() == Some(added.to_string().as_str()) && added.is_ascii_alphabetic() {
            let unit = units.last_mut().unwrap();
            *unit = Unit { kana: "っ".into(), keys: added.to_string(), pending: false };
            units.push(Unit { kana: added.to_string(), keys: added.to_string(), pending: true });
            continue;
        }
        // n + (y 以外) は ん
        if last.as_deref() == Some("n") && added != 'y' {
            let unit = units.last_mut().unwrap();
            *unit = Unit { kana: "ん".into(), keys: "n".into(), pending: false };
            units.push(Unit { kana: added.to_string(), keys: added.to_string(), pending: true });
            continue;
        }
        match table().get(added.to_string().as_str()) {
            Some(kana) => units.push(Unit { kana: kana.to_string(), keys: added.to_string(), pending: false }),
            None => units.push(Unit { kana: added.to_string(), keys: added.to_string(), pending: true }),
        }
    }
    units
}
