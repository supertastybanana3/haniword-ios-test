#!/bin/bash
# HaniWord: 組み立てに中身の部品 (別の repo) を差し入れる・上げる物を暗号にする。
#   fetch          … 鍵 (HW_ADDON_KEY) で部品を取り、AzooKeyCore の HaniWordAltInput (中身の無い既定の物) と差し替える。HW_ADDON=1 を後の段に渡す
#   seal <file>…   … 鍵 (HW_PACK_KEY) で <file>.enc にする (元の file は消す)
#   unseal <in> <out> … 鍵 (HW_PACK_KEY) で暗号にした物を戻す (手で起こす job が、暗号にして置いた入力を読むとき)
#   summary <log>  … 組み立て・試験の記録の、数だけを出す
# 手元で戻すとき: openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000 -md sha256 -pass file:<鍵のファイル> -in X.enc -out X
set -euo pipefail

openssl_bin() {
    if command -v brew > /dev/null 2>&1 && [ -x "$(brew --prefix openssl@3 2> /dev/null)/bin/openssl" ]; then
        echo "$(brew --prefix openssl@3)/bin/openssl"
    else
        echo openssl
    fi
}

cmd=${1:-}
shift || true
case "$cmd" in
    fetch)
        umask 077
        work=$(mktemp -d)
        printf '%s\n' "$HW_ADDON_KEY" > "$work/key"
        GIT_SSH_COMMAND="ssh -i $work/key -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new" \
            git clone -q --depth 1 git@github.com:supertastybanana3/hw-ios-addon.git "$work/parts"
        rm -f "$work/key"
        rm -rf AzooKeyCore/Sources/HaniWordAltInput AzooKeyCore/Tests/HaniWordAltInputTests
        cp -R "$work/parts/Sources/HaniWordAltInput" AzooKeyCore/Sources/
        cp -R "$work/parts/Tests/HaniWordAltInputTests" AzooKeyCore/Tests/
        rm -rf "$work"
        echo "HW_ADDON=1" >> "$GITHUB_ENV"
        echo "parts: $(find AzooKeyCore/Sources/HaniWordAltInput -name '*.swift' | wc -l | tr -d ' ') sources, $(find AzooKeyCore/Tests/HaniWordAltInputTests -name '*.swift' | wc -l | tr -d ' ') tests"
        ;;
    seal)
        ssl=$(openssl_bin)
        for f in "$@"; do
            [ -f "$f" ] || continue
            "$ssl" enc -aes-256-cbc -pbkdf2 -iter 200000 -md sha256 -salt -pass env:HW_PACK_KEY -in "$f" -out "$f.enc"
            rm -f "$f"
            echo "sealed: $f.enc ($(wc -c < "$f.enc" | tr -d ' ') bytes)"
        done
        ;;
    unseal)
        ssl=$(openssl_bin)
        umask 077
        "$ssl" enc -d -aes-256-cbc -pbkdf2 -iter 200000 -md sha256 -pass env:HW_PACK_KEY -in "$1" -out "$2"
        echo "unsealed: $1 ($(wc -c < "$2" | tr -d ' ') bytes)"
        ;;
    summary)
        log=$1
        echo "errors: $(grep -c ' error: ' "$log" || true), warnings: $(grep -c ' warning: ' "$log" || true)"
        echo "test cases passed: $(grep -c "Test Case .* passed" "$log" || true), failed: $(grep -c "Test Case .* failed" "$log" || true)"
        grep -E '^\*\* (BUILD|TEST) ' "$log" || true
        ;;
    *)
        echo "usage: $0 fetch | seal <file>... | unseal <in> <out> | summary <log>" >&2
        exit 2
        ;;
esac
