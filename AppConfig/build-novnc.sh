#!/bin/sh
# Rebuilds novnc.bundle.js, the noVNC client the iPhone app's live browser window draws with.
# It is the same @novnc/novnc the web app uses (Web/package.json), bundled into one ES module the app
# can inline into its viewer page. Run from anywhere after `cd Web && npm ci`.
set -eu
root="$(cd "$(dirname "$0")/.." && pwd)"
here="$root/AppIOS/Features/Browser/Viewer"
web="$root/Web"
mkdir -p "$web/node_modules/.ios-viewer"
printf "import RFB from '@novnc/novnc'\nwindow.RFB = RFB\nwindow.dispatchEvent(new Event(\"rfb-ready\"))\n" > "$web/node_modules/.ios-viewer/entry.js"
cd "$web"
node_modules/.bin/rolldown node_modules/.ios-viewer/entry.js --format es --minify --file "$here/novnc.bundle.js"
printf '/* noVNC %s, MPL-2.0, https://github.com/novnc/noVNC */\n' "$(node -p "JSON.parse(require('fs').readFileSync('node_modules/@novnc/novnc/package.json','utf8')).version")" | cat - "$here/novnc.bundle.js" > "$here/novnc.tmp" && mv "$here/novnc.tmp" "$here/novnc.bundle.js"
