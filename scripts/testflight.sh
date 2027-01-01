#!/bin/bash
# Archive LastDBCloud for a device, sign it with the team's certificates
# through the App Store Connect API key, and upload it to TestFlight.
#
# Needs ASC_KEY_ID, ASC_ISSUER_ID, ASC_PRIVATE_KEY (the .p8 text), APPLE_TEAM_ID,
# and BUILD_NUMBER. All temporary build and key files live in a private
# temporary directory outside the repository working tree and are deleted on
# exit. Nothing here prints the key.
#
# LASTDB_CLOUD_UNSIGNED=1 archives without signing and stops before the upload.
# It needs no key and checks that the device archive compiles, links, and
# packages the app icon and privacy manifest.

set -euo pipefail

ROOT=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
WORK=$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/lastdb-cloud-testflight.XXXXXX")
chmod 700 "$WORK"
cleanup() {
  rm -rf "$WORK"
}
trap cleanup EXIT

run_xcodebuild() {
  local phase="$1"
  local log_file="$WORK/xcodebuild-${phase}.log"
  shift

  set +e
  xcodebuild "$@" >"$log_file" 2>&1
  local xcodebuild_status=$?
  set -e

  if [[ $xcodebuild_status -ne 0 ]]; then
    local swift_diagnostic=""
    local selector_succeeded=false
    if swift_diagnostic="$(awk '
      {
        marker = ": error: "
        marker_position = index($0, marker)
        if (marker_position == 0) {
          next
        }
        location = substr($0, 1, marker_position - 1)
        if (location !~ /\.swift:[[:digit:]]+:[[:digit:]]+$/) {
          next
        }
        sub(/^[[:space:]]*/, "", location)
        sub(/^.*\//, "", location)
        message = substr($0, marker_position + length(marker))
        print location marker message
        exit
      }
    ' "$log_file" 2>/dev/null)"; then
      selector_succeeded=true
    fi
    if [[ "$selector_succeeded" != true ]]; then
      printf 'xcodebuild (%s) failed with status %s; Swift compiler diagnostic selection failed.\n' \
        "$phase" "$xcodebuild_status" >&2
    elif [[ -n "$swift_diagnostic" ]]; then
      printf 'Swift compiler diagnostic:\n%s\n' "$swift_diagnostic" >&2
    else
      printf 'xcodebuild (%s) failed with status %s; no Swift compiler diagnostic was found.\n' \
        "$phase" "$xcodebuild_status" >&2
    fi
    if [[ "$phase" == "export" ]]; then
      # Signing and upload errors come from Apple, not from the compiler. These
      # lines say what Apple refused, without paths or the rest of the log.
      awk '/^error: / && !/\/(Users|private|var)\// && shown < 10 { print substr($0, 1, 500); shown++ }' \
        "$log_file" >&2 || true
    fi
    printf 'Raw xcodebuild output remained in the runner temporary directory until cleanup.\n' >&2
    exit "$xcodebuild_status"
  fi
}

ARCHIVE=(
  archive
  -project "$ROOT/LastDBCloud.xcodeproj"
  -scheme LastDBCloud
  -configuration Release
  -destination 'generic/platform=iOS'
  -destination-timeout 180
  -archivePath "$WORK/LastDBCloud.xcarchive"
  -derivedDataPath "$WORK/DerivedData-device"
)

if [[ "${LASTDB_CLOUD_UNSIGNED:-0}" == "1" ]]; then
  run_xcodebuild unsigned-archive "${ARCHIVE[@]}" \
    CODE_SIGNING_ALLOWED=NO \
    CODE_SIGNING_REQUIRED=NO \
    CURRENT_PROJECT_VERSION="${BUILD_NUMBER:-1}"
  APP="$WORK/LastDBCloud.xcarchive/Products/Applications/LastDBCloud.app"
  if [[ ! -x "$APP/LastDBCloud" ]]; then
    echo "the archive has no app binary" >&2
    exit 1
  fi
  if ! lipo -info "$APP/LastDBCloud" >/dev/null 2>&1; then
    echo "the archive app binary could not be inspected" >&2
    exit 1
  fi
  if [[ ! -s "$APP/Assets.car" ]]; then
    echo "the archive has no compiled app icon" >&2
    exit 1
  fi
  if [[ ! -s "$APP/PrivacyInfo.xcprivacy" ]]; then
    echo "the archive has no privacy manifest" >&2
    exit 1
  fi
  echo "unsigned device archive built; nothing uploaded"
  exit 0
fi

for name in ASC_KEY_ID ASC_ISSUER_ID ASC_PRIVATE_KEY APPLE_TEAM_ID BUILD_NUMBER; do
  if [[ -z "${!name:-}" ]]; then
    echo "$name is not set" >&2
    exit 1
  fi
done
if [[ ! "$BUILD_NUMBER" =~ ^[0-9]+$ ]]; then
  echo "BUILD_NUMBER is not a number" >&2
  exit 1
fi

KEY_PATH="$WORK/AuthKey_${ASC_KEY_ID}.p8"
(umask 077 && printf '%s\n' "$ASC_PRIVATE_KEY" > "$KEY_PATH")
chmod 600 "$KEY_PATH"
AUTH=(
  -allowProvisioningUpdates
  -authenticationKeyPath "$KEY_PATH"
  -authenticationKeyID "$ASC_KEY_ID"
  -authenticationKeyIssuerID "$ASC_ISSUER_ID"
)

# The archive is not signed. A signed archive on a fresh runner would create a
# new development certificate in the account on every release; the export below
# signs the app once with the team's cloud-managed distribution certificate.
run_xcodebuild archive "${ARCHIVE[@]}" \
  DEVELOPMENT_TEAM="$APPLE_TEAM_ID" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  CURRENT_PROJECT_VERSION="$BUILD_NUMBER"

(umask 077 && cat > "$WORK/ExportOptions.plist" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>upload</string>
  <key>teamID</key><string>${APPLE_TEAM_ID}</string>
  <key>signingStyle</key><string>automatic</string>
  <key>testFlightInternalTestingOnly</key><true/>
  <key>uploadSymbols</key><true/>
  <key>manageAppVersionAndBuildNumber</key><false/>
</dict>
</plist>
EOF
)

run_xcodebuild export -exportArchive \
  -archivePath "$WORK/LastDBCloud.xcarchive" \
  -exportOptionsPlist "$WORK/ExportOptions.plist" \
  -exportPath "$WORK/export" \
  "${AUTH[@]}"

echo "uploaded LastDBCloud build $BUILD_NUMBER to TestFlight (internal testers)"
