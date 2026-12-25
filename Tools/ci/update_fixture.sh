#!/bin/bash
# Makes what the Mac update test needs out of the app that was just built: a copy to be
# the app someone has, numbered build 1, and a folder that answers as GitHub would about
# a release holding the same app numbered build 999.
#
#   update_fixture.sh <built Tempo.app> <folder to make> <port the folder is served on>
set -euo pipefail

app="$1"
out="$2"
port="$3"

rm -rf "$out"
mkdir -p "$out/installed" "$out/newer" "$out/feed/releases" "$out/feed/actions/workflows/ci.yml"

# Changing the number breaks the app's signature, so each copy is signed again, the way
# the build signed it: to run on this Mac, by nobody in particular.
numbered() {
  ditto "$app" "$1"
  /usr/libexec/PlistBuddy -c "Set :TempoBuild $2" "$1/Contents/Info.plist"
  codesign --force --deep --sign - "$1" 2>&1 | tail -1
  codesign --verify --deep --strict "$1"
}
numbered "$out/installed/Tempo.app" 1
numbered "$out/newer/Tempo.app" 999

zip="$out/feed/Tempo-mac-999.zip"
ditto -c -k --sequesterRsrc --keepParent "$out/newer/Tempo.app" "$zip"
sum=$(shasum -a 256 "$zip" | cut -d' ' -f1)
size=$(stat -f%z "$zip")

cat > "$out/feed/releases/latest" <<JSON
{"tag_name": "mac-999", "name": "Build 999", "html_url": "http://127.0.0.1:$port/",
 "body": "Made by the tests, to see the app replace itself.",
 "assets": [{"name": "Tempo-mac-999.zip", "size": $size, "digest": "sha256:$sum",
             "browser_download_url": "http://127.0.0.1:$port/Tempo-mac-999.zip"}]}
JSON
echo '{"total_count": 0, "workflow_runs": []}' > "$out/feed/actions/workflows/ci.yml/runs"

ls -lh "$zip"
