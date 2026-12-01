#!/usr/bin/env bash
# Builds both apps without signing and runs the unit tests. This is what pull requests run (needs macOS with Xcode and XcodeGen).
set -euo pipefail
cd "$(dirname "$0")/.."

xcodegen generate --quiet

echo "== Unit tests"
xcodebuild test -quiet -project Ada.xcodeproj -scheme AdaTests -destination 'platform=macOS'

echo "== iPhone app (simulator, unsigned)"
xcodebuild build -quiet -project Ada.xcodeproj -scheme AdaiOS -derivedDataPath build/DerivedData \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO
# The server address can be changed in iOS Settings, so the app must carry its Settings bundle.
test -f build/DerivedData/Build/Products/Debug-iphonesimulator/Ada.app/Settings.bundle/Root.plist \
  || { echo "Settings.bundle is missing from the iPhone app" >&2; exit 1; }

echo "== Mac app (unsigned)"
xcodebuild build -quiet -project Ada.xcodeproj -scheme AdaMac \
  -destination 'generic/platform=macOS' CODE_SIGNING_ALLOWED=NO

echo "Both apps build."
