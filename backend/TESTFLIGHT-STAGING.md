# TestFlight staging checks

The Actions smoke test on `codex/next-hit-testflight-stage` and `codex/finish-account-rollout` uses a dedicated `next-hit-tf-qa` Worker and D1 database. It is not a production deployment and it does not upload to Apple. It borrows the repo's existing Cloudflare deployment credentials but never applies a production migration, changes a DNS entry, or imports production user data.

Expected result: all local tests pass; the deployed Worker accepts an isolated signup and guest request; a real scheduled Cloudflare run deletes the expired fixture and its event. The isolated Worker requires a CI credential and must **not** be used as the app's API origin. Real verification email delivery and the signed iOS build are separate release gates.
