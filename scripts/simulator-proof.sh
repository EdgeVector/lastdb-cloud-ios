#!/bin/bash
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
proof_root="${RUNNER_TEMP:?RUNNER_TEMP is required}/lastdb-cloud-ios-proof"
derived_data="${RUNNER_TEMP}/lastdb-cloud-ios-derived-data"
bundle_id="com.edgevector.lastdbcloud"
expected_stage="account_shell_not_configured"
device_id=""
summary_started=false

cleanup() {
  local proof_status="$1"
  local cleanup_status=0
  local device_state=""
  local shutdown_status=0
  local delete_status=0

  trap - EXIT
  set +e

  if [[ -n "$device_id" ]]; then
    if ! device_state="$(xcrun simctl list devices --json 2>/dev/null | jq -r --arg device_id "$device_id" \
      '[.. | objects | select(.udid? == $device_id)] | first | .state // empty')"; then
      printf 'Failed to read simulator state during cleanup for %s.\n' "$device_id" >&2
      cleanup_status=1
    elif [[ -z "$device_state" ]]; then
      printf 'Could not find job-owned simulator %s at the start of cleanup.\n' "$device_id" >&2
      cleanup_status=1
    fi

    if [[ "$device_state" != "Shutdown" ]]; then
      xcrun simctl shutdown "$device_id" >/dev/null 2>&1
      shutdown_status=$?
      if [[ $shutdown_status -ne 0 ]]; then
        printf 'Failed to shut down simulator %s (status %s).\n' "$device_id" "$shutdown_status" >&2
        cleanup_status=1
      fi
      if ! device_state="$(xcrun simctl list devices --json 2>/dev/null | jq -r --arg device_id "$device_id" \
        '[.. | objects | select(.udid? == $device_id)] | first | .state // empty')" \
        || [[ "$device_state" != "Shutdown" ]]; then
        printf 'Failed to verify simulator shutdown for %s (shutdown status %s, state %s).\n' \
          "$device_id" "$shutdown_status" "${device_state:-absent}" >&2
        cleanup_status=1
      fi
    fi

    xcrun simctl delete "$device_id" >/dev/null 2>&1
    delete_status=$?
    if [[ $delete_status -ne 0 ]]; then
      printf 'Failed to delete simulator %s (status %s).\n' "$device_id" "$delete_status" >&2
      cleanup_status=1
    fi

    if ! device_state="$(xcrun simctl list devices --json 2>/dev/null | jq -r --arg device_id "$device_id" \
      '[.. | objects | select(.udid? == $device_id)] | first | .state // empty')" \
      || [[ -n "$device_state" ]]; then
      printf 'Failed to verify simulator deletion for %s (delete status %s, state %s).\n' \
        "$device_id" "$delete_status" "${device_state:-unknown}" >&2
      cleanup_status=1
    elif [[ $cleanup_status -eq 0 ]]; then
      if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
        if [[ "$summary_started" == true ]]; then
          printf '\n- Cleanup verified: the job-owned simulator was shut down and removed.\n' >>"$GITHUB_STEP_SUMMARY"
        else
          printf '## Simulator proof cleanup\n\n- Cleanup verified: the job-owned simulator was shut down and removed.\n' \
            >>"$GITHUB_STEP_SUMMARY"
        fi
      fi
      printf 'Verified removal of job-owned simulator %s.\n' "$device_id"
    fi
  fi

  if [[ $cleanup_status -ne 0 ]]; then
    if [[ $proof_status -ne 0 ]]; then
      printf 'Proof failed with status %s before simulator cleanup also failed.\n' "$proof_status" >&2
      exit "$proof_status"
    fi
    exit "$cleanup_status"
  fi

  exit "$proof_status"
}
trap 'cleanup "$?"' EXIT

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
  printf '%s\n' \
    '## Simulator proof' \
    '' \
    '- Built, installed, and launched on a job-owned simulator.' \
    "- Exact stage after the account shell appeared: \`$actual_stage\`" >>"$GITHUB_STEP_SUMMARY"
  summary_started=true
fi
