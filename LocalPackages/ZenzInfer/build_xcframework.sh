#!/usr/bin/env bash
# HaniWord: ZenzInfer を実機の iOS 向けの静的ライブラリにし、../AzooKeyKanaKanjiConverter/Binaries/ZenzInferC.xcframework を作る (macOS で)。
# 計算の部分は dotprod の命令を使う (A13・M1 から)。無い端末では、アプリが起動時に見て llama.cpp で計算する。
# zig が無ければ、版と SHA-256 を決めた物を ziglang.org から取る
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
out="$here/../AzooKeyKanaKanjiConverter/Binaries/ZenzInferC.xcframework"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
version=0.17.1
if [ "$(zig version 2>/dev/null || true)" != "$version" ]; then
  case "$(uname -m)" in
    arm64) name=zig-aarch64-macos-$version; sum=75f1bc7a1e9852f17ec9a0c1895f767c4ec56d46bc8a834920eece1d0359dd8d ;;
    x86_64) name=zig-x86_64-macos-$version; sum=9af07b20319fbd0c92ee46ad23e81d6a782b1aaea2cfb8dcbff35f1d2c7ddbb7 ;;
    *) echo "unknown machine: $(uname -m)" >&2; exit 2 ;;
  esac
  curl -fsSL --retry 3 -o "$work/zig.tar.xz" "https://ziglang.org/download/$version/$name.tar.xz"
  echo "$sum  $work/zig.tar.xz" | shasum -a 256 -c -
  tar -xJf "$work/zig.tar.xz" -C "$work"
  PATH="$work/$name:$PATH"
fi
cd "$here"
zig build static -Doptimize=ReleaseFast -Dtarget=aarch64-ios.17.0 -Dcpu=apple_a13 --cache-dir "$work/cache" -p "$work/out"
sdot=$(xcrun llvm-objdump -d --mattr=+dotprod "$work/out/lib/libzenzinfer.a" | grep -c sdot || true)
echo "sdot instructions: $sdot"
[ "$sdot" -ge 100 ] || { echo "ERROR: built without dotprod" >&2; exit 1; }
# 見出しは名前つきのフォルダに入れる (ほかの静的ライブラリの module.modulemap と、組み立ての置き場で重ならないように)
mkdir -p "$work/headers/ZenzInferC"
cp include/zenzinfer.h "$work/headers/ZenzInferC/"
printf 'module ZenzInferC {\n    header "zenzinfer.h"\n    export *\n}\n' > "$work/headers/ZenzInferC/module.modulemap"
rm -rf "$out"
mkdir -p "$(dirname "$out")"
xcodebuild -create-xcframework -library "$work/out/lib/libzenzinfer.a" -headers "$work/headers" -output "$out"
find "$out" -type f -exec ls -l {} \;
