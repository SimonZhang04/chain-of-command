#!/usr/bin/env bash
# Archives the app (Release), uploads it to App Store Connect for TestFlight,
# and bumps the build number (and, if asked, the version) in the project.
#
#   ios/scripts/testflight.sh               # new build, same version: 0.1.0 (3) -> 0.1.0 (4)
#   ios/scripts/testflight.sh --minor       # minor release: 0.1.0 -> 0.1.1
#   ios/scripts/testflight.sh --major       # major release: 0.1.0 -> 0.2.0
#   ios/scripts/testflight.sh --no-upload   # build the .ipa only; changes nothing
#   ios/scripts/testflight.sh --skip-tests  # skip the ChainCore tests
#
# The build number goes up by one every upload. A new version needs Beta App
# Review before external testers get it; more builds of a version usually
# don't. After a successful upload the new numbers are written to
# project.pbxproj, and (when run on main) the script offers to commit and push
# that as "Release <version> (<build>)", so the next upload starts from them.
#
# Needs Xcode signed in to an Apple ID on team 9SLN3MCR92 (Xcode > Settings >
# Accounts); signing and the upload use that account. Release builds ignore
# Local.xcconfig, so the build always uses com.chainofcommand.game and the
# Render server.
set -euo pipefail

IOS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
PROJECT_FILE="ChainOfCommand.xcodeproj/project.pbxproj"
TEAM_ID="9SLN3MCR92"
RELEASE="build"
UPLOAD=1
RUN_TESTS=1

while [[ $# -gt 0 ]]; do
  case "$1" in
    --major) RELEASE="major"; shift ;;
    --minor) RELEASE="minor"; shift ;;
    --no-upload) UPLOAD=0; shift ;;
    --skip-tests) RUN_TESTS=0; shift ;;
    -h|--help) sed -n '2,21p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown option: $1 (see --help)" >&2; exit 2 ;;
  esac
done

cd "$IOS_DIR"
BRANCH="$(git rev-parse --abbrev-ref HEAD)"
COMMIT="$(git rev-parse --short HEAD)"

# Current values: the app target's (every configuration has the same ones).
OLD_VERSION="$(awk -F' = |;' '/MARKETING_VERSION = /{print $2; exit}' "$PROJECT_FILE")"
OLD_BUILD="$(awk -F' = |;' '/CURRENT_PROJECT_VERSION = /{print $2; exit}' "$PROJECT_FILE")"
if [[ ! "$OLD_BUILD" =~ ^[0-9]+$ ]] || [[ ! "$OLD_VERSION" =~ ^([0-9]+)\.([0-9]+)\.([0-9]+)$ ]]; then
  echo "Couldn't read the version (${OLD_VERSION}) or build number (${OLD_BUILD}) from ${PROJECT_FILE}." >&2
  exit 1
fi
# (The version check runs last so BASH_REMATCH holds its parts.)
MAJOR="${BASH_REMATCH[1]}" MINOR="${BASH_REMATCH[2]}" PATCH="${BASH_REMATCH[3]}"
case "$RELEASE" in
  major) VERSION="${MAJOR}.$((MINOR + 1)).0" ;;
  minor) VERSION="${MAJOR}.${MINOR}.$((PATCH + 1))" ;;
  *) VERSION="$OLD_VERSION" ;;
esac
BUILD_NUMBER=$((OLD_BUILD + 1))

echo "Chain of Command ${OLD_VERSION} (${OLD_BUILD}) -> ${VERSION} (${BUILD_NUMBER}), $([[ $RELEASE == build ]] && echo "new build" || echo "${RELEASE} release"), from ${BRANCH} @ ${COMMIT}"

# Whether project.pbxproj already had edits: if so, the release commit would
# sweep them in, so it's left to you.
PROJECT_FILE_CLEAN=1
git diff --quiet HEAD -- "$PROJECT_FILE" || PROJECT_FILE_CLEAN=0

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

WORK_DIR="${TMPDIR:-/tmp}/coc-testflight-${VERSION}-${BUILD_NUMBER}"
ARCHIVE="${WORK_DIR}/ChainOfCommand.xcarchive"
mkdir -p "$WORK_DIR"

if [[ $RUN_TESTS == 1 ]]; then
  echo "==> Running ChainCore tests (log: ${WORK_DIR}/tests.log)"
  swift test --package-path ChainCore >"${WORK_DIR}/tests.log" 2>&1 \
    || { tail -30 "${WORK_DIR}/tests.log"; echo "Tests failed." >&2; exit 1; }
fi

echo "==> Archiving (log: ${WORK_DIR}/archive.log)"
xcodebuild archive \
  -project ChainOfCommand.xcodeproj -scheme ChainOfCommand -configuration Release \
  -destination 'generic/platform=iOS' -archivePath "$ARCHIVE" \
  -allowProvisioningUpdates \
  MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD_NUMBER" >"${WORK_DIR}/archive.log" 2>&1 \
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

# Commits the new version and build number and pushes them to main, if the
# you agree; otherwise says how. Uploading from another branch leaves the
# commit on that branch (it reaches main when the branch merges).
record_release() {
  local message="Release ${VERSION} (${BUILD_NUMBER})"
  local manual="  git commit -m \"${message}\" -- ios/${PROJECT_FILE}"
  if [[ "$BRANCH" != "main" ]]; then
    echo "Built from ${BRANCH}: commit it there. Until it reaches main, an upload from main"
    echo "would reuse build ${BUILD_NUMBER} and be rejected."
    echo "$manual"
    return
  fi
  if [[ $PROJECT_FILE_CLEAN == 0 ]]; then
    echo "${PROJECT_FILE} had other uncommitted edits before this run, so it isn't committed"
    echo "automatically. Drop the other edits, then:"
    echo "$manual && git push origin main"
    return
  fi
  read -r -p "Commit \"${message}\" and push it to main? [y/N] " answer
  if [[ ! "$answer" =~ ^[Yy]$ ]]; then
    echo "Not committed. Before the next upload:"
    echo "$manual && git push origin main"
    return
  fi
  git commit -q -m "$message" -- "$PROJECT_FILE"
  if git push -q origin main; then
    echo "Pushed \"${message}\" to main."
  else
    echo "Committed, but the push failed (main may have moved on). Run:" >&2
    echo "  git pull --rebase origin main && git push origin main" >&2
  fi
}

if [[ $UPLOAD == 1 ]]; then
  # Uploaded: this version and build number are used up, so record them.
  sed -i '' -E \
    -e "s/MARKETING_VERSION = ${OLD_VERSION//./\\.};/MARKETING_VERSION = ${VERSION};/" \
    -e "s/CURRENT_PROJECT_VERSION = ${OLD_BUILD};/CURRENT_PROJECT_VERSION = ${BUILD_NUMBER};/" \
    "$PROJECT_FILE"
  echo "Uploaded ${VERSION} (${BUILD_NUMBER}), and set it in ${PROJECT_FILE}."
  record_release
  echo "App Store Connect processes it for a few minutes, then add it to a group under"
  echo "TestFlight. External groups need Beta App Review for the first build of a new version."
else
  echo "Built ${WORK_DIR}/export (not uploaded)."
fi
