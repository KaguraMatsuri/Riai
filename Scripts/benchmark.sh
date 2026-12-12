#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
Scripts/test.sh -c release --filter LibraryTests
for mode in bare native enhanced; do
    echo "Running $mode"
    before=$(mktemp)
    trap 'rm -f "$before"' EXIT
    ps -axo pid=,comm= | awk '/^ *[0-9]+ +\/System\/Library\/.*\/com.apple.WebKit\./ { print $1 }' > "$before"
    ASTER_BENCH="$mode" Scripts/test.sh -c release --skip-build --filter pageChanges &
    runner=$!
    # Auxiliary WebKit services are launched by launchd. New PIDs are candidates,
    # never proof of ownership. Avoid adding shared or unrelated RSS to footprint.
    while kill -0 "$runner" 2>/dev/null; do
        sleep 5
        ps -axo pid=,rss=,comm= | awk 'FILENAME != "-" {old[$1]=1;next}
            !old[$1] && /^ *[0-9]+ +[0-9]+ +\/System\/Library\/.*\/com.apple.WebKit\./ {
                sub(/^.*\//,"",$3); printf "%s %s %d KiB  ", $1,$3,$2
            } END {print ""}' "$before" -
    done
    wait "$runner"
    rm -f "$before"
    trap - EXIT
done
