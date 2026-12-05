# Agent-history backup: what is left for you

`~/bin/backup-agent-history.sh` backs up Atuin history, the cass database and
the cass raw mirror to a per-host Backblaze B2 bucket with restic, nightly at
01:30. Log: `~/Library/Logs/backup-agent-history.log`. The bucket name is in
`~/.config/backup-agent-history/config`.

**Verified 2026-12-05:** repository created with the restricted key; first backup
started through launchd; `check --read-data` found no errors; a restore from B2
passed database integrity checks with counts equal to those at backup;
`lock-test` showed locks can be removed without the delete permission;
`agents-doctor` passed.

## To do

- [ ] **Make the restic password recovery copy.** Without it nobody, including
  Backblaze, can decrypt the backups. It is in the `<host>-restic` item of the
  `backup-ops` vault. Write or print it and keep it **offline and off this Mac**,
  somewhere that survives losing the computer (for example with your 1Password
  Emergency Kit). Write the bucket name and host name beside it. Do not copy it
  into a terminal, file, chat or photo.
- [ ] **Remove the cached B2 admin key.** First-time setup left it in
  `~/.b2_account_info`, and it can delete the backups:

      nix run --inputs-from ~/.config/home-manager nixpkgs#backblaze-b2 -- account clear

  Make sure it is not in shell startup files or `.env` files either.
- [ ] **Check the bucket keeps all versions** (B2 web UI, lifecycle settings).
  The runner key cannot delete, but it can probably hide files; old versions are
  what would undo that.
- [ ] **Secure the way back into Backblaze:** web login and 2FA recovery codes,
  reachable without this Mac.
- [ ] **Set up the alert.** Until then, failed or missing backups are silent.
  1. At healthchecks.io create a check with period **1 day** and grace
     **12 hours** (a run can wait hours for cass's nightly job). Make sure it
     has an email notification, and send a test from its integrations page.
  2. Save its ping address. This keeps it out of shell history; paste it and
     press Return:

         (umask 077; read -r url; printf '%s\n' "$url" > ~/.config/backup-agent-history/ping-url)

  3. After the next `home-manager switch`, run
     `~/bin/backup-agent-history.sh ping-test` and see the check turn green.
- [ ] **Confirm the first unattended run** the morning after a 01:30: run
  `agents-doctor`. The only runs so far were started by hand.
- [ ] **Decide about raw session files.** cass's scheduled jobs set
  `CASS_RAW_MIRROR=0`: new sessions reach the database, but the raw files are not
  mirrored by those jobs.
- [ ] **Push the commits** if you want them off this Mac. The repository is
  public; no secrets are committed.

## Recurring

- Every few months: `~/bin/backup-agent-history.sh check --read-data` and
  `~/bin/backup-agent-history.sh verify` (a restore test).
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
