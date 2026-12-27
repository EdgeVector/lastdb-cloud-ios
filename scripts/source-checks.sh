#!/bin/bash
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$repo_root"

grep_files_report() {
  local pattern="$1"
  shift

  if [[ "$#" -eq 0 ]]; then
    return 1
  fi

  grep -En -- "$pattern" "$@"
}

grep_files_report_i() {
  local pattern="$1"
  shift

  if [[ "$#" -eq 0 ]]; then
    return 1
  fi

  grep -Ein -- "$pattern" "$@"
}

grep_repo_report() {
  local pattern="$1"
  local files=()
  local file

  while IFS= read -r -d '' file; do
    if [[ "$file" != "scripts/source-checks.sh" && -f "$file" && ! -L "$file" ]]; then
      files+=("$file")
    fi
  done < <(git ls-files --cached --others --exclude-standard -z)

  grep_files_report "$pattern" "${files[@]}"
}

source_files=()
app_source_files=()
non_network_app_source_files=()
while IFS= read -r -d '' file; do
  if [[ "$file" != .* && "$file" != */.* && -f "$file" && ! -L "$file" ]]; then
    source_files+=("$file")
    if [[ "$file" == LastDBCloud/* ]]; then
      app_source_files+=("$file")
      if [[ "$file" != "LastDBCloud/CloudAccountClient.swift" ]]; then
        non_network_app_source_files+=("$file")
      fi
    fi
  fi
done < <(git ls-files --cached --others --exclude-standard -z -- LastDBCloud LastDBCloud.xcodeproj)

plutil -lint LastDBCloud/PrivacyInfo.xcprivacy >/dev/null
xmllint --noout LastDBCloud.xcodeproj/xcshareddata/xcschemes/LastDBCloud.xcscheme
swiftc -parse LastDBCloud/*.swift

if grep_files_report \
  '(AKIA[0-9A-Z]{16}|BEGIN (RSA |EC |OPENSSH )?PRIVATE KEY|LASTDB_DEV_ENVIRONMENTS_JSON)' \
  "${source_files[@]}" || \
  grep_files_report_i 'product_?(id|identifier)' "${source_files[@]}" || \
  swiftc -dump-parse LastDBCloud/*.swift 2>&1 | \
    grep -En -- '\(import_decl [^)]* module="StoreKit([.][^"]*)?"'; then
  echo "Public-boundary check found a forbidden credential, private environment value, product identifier, or StoreKit integration." >&2
  exit 1
fi

if grep_files_report '(URLSession)' "${non_network_app_source_files[@]}" || \
  grep_files_report \
    '(downloadTask|dataTask|Process\(|NSTask|dlopen|lastdb-device-v1\.|DeviceCode\(|devices add|publisher_sig)' \
    "${app_source_files[@]}"; then
  echo "Only the Cloud account client may use URLSession; app source must not download, execute, or create a competing device or publisher flow." >&2
  exit 1
fi

expected_devices_policy="$(cat <<'POLICY'
    func support(for app: CompatibleApp) -> CompatibleAppSupport {
        if incompatibleAppIDs.contains(app.id) {
            return .incompatible
        }
        if app.id == "lastcorp" {
            return .managedViaDevices
        }
        if !app.nativeApps.isEmpty {
            return .nativeOnly
        }
        return .unknown
    }
POLICY
)"
actual_devices_policy="$(sed -n '/^    func support(for app: CompatibleApp) -> CompatibleAppSupport {$/,/^    }$/p' LastDBCloud/CompatibleAppCatalog.swift)"
if [[ "$actual_devices_policy" != "$expected_devices_policy" ]] ||
   grep -Eq -- '(^|[^[:alnum:]_])managedAppIDs([^[:alnum:]_]|$)' LastDBCloud/CompatibleAppCatalog.swift; then
  echo "Only LastCorp may use the Devices managed-enable path, after incompatible precedence." >&2
  exit 1
fi

if [[ "$(grep -Ec -- 'guard catalogIsFresh\(snapshot\) else' LastDBCloud/CompatibleAppsView.swift)" != "2" ]] ||
   ! grep -Eq -- '\.task\(id: catalogExpiry\)' LastDBCloud/CompatibleAppsView.swift ||
   ! grep -Eq -- '\.onChange\(of: scenePhase\)' LastDBCloud/CompatibleAppsView.swift ||
   ! grep -Eq -- 'if catalogIsFresh\(snapshot, at: catalogEvaluatedAt\)' LastDBCloud/CompatibleAppsView.swift; then
  echo "Verified catalog actions must expire while open, on foreground, and again at callback time." >&2
  exit 1
fi

if grep_repo_report '(XCTest|swift test|xcodebuild test|test-without-building)'; then
  echo "Test source or commands are retired for this repository." >&2
  exit 1
fi

git diff --check
