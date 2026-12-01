#!/bin/bash
# Runs the app's tests. With only Apple's command line tools (no Xcode), the first compile of the tests
# sometimes can't find the Swift Testing macros; a second compile always does. So build twice if needed.
# Built outside the project folder, like app/build.sh, so iCloud doesn't sync thousands of build files.
set -euo pipefail
cd "$(dirname "$0")"
SCRATCH="$HOME/Library/Caches/TheWatchman/swift-build"
swift build --scratch-path "$SCRATCH" --build-tests >/dev/null 2>&1 || swift build --scratch-path "$SCRATCH" --build-tests
swift test --scratch-path "$SCRATCH" --skip-build
