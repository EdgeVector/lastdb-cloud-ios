#!/bin/bash
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$repo_root"

plutil -lint LastDBCloud/PrivacyInfo.xcprivacy >/dev/null
xmllint --noout LastDBCloud.xcodeproj/xcshareddata/xcschemes/LastDBCloud.xcscheme
swiftc -parse LastDBCloud/*.swift

if rg -n \
  '(AKIA[0-9A-Z]{16}|BEGIN (RSA |EC |OPENSSH )?PRIVATE KEY|LASTDB_DEV_ENVIRONMENTS_JSON|(?i:product_?(id|identifier)))' \
  LastDBCloud LastDBCloud.xcodeproj || \
  swiftc -dump-parse LastDBCloud/*.swift 2>&1 | \
    rg -n '\(import_decl [^)]* module="StoreKit([.][^"]*)?"'; then
  echo "Public-boundary check found a forbidden credential, private environment value, product identifier, or StoreKit integration." >&2
  exit 1
fi

if rg -n \
  '(URLSession|downloadTask|dataTask|Process\(|NSTask|dlopen|lastdb-device-v1\.|DeviceCode\(|devices add|publisher_sig)' \
  LastDBCloud; then
  echo "Catalog UI must not fetch, execute, or create a competing device or publisher flow." >&2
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
   rg -q '\bmanagedAppIDs\b' LastDBCloud/CompatibleAppCatalog.swift; then
  echo "Only LastCorp may use the Devices managed-enable path, after incompatible precedence." >&2
  exit 1
fi

if [[ "$(rg -c 'guard catalogIsFresh\(snapshot\) else' LastDBCloud/CompatibleAppsView.swift)" != "2" ]] ||
   ! rg -q '\.task\(id: catalogExpiry\)' LastDBCloud/CompatibleAppsView.swift ||
   ! rg -q '\.onChange\(of: scenePhase\)' LastDBCloud/CompatibleAppsView.swift ||
   ! rg -q 'if catalogIsFresh\(snapshot, at: catalogEvaluatedAt\)' LastDBCloud/CompatibleAppsView.swift; then
  echo "Verified catalog actions must expire while open, on foreground, and again at callback time." >&2
  exit 1
fi

if rg -n --hidden --glob '!.git/**' --glob '!scripts/source-checks.sh' '(XCTest|swift test|xcodebuild test|test-without-building)' .; then
  echo "Test source or commands are retired for this repository." >&2
  exit 1
fi

git diff --check
