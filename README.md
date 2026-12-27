# LastDB Cloud for iOS

This repository contains the first, deliberately small LastDB Cloud iOS shell. It presents an honest account and subscription status: neither is configured yet.

The current app does not connect to LastDB, a backend, an account system, or StoreKit. It has no product identifiers, purchase controls, entitlement claims, catalog mutations, signing setup, or publication contract.

## Requirements

- Xcode 16 or newer
- iOS 17 or newer

Open `LastDBCloud.xcodeproj`, select the `LastDBCloud` scheme, and run on an iOS simulator. CI creates and owns a temporary simulator, builds without signing, installs and launches the app, and reads the proof-only stage marker after the account shell appears. It verifies that the temporary simulator is shut down and removed before reporting cleanup.

## Proof boundary

The Debug app records `account_shell_not_configured` from the account shell's appearance path only when launched with `--proof-stage-reporting`. The proof script requires that exact stage. This marker proves that this static shell reached its intended screen. It does not prove account, subscription, SDK, billing, or cloud behavior.

Raw build output and simulator data stay outside Git. CI retains only its selected stage and screenshot artifacts.
