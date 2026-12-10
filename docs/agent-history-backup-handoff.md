# Handoff: agent-history backup (2026-12-05)

## What it is for
Daily, encrypted, restorable backup of this Mac's coding-agent history: Atuin
shell history, the cass conversation database and the cass raw mirror.

## How it works
- restic to Backblaze B2, one bucket per host, run by launchd hourly; it backs up when
  the last success is over 20 hours old and the network is up.
- cass data is cloned while holding cass's own locks; SQLite only opens the clone.
- A 1Password service account (token in the macOS Keychain) supplies the B2 key
  and restic password through `op run`. The B2 key cannot delete.
- A success or `/fail` ping goes to healthchecks.io, which emails when something
  is wrong.
- Launchd also runs `agents-doctor` on Sundays and a restore test on the 1st of
  each month; both ping only on failure.
- A backup uploads nothing if a key count is zero or below 80% of the last run.

## Where things are
Repo `~/.config/home-manager` (public on GitHub):
- `scripts/backup-agent-history.sh`: `backup`, `init`, `verify`, `check`,
  `snapshots`, `lock-test`, `stage`, `ping-test`
- `scripts/agents-doctor.sh`, `modules/backup-agent-history.nix`
- `tests/test_backup.sh`: synthetic data, no network
- `HUMAN_STEPS.md` (repo root): **canonical** open items
- `docs/agent-history-backup.md`: restore procedure, alerts, caps and maintenance

Outside the repo: `~/.config/backup-agent-history/` (bucket name, ping address),
`~/Library/Logs/backup-agent-history.log`.

## State
- Written on branch `chore/sync-brewfile` after commit `071128b`, not pushed.
  The active Home Manager generation has the current scripts.
- Verified against B2: full data check, restore with matching counts and lock
  removal (first snapshot, older script version); then, on the current
  scripts, a launchd backup and a doctor run with 13 pass, 0 fail.
- Alert emails for a failure and recovery were received on 2026-12-05.
- The monthly restore test, started by hand through launchd on 2026-12-05,
  passed against B2.
- 2026-12-06 to 12-10: the 01:30 runs failed (Mac asleep without network; the
  hostname changed and the secret item names followed it). Replaced by the
  hourly check and a fixed `HOST=` name.
- Not verified: an unattended hourly run, a restore on another machine.

## Things that matter
- The restic password exists only in 1Password, by the owner's decision.
- Recovery from a hidden file relies on the bucket keeping all versions (owner
  confirmed; not independently checked).
- restic must be 0.20.0 or newer. It is pinned by its own flake input; older
  versions cannot log in with this key.
- B2 daily caps return `403`, restic then retries for many minutes (no time
  limit in the scripts), and a low download cap can block a restore.
- Other programs running as this user can probably read the Keychain token.
- It depends on cass's internal lock files; recheck after cass upgrades.
- Nothing prunes, so storage only grows.

## Rules the owner set
- Show a diff and get approval before `home-manager switch`.
- Never run `forget` or `prune`, delete or change buckets or keys, widen the key,
  touch the Keychain item, or run `op signin`.
- No secrets in logs, arguments, the Nix store or chat.
- Commit or push only when asked; no AI attribution in commits.

## Next action
No routine action: failures arrive by email. When next working on this, run
`agents-doctor` and check the log for unattended runs, then work through
`HUMAN_STEPS.md`.
