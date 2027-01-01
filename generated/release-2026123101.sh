#!/bin/zsh
# Ship build 2026123101 from main: the #102 working line (field workflows,
# PR 114 crash and layout fixes, PR 109 QuickBooks history fix, PR 111
# customer sync). Run on the Mac that holds the App Store Connect key, after
# main contains this build. It pushes nothing to GitHub and leaves your
# current checkout alone. Install the result from TestFlight only.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
BUILD=2026123101
TEAM=7C4B3RR7RD
CONTAINER=iCloud.com.gunnaire.businesssuite
P8="$HOME/.appstoreconnect/private_keys/AuthKey_7YBP3GY874.p8"
[ -f "$P8" ] || { echo "App Store Connect key not found: $P8"; exit 1; }
KEY=(-allowProvisioningUpdates -authenticationKeyPath "$P8" -authenticationKeyID 7YBP3GY874 -authenticationKeyIssuerID 08292696-bd8c-4732-9976-2ad43c1a39aa)
OUT="${TMPDIR:-/tmp}/ship-$BUILD"
WT="$OUT/worktree"
mkdir -p "$OUT"

# 1. TestFlight builds use the Production iCloud database. A field the app
#    writes that Production lacks can stop that device's iCloud uploads, so
#    check the twelve fields CloudKitSchemaSeed lists before uploading.
FIELDS=(CD_googleEventConfirmedAt CD_googleCalendarPendingAt CD_collectionAttemptID
  CD_providerPaymentStatus CD_quickBooksPaymentReviewJSON CD_milestoneDraftReceiptJSON
  CD_quickBooksCatalogReceiptJSON CD_quickBooksInventorySetupJSON CD_quickBooksCatalogDetailsJSON
  CD_deviceClockDriftSeconds CD_clockDriftFlaggedForReview CD_sharedCompanyUploadOperationID)
SCHEMA="$OUT/production-schema.ckdb"
if xcrun cktool export-schema --team-id "$TEAM" --container-id "$CONTAINER" \
     --environment production --output-file "$SCHEMA" > "$OUT/schema.log" 2>&1; then
  missing=()
  for f in "${FIELDS[@]}"; do grep -q "$f" "$SCHEMA" || missing+=("$f"); done
  if (( ${#missing} )); then
    echo "Production iCloud schema is missing: ${missing[*]}"
    echo "Register them in Development (Debug build > Seed Development schema),"
    echo "then CloudKit Console > Deploy Schema Changes, and run this again."
    exit 1
  fi
  echo "Production iCloud schema has all ${#FIELDS} fields"
else
  echo "Could not read the Production iCloud schema with cktool (log: $OUT/schema.log)."
  echo "In CloudKit Console > $CONTAINER > Production > Record Types, check these fields:"
  printf '  %s\n' "${FIELDS[@]}"
  read "answer?Are all twelve present in Production? Type yes to continue: "
  [ "$answer" = yes ] || { echo "Stopped before building."; exit 1; }
fi

# 2. Archive exactly what is on main.
git fetch origin "+refs/heads/main:refs/remotes/origin/main"
[ -d "$WT" ] && git worktree remove --force "$WT"
git worktree add --detach "$WT" origin/main
cd "$WT"
[ "$(grep -c "CURRENT_PROJECT_VERSION = $BUILD;" 'GunnAire Ops.xcodeproj/project.pbxproj')" = 6 ] \
  || { echo "main is not build $BUILD yet"; exit 1; }
echo "Archiving $(git rev-parse HEAD) as build $BUILD"

fail() { echo "$1 failed. Log: $2"; grep -E "error:|FAILED" "$2" | tail -10; exit 1; }
xcodebuild archive -project "GunnAire Ops.xcodeproj" -scheme "GunnAire Ops" \
  -configuration Release -destination 'generic/platform=iOS' \
  -archivePath "$OUT/GunnAireOps-$BUILD.xcarchive" "${KEY[@]}" > "$OUT/archive.log" 2>&1 \
  || fail Archive "$OUT/archive.log"
echo "Archive succeeded"

# 3. Upload to TestFlight.
xcodebuild -exportArchive -archivePath "$OUT/GunnAireOps-$BUILD.xcarchive" \
  -exportOptionsPlist TestFlightExportOptions.plist -exportPath "$OUT/export" "${KEY[@]}" \
  > "$OUT/export.log" 2>&1 || fail Upload "$OUT/export.log"
grep -E "EXPORT SUCCEEDED|Upload succeeded" "$OUT/export.log"

cd "$ROOT"
git worktree remove --force "$WT"
