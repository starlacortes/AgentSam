#!/usr/bin/env bash
# Archives one app, signs it with Apple's cloud-managed certificates, and uploads it to App Store Connect (TestFlight).
#
#   Apps/scripts/testflight.sh ios      # or: macos
#
# Needs macOS with Xcode and XcodeGen, and these environment variables (the release workflow sets them from secrets):
#   APPLE_TEAM_ID      your 10-character Team ID
#   ASC_KEY_ID         App Store Connect API key ID
#   ASC_ISSUER_ID      App Store Connect issuer ID
#   ASC_KEY_P8         the contents of the AuthKey_XXXX.p8 file   (or ASC_KEY_PATH, a path to that file)
# Optional:
#   MARKETING_VERSION  e.g. 1.0.1 (default: the value in Config/Base.xcconfig)
#   BUILD_NUMBER       default: the current UTC time as YYYYMMDDHHMM, so every upload is higher than the last
#   ADA_SERVER_URL     bake the server address into the app (people are asked on first launch if it is empty)
#   DRY_RUN=1          archive and export a local .ipa/.pkg without uploading
set -euo pipefail
cd "$(dirname "$0")/.."

platform="${1:-}"
case "$platform" in
  ios)   scheme=AdaiOS; destination='generic/platform=iOS' ;;
  macos) scheme=AdaMac; destination='generic/platform=macOS' ;;
  *) echo "usage: $0 ios|macos" >&2; exit 2 ;;
esac

: "${APPLE_TEAM_ID:?Set APPLE_TEAM_ID}" "${ASC_KEY_ID:?Set ASC_KEY_ID}" "${ASC_ISSUER_ID:?Set ASC_ISSUER_ID}"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
umask 077

key_path="${ASC_KEY_PATH:-}"
if [ -z "$key_path" ]; then
  : "${ASC_KEY_P8:?Set ASC_KEY_P8 (the .p8 contents) or ASC_KEY_PATH}"
  key_path="$work/AuthKey.p8"
  printf '%s\n' "$ASC_KEY_P8" > "$key_path"
fi

build_number="${BUILD_NUMBER:-$(date -u +%Y%m%d%H%M)}"
overrides=("DEVELOPMENT_TEAM=$APPLE_TEAM_ID" "CURRENT_PROJECT_VERSION=$build_number")
[ -n "${MARKETING_VERSION:-}" ] && overrides+=("MARKETING_VERSION=$MARKETING_VERSION")
[ -n "${ADA_SERVER_URL:-}" ] && overrides+=("ADA_SERVER_URL=$ADA_SERVER_URL")

auth=(-allowProvisioningUpdates
      -authenticationKeyPath "$key_path"
      -authenticationKeyID "$ASC_KEY_ID"
      -authenticationKeyIssuerID "$ASC_ISSUER_ID")

xcodegen generate --quiet

echo "== Archiving $scheme (build $build_number)"
xcodebuild archive -quiet -project Ada.xcodeproj -scheme "$scheme" -configuration Release \
  -destination "$destination" -archivePath "$work/Ada.xcarchive" \
  "${auth[@]}" "${overrides[@]}"

if [ "$platform" = ios ]; then
  # "Ada" in the share sheet: the extension must be inside the app, and both must be signed into the same
  # App Group, or shared files never reach the app. Stop here instead of uploading a build where sharing is broken.
  app="$work/Ada.xcarchive/Products/Applications/Ada.app"
  share="$app/PlugIns/AdaShare.appex"
  [ -d "$share" ] || { echo "The share extension is missing from the archive." >&2; exit 1; }
  for bundle in "$app" "$share"; do
    if ! codesign -d --entitlements - "$bundle" 2>/dev/null | grep -q "group\."; then
      echo "$(basename "$bundle") is not signed with the App Group. Register it in Apple's site (Apps/README.md, Part 1 step 1)." >&2
      exit 1
    fi
  done
fi

if [ "${DRY_RUN:-}" = "1" ]; then destination_key=export; else destination_key=upload; fi
cat > "$work/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>method</key><string>app-store-connect</string>
	<key>destination</key><string>$destination_key</string>
	<key>signingStyle</key><string>automatic</string>
	<key>teamID</key><string>$APPLE_TEAM_ID</string>
	<key>uploadSymbols</key><true/>
	<key>manageAppVersionAndBuildNumber</key><false/>
</dict>
</plist>
PLIST

echo "== Exporting ($destination_key)"
xcodebuild -exportArchive -archivePath "$work/Ada.xcarchive" -exportPath "$work/export" \
  -exportOptionsPlist "$work/ExportOptions.plist" "${auth[@]}"

if [ "${DRY_RUN:-}" = "1" ]; then
  mkdir -p build && cp -R "$work/export/." build/
  echo "Exported to Apps/build (not uploaded)."
else
  echo "Uploaded $scheme build $build_number. It appears in TestFlight after Apple finishes processing it (usually 5 to 30 minutes)."
fi
