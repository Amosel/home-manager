# Agent-history backup

Atuin history, the cass database and the cass raw mirror are backed up nightly
at 01:30 to Backblaze B2, encrypted with restic. `home-manager switch` installs
`~/bin/backup-agent-history.sh`, `agents-doctor` and three launchd jobs: the
nightly backup, a Sunday health check and a restore test on the 1st of each
month. A failed or missing backup, a failed check or a failed restore test
sends an email.

```bash
agents-doctor                            # health check (adds a marked Atuin entry)
~/bin/backup-agent-history.sh verify     # restore test now; downloads the whole backup
tests/test_backup.sh                     # synthetic data, no network
```

The repo does not create what the job needs to run: the B2 bucket and key, the
1Password items, the service-account token in the Keychain, and the files in
`~/.config/backup-agent-history/`. Open items, B2 caps and the restore procedure
are in [HUMAN_STEPS.md](../HUMAN_STEPS.md); design, risks and rules are in the
[handoff](agent-history-backup-handoff.md).
