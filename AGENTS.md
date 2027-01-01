# Repository rules

- This is a public Apache-2.0 repository. Keep secrets, private endpoints, customer data, raw proof output, and unshipped Cloud protocol drafts out of Git.
- Do not invent StoreKit identifiers, purchase or entitlement behavior, account binding, backend or SDK linkage, catalog mutation, or unapproved signing, deployment, or publication contracts. The guarded `main`-branch internal TestFlight workflow (`.github/workflows/testflight.yml` and `scripts/testflight.sh`, using `APPLE_TEAM_ID` defaulting to `AMF33YZX7Z` when `ASC_KEY_ID`, `ASC_ISSUER_ID`, and `ASC_PRIVATE_KEY` are configured and skipping upload when absent) is approved; do not publish to external TestFlight or the App Store.
- Do not add, restore, run, or require tests or test commands.
- Keep CI proof output in the runner temporary directory and selected GitHub artifacts, not in the repository.
- Keep the production root and its honest configuration intact. CI builds unsigned simulator and device archive outputs without synthetic app scenarios; product behavior requires separately authorized real proof.
