#!/bin/bash
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
proof_root="${RUNNER_TEMP:?RUNNER_TEMP is required}/lastdb-cloud-ios-proof"
derived_data="${RUNNER_TEMP}/lastdb-cloud-ios-derived-data"
xcodebuild_log="${RUNNER_TEMP}/lastdb-cloud-ios-xcodebuild.log"
bundle_id="com.edgevector.lastdbcloud"
expected_account_stage="account_not_connected"
expected_storekit_stage="storekit_unconfigured"
expected_catalog_stage="catalog_not_configured"
expected_sync_stage="direct_sync_unconfigured"
device_name="LastDB Cloud CI ${GITHUB_RUN_ID:-local}-${GITHUB_RUN_ATTEMPT:-0}"
device_id=""
summary_started=false

mkdir -p "$proof_root"
: >"$proof_root/cloud-stages.txt"
: >"$proof_root/catalog-stage.txt"
: >"$proof_root/sync-stage.txt"

device_record() {
  xcrun simctl list devices --json | jq -c --arg device_id "$1" \
    '[.devices | to_entries[]
      | .key as $runtime_id
      | .value[]
      | select(.udid == $device_id)
      | . + {runtimeIdentifier: $runtime_id}]
     | first // null'
}

cleanup() {
  local proof_status="$1"
  local cleanup_status=0
  local current_device=""
  local current_name=""
  local device_state=""
  local shutdown_status=0
  local delete_status=0

  trap - EXIT
  set +e

  if [[ -n "$device_id" ]]; then
    if ! current_device="$(device_record "$device_id" 2>/dev/null)"; then
      printf 'Failed to read simulator state during cleanup for %s.\n' "$device_id" >&2
      cleanup_status=1
    elif [[ "$current_device" == null ]]; then
      printf 'Could not find job-owned simulator %s at the start of cleanup.\n' "$device_id" >&2
      cleanup_status=1
    else
      current_name="$(jq -r '.name // empty' <<<"$current_device")"
      device_state="$(jq -r '.state // empty' <<<"$current_device")"
      if [[ "$current_name" != "$device_name" ]]; then
        printf 'Refusing to clean up simulator %s because its name is %s, not %s.\n' \
          "$device_id" "${current_name:-absent}" "$device_name" >&2
        cleanup_status=1
      else
        if [[ "$device_state" != "Shutdown" ]]; then
          xcrun simctl shutdown "$device_id" >/dev/null 2>&1
          shutdown_status=$?
          if [[ $shutdown_status -ne 0 ]]; then
            printf 'Failed to shut down simulator %s (status %s).\n' "$device_id" "$shutdown_status" >&2
            cleanup_status=1
          fi
        fi

        if ! current_device="$(device_record "$device_id" 2>/dev/null)" \
          || [[ "$current_device" == null ]] \
          || [[ "$(jq -r '.name // empty' <<<"$current_device")" != "$device_name" ]] \
          || [[ "$(jq -r '.state // empty' <<<"$current_device")" != "Shutdown" ]]; then
          printf 'Failed to verify shutdown of job-owned simulator %s (shutdown status %s).\n' \
            "$device_id" "$shutdown_status" >&2
          cleanup_status=1
        else
          xcrun simctl delete "$device_id" >/dev/null 2>&1
          delete_status=$?
          if [[ $delete_status -ne 0 ]]; then
            printf 'Failed to delete simulator %s (status %s).\n' "$device_id" "$delete_status" >&2
            cleanup_status=1
          fi

          if ! current_device="$(device_record "$device_id" 2>/dev/null)" \
            || [[ "$current_device" != null ]]; then
            printf 'Failed to verify simulator deletion for %s (delete status %s).\n' \
              "$device_id" "$delete_status" >&2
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
      fi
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

runtime_id="$(xcrun simctl list runtimes --json | jq -r \
  '[.runtimes[] | select(.isAvailable and (.identifier | contains("iOS")))]
   | sort_by(.version | split(".") | map(tonumber)) | last | .identifier // empty')"
[[ -n "$runtime_id" && "$runtime_id" != null ]]
device_type="$(xcrun simctl list devices available --json | jq -r --arg runtime_id "$runtime_id" \
  '[.devices[$runtime_id][]?
    | select(.isAvailable != false)
    | .deviceTypeIdentifier
    | select(startswith("com.apple.CoreSimulator.SimDeviceType.iPhone-"))]
   | unique | sort | first // empty')"
[[ -n "$device_type" && "$device_type" != null ]]

created_device_id=""
if ! created_device_id="$(xcrun simctl create "$device_name" "$device_type" "$runtime_id" 2>&1)"; then
  printf 'Failed to create the job-owned simulator: %s\n' "$created_device_id" >&2
  exit 1
fi
if [[ ! "$created_device_id" =~ ^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$ ]]; then
  printf 'Simulator creation returned an invalid UDID: %s\n' "$created_device_id" >&2
  exit 1
fi
device_id="$created_device_id"
created_device="$(device_record "$device_id")"
if [[ "$created_device" == null ]] \
  || [[ "$(jq -r '.name // empty' <<<"$created_device")" != "$device_name" ]] \
  || [[ "$(jq -r '.deviceTypeIdentifier // empty' <<<"$created_device")" != "$device_type" ]] \
  || [[ "$(jq -r '.runtimeIdentifier // empty' <<<"$created_device")" != "$runtime_id" ]]; then
  printf 'Created simulator %s did not match the requested job-owned device.\n' "$device_id" >&2
  exit 1
