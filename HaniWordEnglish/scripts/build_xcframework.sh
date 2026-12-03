#!/usr/bin/env bash
# 英字の打ち分けの Rust を iOS 向けの静的ライブラリにし、AzooKeyCore/Binaries/HaniWordEnglishFFI.xcframework を作る (macOS で)。
# 使い方: HaniWordEnglish/scripts/build_xcframework.sh [device] [simulator]   (何も付けなければ両方)
#   device    = 実機 (aarch64-apple-ios)
#   simulator = シミュレーター (aarch64-apple-ios-sim と x86_64-apple-ios をまとめたもの)
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
out="$here/../AzooKeyCore/Binaries/HaniWordEnglishFFI.xcframework"
kinds=("$@")
[ ${#kinds[@]} -gt 0 ] || kinds=(device simulator)
export IPHONEOS_DEPLOYMENT_TARGET=17.0
cd "$here"
args=()
for kind in "${kinds[@]}"; do
  case "$kind" in
    device)
      rustup target add aarch64-apple-ios
      cargo build --release --locked --lib --target aarch64-apple-ios
      args+=(-library target/aarch64-apple-ios/release/libhaniword_english.a -headers include)
      ;;
    simulator)
      rustup target add aarch64-apple-ios-sim x86_64-apple-ios
      cargo build --release --locked --lib --target aarch64-apple-ios-sim
      cargo build --release --locked --lib --target x86_64-apple-ios
      mkdir -p build/simulator
      lipo -create target/aarch64-apple-ios-sim/release/libhaniword_english.a target/x86_64-apple-ios/release/libhaniword_english.a \
        -output build/simulator/libhaniword_english.a
      args+=(-library build/simulator/libhaniword_english.a -headers include)
      ;;
    *) echo "unknown kind: $kind" >&2; exit 2 ;;
  esac
done
rm -rf "$out"
mkdir -p "$(dirname "$out")"
xcodebuild -create-xcframework "${args[@]}" -output "$out"
find "$out" -maxdepth 3 | sort
ls -l target/*/release/libhaniword_english.a
