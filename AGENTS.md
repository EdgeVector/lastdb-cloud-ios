# Repository rules

- This is a public Apache-2.0 repository. Keep secrets, private endpoints, customer data, raw proof output, and unshipped Cloud protocol drafts out of Git.
- Do not invent StoreKit identifiers, purchase or entitlement behavior, account binding, backend or SDK linkage, catalog mutation, signing, deployment, or publication contracts.
- Do not add, restore, run, or require tests or test commands.
- Keep CI proof output in the runner temporary directory and selected GitHub artifacts, not in the repository.
- Keep the production root and its honest configuration intact. CI builds for a job-owned simulator without synthetic app scenarios; product behavior requires separately authorized real proof.
