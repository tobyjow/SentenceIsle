#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $# -ne 1 ]]; then
    echo "Usage: bash Scripts/bench_media.sh BOOTED_IOS_SIMULATOR_ID" >&2
    exit 2
fi
scratch=$(mktemp -d "${TMPDIR:-/tmp}/sentenceisle-media.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
# Do not benchmark a copied approximation of the cache.
{
    sed -n '/^final class IllustrationCache {/,/^}/p' App/SentenceIsleApp.swift | sed '1i\
@MainActor
'
    cat Scripts/bench_media.swift
} > "$scratch/main.swift"
sdk=$(xcrun --sdk iphonesimulator --show-sdk-path)
xcrun --sdk iphonesimulator swiftc -O -sdk "$sdk" -target "$(uname -m)-apple-ios17.0-simulator" \
    "$scratch/main.swift" -o "$scratch/bench"
xcrun simctl spawn "$1" "$scratch/bench" "$PWD/Content/Media"
