# Repository rules

- This is a public Apache-2.0 repository. Keep secrets, private endpoints, customer data, raw proof output, and unshipped Cloud protocol drafts out of Git.
- Do not invent StoreKit identifiers, purchase or entitlement behavior, account binding, backend or SDK linkage, catalog mutation, signing, deployment, or publication contracts.
- Do not add, restore, run, or require tests or test commands.
- Keep CI proof output in the runner temporary directory and selected GitHub artifacts, not in the repository.
- Hosted proof must launch the production root with its honest fresh-simulator configuration. Proof-only code may report visible accessibility states and select the real Apps tab, but it must not replace `LiveAccountRootView`, inject account or commerce state, or configure a catalog.
