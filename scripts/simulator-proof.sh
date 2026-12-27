#!/bin/bash
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
proof_root="${RUNNER_TEMP:?RUNNER_TEMP is required}/lastdb-cloud-ios-proof"
derived_data="${RUNNER_TEMP}/lastdb-cloud-ios-derived-data"
bundle_id="com.edgevector.lastdbcloud"
expected_stage="account_shell_not_configured"
device_id=""

cleanup() {
  if [[ -n "$device_id" ]]; then
    xcrun simctl shutdown "$device_id" >/dev/null 2>&1 || true
    xcrun simctl delete "$device_id" >/dev/null 2>&1 || true
  fi
}
trap cleanup EXIT

mkdir -p "$proof_root"

runtime_id="$(xcrun simctl list runtimes --json | jq -r '[.runtimes[] | select(.isAvailable and (.identifier | contains("iOS")))] | last | .identifier')"
device_type="$(xcrun simctl list devicetypes --json | jq -r '[.devicetypes[] | select(.identifier | contains("iPhone"))] | last | .identifier')"
[[ -n "$runtime_id" && "$runtime_id" != null ]]
[[ -n "$device_type" && "$device_type" != null ]]

device_id="$(xcrun simctl create "LastDB Cloud CI ${GITHUB_RUN_ID:-local}" "$device_type" "$runtime_id")"
xcrun simctl boot "$device_id"
xcrun simctl bootstatus "$device_id" -b

xcodebuild \
  -project "$repo_root/LastDBCloud.xcodeproj" \
  -scheme LastDBCloud \
  -configuration Debug \
  -destination "platform=iOS Simulator,id=$device_id" \
  -derivedDataPath "$derived_data" \
  CODE_SIGNING_ALLOWED=NO \
  build >"${RUNNER_TEMP}/lastdb-cloud-ios-xcodebuild.log"

app_path="$derived_data/Build/Products/Debug-iphonesimulator/LastDBCloud.app"
xcrun simctl install "$device_id" "$app_path"
xcrun simctl launch "$device_id" "$bundle_id" --proof-stage-reporting

container="$(xcrun simctl get_app_container "$device_id" "$bundle_id" data)"
preferences="$container/Library/Preferences/$bundle_id.plist"
actual_stage=""
for _ in {1..30}; do
  if [[ -f "$preferences" ]]; then
    actual_stage="$(plutil -extract proofStage raw -o - "$preferences" 2>/dev/null || true)"
  fi
  [[ "$actual_stage" == "$expected_stage" ]] && break
  sleep 1
done

printf '%s\n' "$actual_stage" >"$proof_root/stage.txt"
[[ "$actual_stage" == "$expected_stage" ]]
xcrun simctl io "$device_id" screenshot "$proof_root/account-shell.png"

if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
  printf '## Simulator proof\n\n- Built, installed, and launched on a job-owned simulator.\n- Exact stage: `%s`\n- The owned simulator is removed by the cleanup trap.\n' "$actual_stage" >>"$GITHUB_STEP_SUMMARY"
fi
