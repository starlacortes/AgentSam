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
# "Ada" in the share sheet is an extension that must ship inside the app.
share=build/DerivedData/Build/Products/Debug-iphonesimulator/Ada.app/PlugIns/AdaShare.appex
test -f "$share/Info.plist" || { echo "The share extension is missing from the iPhone app" >&2; exit 1; }
test "$(/usr/libexec/PlistBuddy -c 'Print :NSExtension:NSExtensionPointIdentifier' "$share/Info.plist")" = com.apple.share-services \
  || { echo "The share extension is not a share extension" >&2; exit 1; }

echo "== Mac app (unsigned)"
xcodebuild build -quiet -project Ada.xcodeproj -scheme AdaMac \
  -destination 'generic/platform=macOS' CODE_SIGNING_ALLOWED=NO

echo "Both apps build."
