#!/bin/zsh
# Ship build 2026123001: main (build 2026101101) plus QuickBooks customer sync
# and the Technician Availability crash fix. Run on the Mac after the pull
# request's checks pass. It archives the pushed branch, so main need not change,
# and it pushes nothing to GitHub. Install the result from TestFlight only;
# never install a dev-signed build on the production iPad or iPhone.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
BUILD=2026123001
BRANCH=claude/customer-sync-app-20261230
P8="$HOME/.appstoreconnect/private_keys/AuthKey_7YBP3GY874.p8"
[ -f "$P8" ] || { echo "App Store Connect key not found: $P8"; exit 1; }
KEY=(-allowProvisioningUpdates -authenticationKeyPath "$P8" -authenticationKeyID 7YBP3GY874 -authenticationKeyIssuerID 08292696-bd8c-4732-9976-2ad43c1a39aa)
OUT="${TMPDIR:-/tmp}/ship-$BUILD"
WT="$OUT/worktree"
mkdir -p "$OUT"

git fetch origin "+refs/heads/$BRANCH:refs/remotes/origin/$BRANCH"
[ -d "$WT" ] && git worktree remove --force "$WT"
git worktree add --detach "$WT" "origin/$BRANCH"
cd "$WT"
[ "$(grep -c "CURRENT_PROJECT_VERSION = $BUILD;" 'GunnAire Ops.xcodeproj/project.pbxproj')" = 6 ] \
  || { echo "The branch is not build $BUILD"; exit 1; }
git merge-base --is-ancestor 22a78b4 HEAD \
  || { echo "The branch does not contain main at 22a78b4 (build 2026101101)"; exit 1; }
echo "Archiving $(git rev-parse HEAD) as build $BUILD"

fail() { echo "$1 failed. Log: $2"; grep -E "error:|FAILED" "$2" | tail -10; exit 1; }
xcodebuild archive -project "GunnAire Ops.xcodeproj" -scheme "GunnAire Ops" \
  -configuration Release -destination 'generic/platform=iOS' \
  -archivePath "$OUT/GunnAireOps-$BUILD.xcarchive" "${KEY[@]}" > "$OUT/archive.log" 2>&1 \
  || fail Archive "$OUT/archive.log"
echo "Archive succeeded"

xcodebuild -exportArchive -archivePath "$OUT/GunnAireOps-$BUILD.xcarchive" \
  -exportOptionsPlist TestFlightExportOptions.plist -exportPath "$OUT/export" "${KEY[@]}" \
  > "$OUT/export.log" 2>&1 || fail Upload "$OUT/export.log"
grep -E "EXPORT SUCCEEDED|Upload succeeded" "$OUT/export.log"

cd "$ROOT"
git worktree remove --force "$WT"
