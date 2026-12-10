# Agent-history backup

Atuin history, the cass database and the cass raw mirror are backed up about
daily to a per-host Backblaze B2 bucket, encrypted with restic. `home-manager switch` installs
`~/bin/backup-agent-history.sh`, `agents-doctor` and three launchd jobs: the
backup, a Sunday health check and a restore test on the 1st of each
month. The backup job runs every hour and does nothing until the last backup is
20 hours old and the network is up, because a sleeping Mac cannot run at a fixed
time. A failed or missing backup, a failed check or a failed restore test
sends an email.

```bash
agents-doctor                            # health check (adds a marked Atuin entry)
~/bin/backup-agent-history.sh verify     # restore test now; downloads the whole backup
tests/test_backup.sh                     # synthetic data, no network
```

Log: `~/Library/Logs/backup-agent-history.log`. The bucket name is in
`~/.config/backup-agent-history/config`, which holds two lines: `BUCKET=` and
`HOST=`. `HOST` is the fixed name used for the 1Password items (`<HOST>-b2`,
`<HOST>-restic`) and the snapshots. The system hostname is not used because it
changes with the network.

The repo does not create what the job needs to run: the B2 bucket and key, the
1Password items, the service-account token in the Keychain, and the files in
`~/.config/backup-agent-history/`. Your open items are in
[HUMAN_STEPS.md](../HUMAN_STEPS.md); design, risks and rules are in the
[handoff](agent-history-backup-handoff.md).

## Restoring on another machine

You need the restic password (from 1Password), your Backblaze login, and `restic`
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

## Alerts

A successful backup pings the address in
`~/.config/backup-agent-history/ping-url`; a failed one pings it with `/fail`.
The service emails you on a failure, or when no success arrives in time, which
also covers a Mac that is off or asleep, or a job that is not loaded. It receives only the
pings, no backup data.

A backup also fails, uploading nothing, if Atuin rows, cass conversations, cass
messages or mirror manifests fall below 80% of the last successful run. After a
deliberate clean-up run `~/bin/backup-agent-history.sh backup --accept-drop`.

## Maintenance

Nothing needs doing by hand. A missed or failed backup sends an email. A health
check (Sundays 12:00, reads 5% of the data) and a restore test (1st of each
month, 13:00) run by themselves and email only if they fail. Unlike the backup,
  these two still run at a fixed time and can fail if the Mac is asleep then.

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
- B2 admin tasks use an ephemeral CLI:
  `nix run --inputs-from ~/.config/home-manager nixpkgs#backblaze-b2 -- <command>`.
  Authorizing caches the admin key; run `account clear` afterwards.

## Changing the scripts

Run `tests/test_backup.sh` (synthetic data, no network) before switching.
Setting up another host used `setup-admin.sh`, now removed; it is in git history
at commit `a8a4bb7`.

## Accepted limitation: raw session files

cass's scheduled jobs set `CASS_RAW_MIRROR=0`, so they index new sessions into
the database but do not copy the raw session files into the mirror. The mirror
only grows from other cass runs. Accepted by the owner on 2026-12-05: the
database, which is backed up, still receives those sessions (after cass's
redaction), but their original files may not be in the backup.

## Status on 2026-12-05

**Verified 2026-12-05:** repository created with the restricted key; backups
started through launchd; `check --read-data` found no errors; a restore from B2
passed database integrity checks with counts equal to those at backup;
`lock-test` showed locks can be removed without the delete permission;
`agents-doctor` passed.

**Done by the owner, 2026-12-05** (not independently checked): cached B2 admin
key cleared; bucket is private and keeps all file versions; B2 download and
storage caps raised; alert check created and its address saved.

**Backblaze sign-in, 2026-12-05** (owner, not independently checked): two-factor
sign-in enabled with a 1Password passkey.

**Alerts tested 2026-12-05:** a failure ping and the following success ping each
produced an email.

**Decided:** the restic password is kept in 1Password only, in the
`<host>-restic` item of the `backup-ops` vault, with no offline copy. Losing
access to that item makes the backups unreadable.
