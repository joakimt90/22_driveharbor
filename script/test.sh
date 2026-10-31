#!/bin/bash
set -euo pipefail
HARBOR_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$HARBOR_ROOT/script/sdk_env.sh"
HARBOR_FW=/Library/Developer/CommandLineTools/Library/Developer/Frameworks
HARBOR_LIB=/Library/Developer/CommandLineTools/Library/Developer/usr/lib
HARBOR_MACROS=/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib
HARBOR_ARGS=()
if [[ "$(xcode-select -p)" == *CommandLineTools* ]]; then
    HARBOR_ARGS=(-Xswiftc -F -Xswiftc "$HARBOR_FW" -Xlinker -F -Xlinker "$HARBOR_FW" -Xlinker -L -Xlinker "$HARBOR_LIB" -Xlinker -rpath -Xlinker "$HARBOR_FW" -Xlinker -rpath -Xlinker "$HARBOR_LIB" -Xswiftc -load-plugin-library -Xswiftc "$HARBOR_MACROS")
fi
cd "$HARBOR_ROOT"
swift test --build-system native -j 2 "${HARBOR_ARGS[@]}" "$@"
