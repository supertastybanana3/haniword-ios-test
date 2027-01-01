//! 手元の確かめ: 1 行 1 列の打鍵を 1 字ずつ打ち、最後の画面と、変換キーを押したときの画面・候補を出す。使い方: lanes_plan <表の置き場> [ko,zh] < 一覧
use haniword_english::{engine::auto_english, engine::embedded, engine::korean_lane, ffi::Piece, lanes, platform};
fn show(plan: &Option<lanes::LanePlan>) -> String {
    let Some(lane) = plan else { return "-".into() };
    let pieces: Vec<String> = lane.plan.as_ref().map_or(vec![Piece::Roman("(そのまま)".into())], |plan| plan.pieces.clone()).iter().map(|piece| match piece { Piece::Direct(text) => format!("[{text}]"), Piece::Roman(text) => text.clone() }).collect();
    let words: Vec<&str> = lane.offered.iter().take(6).map(|item| item.text.as_str()).collect();
    format!("{}\t{}:{}", pieces.concat(), lane.place, words.join(" "))
}
fn main() {
    let args: Vec<String> = std::env::args().collect();
    platform::set_resource_dir(Some(args[1].clone().into()));
    let on = args.get(2).map_or("ko,zh", String::as_str);
    korean_lane::set_lanes(on.contains("ko"), on.contains("zh"));
    let _ = auto_english::segment("ipadwotsukau");
    embedded::ready(true);
    embedded::find("nihaonihao", &[], false, false, None);
    let steps = std::env::var("STEPS").is_ok();
    for line in std::io::stdin().lines().map_while(Result::ok).filter(|line| !line.is_empty()) {
        lanes::reset();
        let (mut active, mut last) = (false, None);
        for end in 1..=line.len() {
            last = lanes::plan(&line[..end], false, active, None);
            active = last.as_ref().and_then(|lane| lane.plan.as_ref()).is_some_and(|plan| plan.english);
            if steps { println!("    {}\t{}", &line[..end], show(&last)); }
        }
        println!("{line}\t{}\t|\t{}", show(&last), show(&lanes::plan(&line, true, active, None)));
    }
}
