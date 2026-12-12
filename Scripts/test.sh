#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
developer=$(xcode-select -p)
args=(--disable-xctest)
# Swift Build in some standalone CLT versions misses the bundled Testing plugin.
plugins="$developer/usr/lib/swift/host/plugins/testing"
if [[ -f "$plugins/libTestingMacros.dylib" ]]; then
    args+=(-Xswiftc -plugin-path -Xswiftc "$plugins")
    export DYLD_FRAMEWORK_PATH="$developer/Library/Developer/Frameworks${DYLD_FRAMEWORK_PATH:+:$DYLD_FRAMEWORK_PATH}"
fi
swift test "${args[@]}" "$@"
