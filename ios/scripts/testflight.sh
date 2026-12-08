#!/usr/bin/env bash
# Archives the app (Release) and uploads it to App Store Connect for TestFlight.
#
#   ios/scripts/testflight.sh                 # test, archive, upload
#   ios/scripts/testflight.sh --no-upload     # build the .ipa only, to check it
#   ios/scripts/testflight.sh --build 42      # pick the build number yourself
#   ios/scripts/testflight.sh --skip-tests    # skip the ChainCore tests
#
# Needs Xcode signed in to an Apple ID on team 9SLN3MCR92 (Xcode > Settings >
# Accounts); signing and the upload use that account. Release builds ignore
# Local.xcconfig, so the build always uses com.chainofcommand.game and the
# Render server.
#
# The build number defaults to the current time (YYYYMMDDHHMM): every upload
# needs a higher one, and this never needs a commit or collides between
# teammates. The version (MARKETING_VERSION) comes from the project.
set -euo pipefail

IOS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TEAM_ID="9SLN3MCR92"
BUILD_NUMBER="$(date +%Y%m%d%H%M)"
UPLOAD=1
RUN_TESTS=1

while [[ $# -gt 0 ]]; do
  case "$1" in
    --build) BUILD_NUMBER="${2:?--build needs a number}"; shift 2 ;;
    --no-upload) UPLOAD=0; shift ;;
    --skip-tests) RUN_TESTS=0; shift ;;
    -h|--help) sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown option: $1 (see --help)" >&2; exit 2 ;;
  esac
done

cd "$IOS_DIR"
BRANCH="$(git rev-parse --abbrev-ref HEAD)"
COMMIT="$(git rev-parse --short HEAD)"
VERSION="$(xcodebuild -project ChainOfCommand.xcodeproj -scheme ChainOfCommand -configuration Release \
  -showBuildSettings 2>/dev/null | awk -F' = ' '/ MARKETING_VERSION = /{print $2; exit}')"

echo "Chain of Command ${VERSION} (${BUILD_NUMBER}) from ${BRANCH} @ ${COMMIT}"

# What gets built is the working tree, so say so if it isn't what's committed.
if [[ -n "$(git status --porcelain -- .)" ]]; then
  echo "Warning: ios/ has uncommitted changes, and they'll be in this build:"
  git status --short -- .
fi
if [[ "$BRANCH" != "main" ]]; then
  echo "Warning: building from ${BRANCH}, not main."
fi
if [[ $UPLOAD == 1 ]]; then
  read -r -p "Upload this build to TestFlight? [y/N] " answer
  [[ "$answer" =~ ^[Yy]$ ]] || { echo "Cancelled."; exit 1; }
fi

if [[ $RUN_TESTS == 1 ]]; then
  echo "==> Running ChainCore tests"
  swift test --package-path ChainCore >/dev/null
fi

WORK_DIR="${TMPDIR:-/tmp}/coc-testflight-${BUILD_NUMBER}"
ARCHIVE="${WORK_DIR}/ChainOfCommand.xcarchive"
mkdir -p "$WORK_DIR"

echo "==> Archiving (log: ${WORK_DIR}/archive.log)"
xcodebuild archive \
  -project ChainOfCommand.xcodeproj -scheme ChainOfCommand -configuration Release \
  -destination 'generic/platform=iOS' -archivePath "$ARCHIVE" \
  -allowProvisioningUpdates \
  CURRENT_PROJECT_VERSION="$BUILD_NUMBER" >"${WORK_DIR}/archive.log" 2>&1 \
  || { tail -30 "${WORK_DIR}/archive.log"; echo "Archive failed." >&2; exit 1; }

# app-store-connect (not "TestFlight Internal Only"), so external groups can use it.
EXPORT_OPTIONS="${WORK_DIR}/ExportOptions.plist"
cat >"$EXPORT_OPTIONS" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>$([[ $UPLOAD == 1 ]] && echo upload || echo export)</string>
  <key>teamID</key><string>${TEAM_ID}</string>
  <key>signingStyle</key><string>automatic</string>
  <key>manageAppVersionAndBuildNumber</key><false/>
  <key>uploadSymbols</key><true/>
</dict>
</plist>
PLIST

echo "==> $([[ $UPLOAD == 1 ]] && echo Uploading || echo Exporting) (log: ${WORK_DIR}/export.log)"
xcodebuild -exportArchive \
  -archivePath "$ARCHIVE" -exportOptionsPlist "$EXPORT_OPTIONS" \
  -exportPath "${WORK_DIR}/export" -allowProvisioningUpdates >"${WORK_DIR}/export.log" 2>&1 \
  || { tail -30 "${WORK_DIR}/export.log"; echo "Export failed." >&2; exit 1; }

if [[ $UPLOAD == 1 ]]; then
  echo "Uploaded ${VERSION} (${BUILD_NUMBER})."
  echo "App Store Connect processes it for a few minutes, then add it to a group under"
  echo "TestFlight. External groups need Beta App Review for the first build of a version."
else
  echo "Built ${WORK_DIR}/export (not uploaded)."
fi
