#!/bin/bash
# Publishes a build that CI already made and tested as a GitHub release. Nothing is built
# here: the files are the ones the tests ran against, under the number they were given.
# Mac apps in use look at the releases and install a newer one by themselves, so running
# this is what sends an update out.
#
#   release.sh [--dry-run]
#
# From the environment:
#   BUILD   the number of a green CI run on main; empty for the newest
#   NOTES   what is new, as people read it in the app; empty to list the changes since
#           the release before
#   DRAFT   "true" to make a draft, which nobody is offered until it is published by hand
# and GH_TOKEN and GH_REPO for gh. Run from a full clone, for the list of changes.
#
# With --dry-run everything is found, fetched and checked, and the release is not made.
set -euo pipefail

dry=false
[ "${1:-}" = "--dry-run" ] && dry=true
build="${BUILD:-}"
notes="${NOTES:-}"
draft="${DRAFT:-false}"

stop() {
  echo "::error::$1"
  exit 1
}

if [ -n "$build" ] && ! [[ "$build" =~ ^[0-9]+$ ]]; then
  stop "A build is a number, the one shown as #27 on a CI run. Got: $build"
fi

# Only a run of CI on main that passed is a build to release.
runs=$(gh run list --workflow ci.yml --branch main --event push --status success --limit 300 \
  --json databaseId,number,headSha)
if [ -z "$build" ]; then
  pick=$(jq -c 'max_by(.number) // empty' <<<"$runs")
  [ -n "$pick" ] || stop "No run of CI on main has passed yet."
else
  pick=$(jq -c --argjson n "$build" 'map(select(.number == $n))[0] // empty' <<<"$runs")
  [ -n "$pick" ] || stop "CI run #$build is not a run on main that passed, or it is too old to find."
fi
id=$(jq -r .databaseId <<<"$pick")
number=$(jq -r .number <<<"$pick")
sha=$(jq -r .headSha <<<"$pick")
tag="build-$number"
echo "Build $number, made by run $id from $sha"

if gh api "repos/$GH_REPO/releases/tags/$tag" >/dev/null 2>&1; then
  stop "Build $number is already released as $tag."
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
gh run download "$id" --name Tempo-mac-unsigned --dir "$work/mac" \
  || stop "The Mac app of build $number could not be fetched. Builds are kept for 90 days; release a newer one."
zip="$work/mac/Tempo-mac-$number.zip"
[ -f "$zip" ] || stop "Build $number has no Tempo-mac-$number.zip. Builds before the app could update itself were not numbered."

# The app tells which build a release holds by the name of the file, then checks that
# the app inside says the same. A file that fails that here would fail it everywhere.
python3 - "$zip" "$number" <<'PY' || stop "The app inside the file is not build $number of Tempo."
import plistlib
import sys
import zipfile

with zipfile.ZipFile(sys.argv[1]) as archive:
    info = plistlib.loads(archive.read("Tempo.app/Contents/Info.plist"))
found = (info.get("CFBundleIdentifier"), info.get("TempoBuild"))
print("inside the file:", found)
sys.exit(0 if found == ("app.tempo.player", sys.argv[2]) else 1)
PY

files=("$zip")
# The iPhone build of the same run goes along when the run still has it.
if gh run download "$id" --name Tempo-unsigned-ipa --dir "$work/ios" 2>/dev/null \
  && [ -f "$work/ios/Tempo-unsigned.ipa" ]; then
  files+=("$work/ios/Tempo-unsigned.ipa")
fi

# The newest build already out, going by the tags this script gives its releases.
newest=$(gh api "repos/$GH_REPO/releases?per_page=100" --jq \
  '[.[] | select(.draft or .prerelease | not) | .tag_name | select(test("^build-[0-9]+$")) | ltrimstr("build-") | tonumber] | max // 0')

if [ -z "$notes" ]; then
  # The changes since the release before, without the ones nobody using the app sees.
  if [ "$newest" -gt 0 ] && [ "$newest" -lt "$number" ] && git rev-parse -q --verify "refs/tags/build-$newest^{commit}" >/dev/null; then
    range=("build-$newest..$sha")
  else
    range=(-n 15 "$sha")
  fi
  notes=$(git log --no-merges --format=%s "${range[@]}" \
    | grep -Ev '^\[(ci|docs|tools)(,(ci|docs|tools))*\]' \
    | sed -e 's/^\[[^]]*\] //' -e 's/^/- /' | head -30 || true)
  [ -n "$notes" ] || notes="Small fixes."
fi

args=("$tag" "${files[@]}" --target "$sha" --title "Build $number" --notes "$notes")
[ "$draft" = "true" ] && args+=(--draft)
# Released out of order, an older build must not become the one apps are pointed at.
[ "$newest" -gt "$number" ] && args+=(--latest=false)

echo "Files:"
ls -lh "${files[@]}"
echo "Notes:"
echo "$notes"

if $dry; then
  printf 'Dry run. Would run: gh release create'
  printf ' %q' "${args[@]}"
  echo
  exit 0
fi

url=$(gh release create "${args[@]}")
echo "$url"
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  if [ "$draft" = "true" ]; then
    echo "Build $number is a draft: $url. Nobody is offered it until you publish it there." >> "$GITHUB_STEP_SUMMARY"
  else
    echo "Build $number is released: $url. Mac apps on an older build offer it the next time they open." >> "$GITHUB_STEP_SUMMARY"
  fi
fi
