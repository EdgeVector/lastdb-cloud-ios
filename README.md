# LastDB Cloud for iOS

This repository contains the first, deliberately small LastDB Cloud iOS shell. It presents honest account, subscription, and compatible-app catalog states; none has a live source configured yet.

The app can verify and render the existing `registry.store` signed catalog envelope when its host supplies the accepted environment context and pinned keys. It owns no catalog endpoint or production key. LastCorp is the initial managed app and continues through the existing Devices App extend owner; this app creates no device identity, private key, grant, or code. Native apps only open the publisher links carried by the verified catalog. The app never downloads or runs linked code.

The current app does not connect to LastDB, a backend, an account system, or StoreKit. It has no product identifiers, catalog mutations, publication contract, third-party paid-app checkout, or executable mini-app delivery.

## Requirements

- Xcode 16 or newer
- iOS 17 or newer

Open `LastDBCloud.xcodeproj`, select the `LastDBCloud` scheme, and run on an iOS simulator. CI creates and owns a temporary simulator, builds without signing, installs and launches the app, and reads the proof-only stage marker after the account shell appears. It verifies that the temporary simulator is shut down and removed before reporting cleanup.

## Proof boundary

The Debug app records `account_shell_not_configured` from the account shell's appearance path only when launched with `--proof-stage-reporting`. The proof script requires that exact stage. This marker proves that this static shell reached its intended screen. It does not prove account, subscription, SDK, billing, or cloud behavior.

Raw build output and simulator data stay outside Git. CI retains only its selected stage and screenshot artifacts.