fi
xcrun simctl boot "$device_id"
xcrun simctl bootstatus "$device_id" -b

set +e
xcodebuild \
  -project "$repo_root/LastDBCloud.xcodeproj" \
  -scheme LastDBCloud \
  -configuration Debug \
  -destination "platform=iOS Simulator,id=$device_id" \
  -derivedDataPath "$derived_data" \
  CODE_SIGNING_ALLOWED=NO \
  build >"$xcodebuild_log" 2>&1
xcodebuild_status=$?
set -e

if [[ $xcodebuild_status -ne 0 ]]; then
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
  ' "$xcodebuild_log" 2>/dev/null)"; then
    selector_succeeded=true
  else
    selector_succeeded=false
  fi
  if [[ "$selector_succeeded" != true ]]; then
    printf 'xcodebuild failed with status %s; Swift compiler diagnostic selection failed.\n' \
      "$xcodebuild_status" >&2
  elif [[ -n "$swift_diagnostic" ]]; then
    printf 'Swift compiler diagnostic:\n%s\n' "$swift_diagnostic" >&2
  else
    printf 'xcodebuild failed with status %s; no Swift compiler diagnostic was found.\n' \
      "$xcodebuild_status" >&2
  fi
  printf 'Raw xcodebuild output remains in the runner temporary directory.\n' >&2
  exit "$xcodebuild_status"
fi

app_path="$derived_data/Build/Products/Debug-iphonesimulator/LastDBCloud.app"
xcrun simctl install "$device_id" "$app_path"
xcrun simctl launch "$device_id" "$bundle_id" --proof-stage-reporting

container="$(xcrun simctl get_app_container "$device_id" "$bundle_id" data)"
preferences="$container/Library/Preferences/$bundle_id.plist"
reported_stages="[]"
for _ in {1..30}; do
  if [[ -f "$preferences" ]]; then
    reported_stages="$(plutil -extract proofStages json -o - "$preferences" 2>/dev/null || printf '[]')"
  fi
  if jq -e --arg account "$expected_account_stage" --arg storekit "$expected_storekit_stage" \
    'index($account) != null and index($storekit) != null' <<<"$reported_stages" >/dev/null; then
    break
  fi
  sleep 1
done

jq -e --arg account "$expected_account_stage" --arg storekit "$expected_storekit_stage" \
  'index($account) != null and index($storekit) != null' <<<"$reported_stages" >/dev/null
printf '%s\n%s\n' "$expected_account_stage" "$expected_storekit_stage" \
  >"$proof_root/cloud-stages.txt"
xcrun simctl io "$device_id" screenshot "$proof_root/cloud-account-storekit.png"

xcrun simctl terminate "$device_id" "$bundle_id"
xcrun simctl launch "$device_id" "$bundle_id" \
  --proof-stage-reporting --proof-selected-tab=apps

for _ in {1..30}; do
  if [[ -f "$preferences" ]]; then
    reported_stages="$(plutil -extract proofStages json -o - "$preferences" 2>/dev/null || printf '[]')"
  fi
  if jq -e --arg catalog "$expected_catalog_stage" \
    'index($catalog) != null' <<<"$reported_stages" >/dev/null; then
    break
  fi
  sleep 1
done

jq -e --arg catalog "$expected_catalog_stage" \
  'index($catalog) != null' <<<"$reported_stages" >/dev/null
printf '%s\n' "$expected_catalog_stage" >"$proof_root/catalog-stage.txt"
xcrun simctl io "$device_id" screenshot "$proof_root/apps-catalog.png"

xcrun simctl terminate "$device_id" "$bundle_id"
xcrun simctl launch "$device_id" "$bundle_id" \
  --proof-stage-reporting --proof-selected-tab=sync

for _ in {1..30}; do
  if [[ -f "$preferences" ]]; then
    reported_stages="$(plutil -extract proofStages json -o - "$preferences" 2>/dev/null || printf '[]')"
  fi
  if jq -e --arg sync "$expected_sync_stage" \
    'index($sync) != null' <<<"$reported_stages" >/dev/null; then
    break
  fi
  sleep 1
done

jq -e --arg sync "$expected_sync_stage" \
  'index($sync) != null' <<<"$reported_stages" >/dev/null
printf '%s\n' "$expected_sync_stage" >"$proof_root/sync-stage.txt"
xcrun simctl io "$device_id" screenshot "$proof_root/direct-sync-unconfigured.png"

if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
  printf '%s\n' \
    '## Simulator proof' \
    '' \
    '- Built, installed, and launched the production root on a job-owned simulator.' \
    "- Visible Cloud stages: \`$expected_account_stage\`, \`$expected_storekit_stage\`." \
    "- Visible Apps stage: \`$expected_catalog_stage\`." \
    "- Visible Direct Sync stage: \`$expected_sync_stage\`; no status adapter or service was used." \
    >>"$GITHUB_STEP_SUMMARY"
  summary_started=true
fi
