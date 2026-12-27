#!/bin/bash
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$repo_root"

plutil -lint LastDBCloud/PrivacyInfo.xcprivacy >/dev/null
xmllint --noout LastDBCloud.xcodeproj/xcshareddata/xcschemes/LastDBCloud.xcscheme
swiftc -parse LastDBCloud/*.swift

if rg -n \
  '(AKIA[0-9A-Z]{16}|BEGIN (RSA |EC |OPENSSH )?PRIVATE KEY|LASTDB_DEV_ENVIRONMENTS_JSON|storekit|product[_ -]?id|purchase|entitlement)' \
  LastDBCloud LastDBCloud.xcodeproj; then
  echo "Public-boundary check found a forbidden credential or unimplemented commerce contract." >&2
  exit 1
fi

if rg -n --hidden --glob '!.git/**' --glob '!scripts/source-checks.sh' '(XCTest|swift test|xcodebuild test|test-without-building)' .; then
  echo "Test source or commands are retired for this repository." >&2
  exit 1
fi

git diff --check
