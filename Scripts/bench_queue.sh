#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
checkout=${FSRS_CHECKOUT:-DerivedData/SourcePackages/checkouts/swift-fsrs}
if [[ ! -d "$checkout/Sources/FSRS" ]]; then
    echo 'A checkout of the pinned swift-fsrs package is needed. Set FSRS_CHECKOUT or build the Xcode project first.' >&2
    exit 2
fi
stage=$(mktemp -d "${TMPDIR:-/tmp}/sentenceisle-bench.XXXXXX")
trap 'rm -rf "$stage"' EXIT
cp Scripts/bench_queue.swift "$stage/main.swift"
sources=()
while IFS= read -r -d '' source; do sources+=("$source"); done < <(find "$checkout/Sources/FSRS" -name '*.swift' -print0)
swiftc -O -emit-library -emit-module -module-name FSRS -o "$stage/libFSRS.dylib" -emit-module-path "$stage/FSRS.swiftmodule" "${sources[@]}"
swiftc -O -I "$stage" -L "$stage" -lFSRS App/Study.swift "$stage/main.swift" -o "$stage/after"
if [[ $# -gt 0 ]]; then
    swiftc -O -D BEFORE -I "$stage" -L "$stage" -lFSRS "$1" "$stage/main.swift" -o "$stage/before"
fi
export DYLD_LIBRARY_PATH="$stage"
for i in 1 2 3; do
    order=(after)
    if [[ -x "$stage/before" ]]; then
        if (( i % 2 )); then order=(before after); else order=(after before); fi
    fi
    for build in "${order[@]}"; do
        echo "run $i $build"
        "$stage/$build" Content/deck.json
    done
done
