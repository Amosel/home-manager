# Agent-history backup: what is left for you

`~/bin/backup-agent-history.sh` backs up Atuin history, the cass database and
the cass raw mirror to a per-host Backblaze B2 bucket with restic, nightly at
01:30. Log: `~/Library/Logs/backup-agent-history.log`. The bucket name is in
`~/.config/backup-agent-history/config`.

**Verified 2026-12-05:** repository created with the restricted key; backups
started through launchd; `check --read-data` found no errors; a restore from B2
passed database integrity checks with counts equal to those at backup;
`lock-test` showed locks can be removed without the delete permission;
`agents-doctor` passed.

**Done by the owner, 2026-12-05** (not independently checked): cached B2 admin
key cleared; bucket is private and keeps all file versions; B2 download and
storage caps raised; alert check created and its address saved.

**Alerts tested 2026-12-05:** a failure ping and the following success ping each
produced an email.

**Decided:** the restic password is kept in 1Password only, in the
`<host>-restic` item of the `backup-ops` vault, with no offline copy. Losing
access to that item makes the backups unreadable.

## To do

- [ ] **Confirm the alert check's grace time is 12 hours.** A shorter one can
  raise false alarms when a run waits for cass's nightly job.
- [ ] **Keep a way into Backblaze** that does not depend on this Mac: web login
  and 2FA recovery codes.
- [ ] **Decide about raw session files.** cass's scheduled jobs set
  `CASS_RAW_MIRROR=0`: new sessions reach the database, but the raw files are not
  mirrored by those jobs.
- [ ] **Push the commits** if you want them off this Mac. The repository is
  public; no secrets are committed.

## Recurring

Nothing needs doing by hand. A missed or failed backup sends an email. A health
check (Sundays 12:00, reads 5% of the data) and a restore test (1st of each
month, 13:00) run by themselves and email only if they fail.

- The restore test downloads about the whole backup and needs free disk for the
  uncompressed copy (about 6.3 GB today). To run it now: `~/bin/backup-agent-history.sh verify`.
  Optionally, `~/bin/backup-agent-history.sh check --read-data` reads every byte
  (also a full download).
- **B2 caps:** when a daily cap is reached, B2 answers `403` and restic retries
  for many minutes. A low download cap can also block a restore. Check Caps &
  Alerts in the B2 web UI; raise the caps as the backup grows.
- To replace the alert address (it is not secret enough to read your data, but
  anyone holding it can send false successes):

      (umask 077; read -r url; printf '%s\n' "$url" > ~/.config/backup-agent-history/ping-url)
- Storage only grows: nothing runs `forget` or `prune`, and removed lock files
  stay as hidden versions. Watch the B2 bill. Cleanup needs an admin key and a
  deliberate decision.
- If the service-account token is rotated or expires, update the Keychain item
  (account `backup-runner`, service `backup-agent-history-op`), or the 0600
  fallback file
  `~/Library/Application Support/com.dicklesworthstone.backup-agent-history/op-service-account-token`.

## Alerts

A successful backup pings the address in
`~/.config/backup-agent-history/ping-url`; a failed one pings it with `/fail`.
The service emails you on a failure, or when no success arrives in time, which
also covers a Mac that is off or a job that is not loaded. It receives only the
pings, no backup data.

A backup also fails, uploading nothing, if Atuin rows, cass conversations, cass
messages or mirror manifests fall below 80% of the last successful run. After a
deliberate clean-up run `~/bin/backup-agent-history.sh backup --accept-drop`.

## Changing the scripts

Run `tests/test_backup.sh` (synthetic data, no network) before switching.
Setting up another host used `setup-admin.sh`, now removed; it is in git history
at commit `a8a4bb7`.

## Restoring on another machine

You need the restic password (recovery copy), your Backblaze login, and `restic`
0.20.0 or newer (older versions cannot log in with new B2 keys). This procedure
has not been rehearsed on a second machine.

1. In the B2 web UI create an application key limited to the bucket.
2. Set `B2_ACCOUNT_ID` and `B2_ACCOUNT_KEY` from it without saving them in shell
   history (for example `read -rs B2_ACCOUNT_KEY; export B2_ACCOUNT_KEY`).
3. `restic -r b2:<bucket> restore latest --tag agent-history --target ~/restore`
   (restic prompts for the password).
4. Check: `sqlite3 ~/restore/atuin-history.db 'pragma integrity_check;'` and the
   same for `~/restore/cass/agent_search.db`. Compare with `~/restore/counts.json`.
5. Put the files back with Atuin and cass stopped:
   - `atuin-history.db` -> `~/.local/share/atuin/history.db`
   - `cass/agent_search.db` -> `~/Library/Application Support/com.coding-agent-search.coding-agent-search/`
   - `raw-mirror/` -> the same directory

   Remove old `-wal` and `-shm` files next to the destinations first. cass
   rebuilds its search indexes (`cass index`); they are not backed up.

**Not backed up:** Atuin's sync encryption key, cass bookmarks and settings, and
the agents' own session folders.
