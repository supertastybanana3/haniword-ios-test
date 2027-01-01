use haniword_english::{engine::{self, embedded, embedded_shown, korean_lane, pinyin, kanji_initials}, platform};
fn mem(tag: &str) {
    let s = std::fs::read_to_string("/proc/self/status").unwrap();
    let get = |k: &str| s.lines().find(|l| l.starts_with(k)).unwrap().split_whitespace().nth(1).unwrap().parse::<f64>().unwrap() / 1024.0;
    println!("{tag:<28} RssAnon {:7.1} MB  RssFile {:7.1} MB  HWM {:7.1} MB", get("RssAnon:"), get("RssFile:"), get("VmHWM:"));
}
fn main() {
    let dir = std::env::args().nth(1).unwrap();
    platform::set_resource_dir(Some(dir.into()));
    mem("start");
    let _ = engine::auto_english::segment("ipadwotsukau");
    let _ = embedded::japanese_cost("kaku");
    mem("english");
    korean_lane::set_lanes(true, false);
    let t = std::time::Instant::now();
    println!("{:?}", embedded_shown::find("dkssudgktpdy", &[], &[], true));
    println!("ko {:?}", t.elapsed()); mem("korean");
    korean_lane::set_lanes(true, true);
    let t = std::time::Instant::now(); let _ = pinyin::table(); println!("zh {:?}", t.elapsed()); mem("chinese");
    let t = std::time::Instant::now(); let _ = kanji_initials::table(); println!("kanji {:?}", t.elapsed()); mem("kanji");
    for k in ["womenqubeijing", "funehazhongguodesu", "xhs", "nihao"] {
        let t = std::time::Instant::now();
        let r = embedded_shown::find(k, &[], &[], true);
        println!("{k} {:?} {:?}", r.iter().map(|r| (&r.typed, &r.text, r.whole)).collect::<Vec<_>>(), t.elapsed());
    }
    mem("after");
}
