#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build-local/module-cache"
export CLANG_MODULE_CACHE_PATH="$PWD/.build-local/module-cache"
mkdir -p .build-local/tests
compiler_flags=(-suppress-warnings -parse-as-library -O -module-cache-path "$CLANG_MODULE_CACHE_PATH")
build_flags=(--disable-sandbox -c release -debug-info-format none)
if [[ -d .build-local/SDKOverrides ]]; then
    compiler_flags+=(-I "$PWD/.build-local/SDKOverrides")
    build_flags+=(-Xswiftc -I -Xswiftc "$PWD/.build-local/SDKOverrides")
fi
swift build "${build_flags[@]}"
core=(Sources/ArchivePilot/Models.swift Sources/ArchivePilot/OptimizedTransfer.swift Sources/ArchivePilot/ArchiveEngine.swift Sources/ArchivePilot/Storage.swift Sources/ArchivePilot/AppModel.swift)
for test in Tests/*Smoke.swift; do
    name="$(basename "$test" .swift)"
    swiftc "${compiler_flags[@]}" "${core[@]}" "$test" -o ".build-local/tests/$name"
    ".build-local/tests/$name"
done
if [[ "${1:-}" == "--with-ui" ]]; then
    review_sources=()
    for source in Sources/ArchivePilot/*.swift; do
        [[ "$source" == "Sources/ArchivePilot/ArchivePilotApp.swift" ]] || review_sources+=("$source")
    done
    bundle="$PWD/.build-local/SecurityReviewUI.app"
    mkdir -p "$bundle/Contents/MacOS"
    cp Tests/UIReview-Info.plist "$bundle/Contents/Info.plist"
    swiftc "${compiler_flags[@]}" "${review_sources[@]}" Tests/UIReview.swift -o "$bundle/Contents/MacOS/UIReview"
    codesign --force --sign - "$bundle"
    marker="$(mktemp "$PWD/.build-local/ui-launch.XXXXXX")"
    open -W -n "$bundle" --args --idle --smoke-launch --smoke-marker "$marker"
    [[ "$(< "$marker")" == "passed" ]]
    echo "Isolated SwiftUI app launch passed"
fi
