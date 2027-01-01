#!/usr/bin/env bash
# HaniWord の Windows 版 (azooKey-Windows の派生) のリポジトリから、英字の打ち分けの Rust のソースと表を写す。
# 使い方: HaniWordEnglish/scripts/sync_upstream.sh <Windows 版のリポジトリ> [<commit か枝。既定 haniword-main>]
# 写したあと patches/non_windows.patch を当てる (Windows の API を使う所を cfg で分けるだけ)。出どころの commit は UPSTREAM.txt に書く。
set -euo pipefail
repo=${1:?Windows 版のリポジトリのパス}
rev=${2:-haniword-main}
here=$(cd "$(dirname "$0")/.." && pwd)
root=$(cd "$here/.." && pwd)
commit=$(git -C "$repo" rev-parse "$rev^{commit}")

# Rust のソース (crates/client/src/engine の中の、打ち分けが使うものだけ)
engine_files=(auto_english.rs romaji_style.rs romaji_table.rs next_word.rs next_word_fixture.hwn scripts.rs
  diacritics.rs diacritics_freq.rs full_width.rs after_latin.txt japanese_heads.txt
  romaji_style/input.rs latin_ja_counts.txt particle_anchors.txt japanese_reading_values.txt
  japanese_rare_readings.txt readable_english.txt capital_initials.txt noun_tails.txt ja_latin_words.txt
  japanese_tsu_readings.txt japanese_th_dh_readings.txt letter_words.txt pause_split.rs
  embedded.rs hangul.rs kanji_initials.rs lane_offer.rs pinyin.rs zh_pairs.rs zh_heads.txt)
# 表 (Windows 版の配布物の IME 本体の隣に置くもののうち、打ち分けが読むもの。scripts/release/package.py と同じ範囲)
table_files=(english_words_scowl.txt english_terms.txt english_case.txt english_romaji_priority.txt english_boundary_words.txt
  english_suru_words.txt english_n_split.txt english_words_context.txt english_brands.txt english_products.txt english_names.txt
  japanese_names_romaji.txt initial_words.txt kana_ngrams.bin ENGLISH_CONTEXT_COPYRIGHT.txt SCOWL_COPYRIGHT.txt
  zh_essay.tsv zh_cedict.tsv zh_counts.tsv zh_pairs.bin ko_words.tsv kanji_initials.tsv kanji_initials_zh.tsv english_before_zh_ko.txt)

mkdir -p "$here/upstream/engine/romaji_style" "$root/AzooKeyCore/Sources/HaniWordEnglish/Tables"
for f in "${engine_files[@]}"; do
  git -C "$repo" show "$commit:crates/client/src/engine/$f" > "$here/upstream/engine/$f"
done
# embedded_shown.rs は、打った列だけから見せる範囲を決める所だけを切り出す (残りは入力中の文字列の構造体に触る所)。見出しが 1 つずつ無ければ止まる
git -C "$repo" show "$commit:crates/client/src/engine/embedded_shown.rs" | python3 -I "$here/scripts/cut_embedded_shown.py" > "$here/upstream/engine/embedded_shown.rs"
for f in "${table_files[@]}"; do
  git -C "$repo" show "$commit:$f" > "$root/AzooKeyCore/Sources/HaniWordEnglish/Tables/$f"
done
# 名前の表 (japanese_names_romaji.txt) の許諾 (「Mozc の公開辞書のファイルの許諾」) が書いてある文。Windows 版の配布物の licenses と同じもの
git -C "$repo" show "$commit:extra_dictionaries/LICENSE.txt" > "$root/AzooKeyCore/Sources/HaniWordEnglish/Tables/EXTRA_DICTIONARIES_LICENSE.txt"
# 中国語の表の許諾の文
for pair in installer/licenses/rime-essay_LICENSE.txt:RIME_ESSAY_LICENSE.txt installer/licenses/GPL-3.0.txt:GPL-3.0.txt \
  installer/licenses/OpenCC_LICENSE.txt:OPENCC_LICENSE.txt UNICODE_LICENSE.txt:UNICODE_LICENSE.txt; do
  git -C "$repo" show "$commit:${pair%%:*}" > "$root/AzooKeyCore/Sources/HaniWordEnglish/Tables/${pair#*:}"
done
git -C "$repo" show "$commit:crates/shared/src/lib.rs" | sed -n '/^pub const NEXT_WORD_LANGUAGE_FILES/,/^];/p' > "$here/shim/shared/src/next_word_language_files.rs"
patch -p1 --forward --no-backup-if-mismatch -d "$here" < "$here/patches/non_windows.patch"

{
  echo "# 出どころ: HaniWord の Windows 版のリポジトリ"
  echo "commit: $commit"
  echo "subject: $(git -C "$repo" log -1 --format=%s "$commit")"
  echo "date: $(git -C "$repo" log -1 --format=%ci "$commit")"
  echo
  echo "# upstream/engine/ <- crates/client/src/engine/ (patches/non_windows.patch を当てたもの)"
  for f in "${engine_files[@]}"; do echo "$(git -C "$repo" rev-parse "$commit:crates/client/src/engine/$f")  $f"; done
  echo "$(git -C "$repo" rev-parse "$commit:crates/client/src/engine/embedded_shown.rs")  embedded_shown.rs (切り出し)"
  echo
  echo "# AzooKeyCore/Sources/HaniWordEnglish/Tables/ <- リポジトリ直下 (手を加えない)"
  for f in "${table_files[@]}"; do echo "$(git -C "$repo" rev-parse "$commit:$f")  $f"; done
  echo
  echo "$(git -C "$repo" rev-parse "$commit:extra_dictionaries/LICENSE.txt")  EXTRA_DICTIONARIES_LICENSE.txt (<- extra_dictionaries/LICENSE.txt)"
  echo
  echo "# shim/shared/src/next_word_language_files.rs <- crates/shared/src/lib.rs の NEXT_WORD_LANGUAGE_FILES"
  # 手で書いた覚え (iPad 版で当てている手直しなど)。写すたびに消えないよう、別のファイルから付ける
  echo
  cat "$here/UPSTREAM_NOTES.txt"
} > "$here/UPSTREAM.txt"
echo "synced $commit"
