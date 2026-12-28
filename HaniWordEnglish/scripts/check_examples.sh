#!/usr/bin/env bash
# 本物の表 (AzooKeyCore/Sources/HaniWordEnglish/Tables) で、打ち分けの例が Windows 版と同じ形になるか確かめる。
# 1 字ずつ打った途中の形と、次候補で打ち終えた形を出し、打ち終えた形を答えと比べる。
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
tables="$here/../AzooKeyCore/Sources/HaniWordEnglish/Tables"
cd "$here"
cargo build --release --locked --example plan
expect=(
  "ipadwotsukau	iPadをつかう"
  "pythondekaku	Pythonでかく"
  "githubnikousinsuru	GitHubにこうしんする"
  "kyouhatoday	きょうはtoday"
  "youtubewomiru	YouTubeをみる"
  "chatgptnikiku	ChatGPTにきく"
  "sushiwotabeta	すしをたべた"
  "konnnichiha	こんにちは"
  # 、。の打ち分け (iPad の「、」「。」キーは打った列では , . になる)。答えは Windows 版の試験 (auto_english.rs の
  # comma_and_period_after_english_follow_the_sentence_language・slash_and_period_after_digits_and_latin_stay_half_width) の区切り
  "github,youtube.	GitHub、YouTube。"
  "ashitahagithub,	あしたはGitHub、"
  "github,youtubegaii.	GitHub、YouTubeがいい。"
  "saitohagithub.youtubedesu.	さいとはGitHub.YouTubeです。"
  "github,	GitHub,"
  "sushi,	すし、"
  "2.5	2.5"
  "goukeiha100.	ごうけいは100。"
  "siryou.pdfha	しりょう。pdfは"
  "sorede.gohannwotaberu	それで。ごはんをたべる"
  # 数字の間の , は 3 桁のときだけ桁区切り (Windows 版の number_marks_in_typed)
  "1,000enn	1,000えん"
  "1,2345	1、2345"
  # 数字のすぐ後ろの u (μ を u で打つ単位の頭) は、並び全体がかなとして読めるならかな。単位そのもので終わる並びは単位 (Windows 版 4f37604)
  "4ugai	4うがい"
  "907u	907う"
  "35ug	35ug"
  # 句読点や / とつながったまま 1 つの英字の語になった並びも、英字の部分ごとに決まった表記 (Windows 版 52e5c89・9007a45)
  "kinouhagraphql/gitlabwotukatta	きのうはGraphQL/GitLabをつかった"
  # 数字のすぐ後ろに小文字で打った単位は単位の表の形 (Windows 版 2d03ffa の試験と同じ組)
  "7250mahde	7250mAhで"
  "7193pbno	7193PBの"
  "12kwhka	12kWhか"
  # x・l で終わる英字の語のすぐ後ろに や行・母音で始まる読みを続けた並び。語の終わりの x・l と続きの頭が、前のかなとくっつかない小さい字
  # (てょ・でょ) の綴りに読めても、英字の語 + かな にする。4 字以上の語か表記の決まった語 (TeX) で、並びの頭か助詞のすぐ後ろだけ
  "texyori	TeXより"
  "texyasui	TeXやすい"
  "texarimasu	TeXあります"
  "latexyorimo	latexよりも"
  "indexyori	indexより"
  "modelyori	modelより"
  "hotelyori	hotelより"
  "regexyori	regexより"
  "kyouhatexyori	きょうはTeXより"
  # 小さい字を x・l で打つふつうの打ち方は今までどおり (っ・拗音・外来語の音・同じ母音の伸ばし・文の終わりの ょ)
  "xtu	っ"
  "ltu	っ"
  "xya	ゃ"
  "lyo	ょ"
  "kixyou	きょう"
  "sixyasinn	しゃしん"
  "dexisupurei	でぃすぷれい"
  "texi-	てぃー"
  "maxa	まぁ"
  "kawaiixtu	かわいいっ"
  "ixtutekimasu	いってきます"
  "kyouhaiitenkidaxyo	きょうはいいてんきだょ"
  # かなとくっつく形 (りょ・みょ・しょ・でぃ) と、短い語 (box・tax) は今までどおりかな
  "mixyori	みょり"
  "sixyori	しょり"
  "taxyori	たょり"
  "boxaru	ぼぁる"
  # 英字の並びの先頭の英単語と、すぐ後ろの日本語の境目 (Windows 版 43c3158)・空白なしの英語の句 (Windows 版 a/swallow16 まで)
  "basketteburu	basketてぶる"
  "newphone	new phone"
  # 和文につながる略語は大文字 (english_case.txt の ~ の行)。小文字でもよく書く語・単独・英文の中はそのまま
  "nhkdemiru	NHKでみる"
  "atmnonarabu	ATMのならぶ"
  "hbvnokennsa	HBVのけんさ"
  "docwohiraku	docをひらく"
  # 記号の形 (! ? ~ は全角、ほかは半角)
  "sugoi!	すごい！"
  "honntou?	ほんとう？"
  "(kakko)	(かっこ)"
)
fail=0
typed=() wants=()
for line in "${expect[@]}"; do typed+=("${line%%	*}"); wants+=("${line#*	}"); done
# 表を読むのは 1 回だけにする (例はまとめて渡す)
mapfile -t outs < <(./target/release/examples/plan "$tables" "${typed[@]}")
if [ "${#outs[@]}" -ne "${#typed[@]}" ]; then echo "NG: 例 ${#typed[@]} 個に答えが ${#outs[@]} 行"; exit 1; fi
for i in "${!typed[@]}"; do
  echo "${outs[$i]}"
  got=${outs[$i]##*\[次候補\] }
  if [ "$got" != "${wants[$i]}" ]; then echo "NG: ${typed[$i]} -> $got (want ${wants[$i]})"; fail=1; fi
done
exit $fail
