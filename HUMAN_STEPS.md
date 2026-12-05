# Agent-history backup: what is left for you

Nothing needs doing regularly; failures arrive by email.

- [ ] **Keep a way into Backblaze** that does not depend on this Mac: web login
  and 2FA recovery codes.
- [ ] **Decide about raw session files.** cass's scheduled jobs set
  `CASS_RAW_MIRROR=0`: new sessions reach the database, but the raw files are not
  mirrored by those jobs.

Everything else, including restoring, the service-account token, the alert
address and B2 caps: [docs/agent-history-backup.md](docs/agent-history-backup.md).
