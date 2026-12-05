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
- [ ] **Remove the cached B2 admin key.** `setup-admin.sh` left it in
  `~/.b2_account_info`, and it can delete the backups:

      nix run --inputs-from ~/.config/home-manager nixpkgs#backblaze-b2 -- account clear

  Make sure it is not in shell startup files or `.env` files either.
- [ ] **Check the bucket keeps all versions** (B2 web UI, lifecycle settings).
  The runner key cannot delete, but it can probably hide files; old versions are
  what would undo that.
- [ ] **Secure the way back into Backblaze:** web login and 2FA recovery codes,
  reachable without this Mac.
- [ ] **Turn on the notifications** (until then failures are silent):

      home-manager switch --flake ~/.config/home-manager
      ~/bin/backup-agent-history.sh notify-test

  You must see the test notification. If you do not, allow notifications for
  "Script Editor" in System Settings > Notifications, and check Focus settings.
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

## What notifies you

- A `backup` run that fails posts a notification immediately.
- At 10:00, 15:00 and 20:00 a second job reads the snapshot list and notifies if
  the newest snapshot is 36 hours old or more, if the list cannot be read, or if
  the last backup failed.
- Nothing can notify you while the Mac is off, or if both launchd jobs are
  unloaded. Run `agents-doctor` if in doubt.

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
