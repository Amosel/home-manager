#!/bin/bash
# Encrypted, per-host backup of coding-agent history to Backblaze B2 (restic).
# Installed as ~/bin/backup-agent-history.sh by home-manager; run by launchd.
#
#   backup     (default) snapshot locally, check it, upload
#   init       create the restic repository; succeeds if it already exists
#   verify     restore the latest snapshot and check databases, counts, mirror
#   check      restic check (arguments are passed through)
#   snapshots  list this host's snapshots as JSON
#   lock-test  leave a stale lock on purpose and prove it can be removed
#   stage DIR  local snapshot and checks only; no credentials, no network
#   check-fresh  notify if the newest snapshot is too old, cannot be read, or
#              the last backup failed (run by a second launchd job)
#   notify-test  post a test notification
#
# A failed `backup` posts a macOS notification.
#
# This script never runs forget or prune. Credentials: the service-account
# token comes from the Keychain (or a 0600 file) and is given to `op run` only;
# restic does not inherit it.
#
# Consistency: cass is copied while holding cass's own locks, in cass's order
# (schedule/run.lock, index-run.lock, raw-mirror .mutation.lock), as APFS
# clones that take seconds. SQLite only ever opens the clone. The upload reads
# the clone, so it needs no lock.

set -euo pipefail
umask 077

HOME_DIR="${HOME:?HOME is not set}"
PATH="$HOME_DIR/.nix-profile/bin:$HOME_DIR/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
export PATH

BACKUP_ROOT="$HOME_DIR/Library/Application Support/com.dicklesworthstone.backup-agent-history"
CONFIG_FILE="$HOME_DIR/.config/backup-agent-history/config"
ATUIN_DB="$HOME_DIR/.local/share/atuin/history.db"
CASS_DATA="$HOME_DIR/Library/Application Support/com.coding-agent-search.coding-agent-search"
HOST_RAW="$(hostname -s)"
TAG="agent-history"
# Stable path, so restic can compare each run with the previous one.
STAGE="$BACKUP_ROOT/staging/current"
RESTORE="$BACKUP_ROOT/restore"
FAILED_MARK="$BACKUP_ROOT/last-failure"
MAX_AGE_HOURS=36          # same tolerance as agents-doctor
RETRY_SECONDS=60

say() { printf 'backup: %s\n' "$*"; }
die() { printf 'backup: error: %s\n' "$*" >&2; exit 1; }

notify() { # title message (fixed text only; never put tool output here)
    say "notification: $1 - $2"
    /usr/bin/osascript -e 'on run argv' \
        -e 'display notification (item 2 of argv) with title (item 1 of argv) sound name "Basso"' \
        -e 'end run' "$1" "$2" || printf 'backup: error: could not post the notification\n' >&2
}

CMD="${1:-backup}"
[ $# -eq 0 ] || shift

# One staging/restoring run at a time.
case "$CMD" in
    backup|verify)
        if [ "${BACKUP_LOCKED:-}" != 1 ]; then
            mkdir -p "$BACKUP_ROOT"
            BACKUP_LOCKED=1 exec /usr/bin/lockf -k -t 0 "$BACKUP_ROOT/wrapper.lock" "$BASH" "$0" "$CMD" "$@"
        fi
        ;;
esac

# ---- credentials -------------------------------------------------------------

# Run a command with the restic credentials in its environment.
with_creds() {
    local token token_file="$BACKUP_ROOT/op-service-account-token" env_file rc=0
    [ -r "$CONFIG_FILE" ] || die "$CONFIG_FILE missing - run setup-admin.sh first"
    # shellcheck disable=SC1090
    . "$CONFIG_FILE"
    [ -n "${BUCKET:-}" ] || die "BUCKET not set in $CONFIG_FILE"
    if ! token="$(security find-generic-password -a backup-runner -s backup-agent-history-op -w 2>/dev/null)" || [ -z "$token" ]; then
        [ -r "$token_file" ] || die "no service-account token in Keychain or $token_file (see HUMAN_STEPS.md)"
        token="$(cat "$token_file")"
    fi
    env_file="$(mktemp "${TMPDIR:-/tmp}/backup-env-XXXXXXXX")"
    # op:// references only, never values.
    cat > "$env_file" <<REFS
B2_ACCOUNT_ID=op://backup-ops/${HOST_RAW}-b2/application_key_id
B2_ACCOUNT_KEY=op://backup-ops/${HOST_RAW}-b2/application_key
RESTIC_PASSWORD=op://backup-ops/${HOST_RAW}-restic/password
REFS
    OP_SERVICE_ACCOUNT_TOKEN="$token" RESTIC_REPOSITORY="b2:$BUCKET" \
        op run --env-file "$env_file" -- env -u OP_SERVICE_ACCOUNT_TOKEN "$@" || rc=$?
    rm -f "$env_file"
    return "$rc"
}
restic_run() { with_creds restic "$@"; }

# ---- local checks ------------------------------------------------------------

require_tools() {
    local tool
    for tool in "$@"; do
        command -v "$tool" >/dev/null 2>&1 || die "required tool '$tool' not found in PATH"
    done
}

check_db() { # path
    local result
    result="$(sqlite3 "$1" 'PRAGMA wal_checkpoint(TRUNCATE);' 'PRAGMA integrity_check;' | tail -n +2)"
    [ "$result" = ok ] || die "integrity check failed for $(basename "$1"): $(printf '%s' "$result" | head -3)"
    say "integrity ok: $(basename "$1")"
}

atuin_counts() { sqlite3 "$1" "SELECT json_object('history', count(*)) FROM history;"; }

cass_counts() {
    sqlite3 "$1" "SELECT json_object(
        'conversations', (SELECT count(*) FROM conversations),
        'messages', (SELECT count(*) FROM messages),
        'by_agent', (SELECT json_group_object(slug, n) FROM (
            SELECT a.slug AS slug, count(*) AS n FROM conversations c
            JOIN agents a ON a.id = c.agent_id GROUP BY a.slug ORDER BY a.slug)));"
}

# Every manifest must point to a blob that exists with the recorded size.
check_mirror() { # raw-mirror/v1 directory
    local result
    result="$(
        cd "$1"
        {
            find blobs -type f -exec /usr/bin/stat -f 'B %z %N' {} +
            find manifests -type f -name '*.json' -exec cat {} + |
                jq -r '"M \(.blob_size_bytes) \(.blob_relative_path)"'
        } | awk '$1 == "B" { size[$3] = $2; next }
                 { n++; if (!($3 in size) || size[$3] != $2) bad++ }
                 END { printf "%d %d", n, bad }'
    )"
    [ "${result#* }" = 0 ] || die "raw mirror: ${result#* } of ${result% *} manifests have a missing or wrong-sized blob"
    say "raw mirror ok: ${result% *} manifests, all blobs present"
}

# ---- local snapshot ----------------------------------------------------------

stage() { # directory (replaced)
    local dir="$1" cass_staged cass_live
    require_tools sqlite3 jq cass
    rm -rf "$dir"
    mkdir -p "$dir/cass"

    say "waiting for cass locks, then cloning"
    # run.lock may be held for hours by the cass nightly job; wait for it.
    export CASS_DATA DIR="$dir"
    # shellcheck disable=SC2016
    /usr/bin/lockf -k -t 36000 "$CASS_DATA/schedule/run.lock" \
        /usr/bin/lockf -k -t 3600 "$CASS_DATA/index-run.lock" \
        /usr/bin/lockf -k -t 600 "$CASS_DATA/raw-mirror/v1/.mutation.lock" \
        "$BASH" -euc '
            /bin/cp -c -p "$CASS_DATA/agent_search.db" "$DIR/cass/agent_search.db"
            if [ -e "$CASS_DATA/agent_search.db-wal" ]; then
                /bin/cp -c -p "$CASS_DATA/agent_search.db-wal" "$DIR/cass/agent_search.db-wal"
            fi
            /bin/cp -c -p -R "$CASS_DATA/raw-mirror" "$DIR/raw-mirror"
            cass stats --json > "$DIR/cass-live-stats.json"
        ' || die "could not clone cass data under its locks"
    say "cass locks released"

    sqlite3 "$ATUIN_DB" ".timeout 30000" ".backup '$dir/atuin-history.db'"
    check_db "$dir/atuin-history.db"
    check_db "$dir/cass/agent_search.db"
    rm -f "$dir/cass/agent_search.db-wal" "$dir/cass/agent_search.db-shm"
    check_mirror "$dir/raw-mirror/v1"

    # The clone must hold what cass itself reported while locked.
    cass_staged="$(cass_counts "$dir/cass/agent_search.db")"
    cass_live="$(jq -cS '{conversations, messages}' "$dir/cass-live-stats.json")"
    [ "$(printf '%s' "$cass_staged" | jq -cS '{conversations, messages}')" = "$cass_live" ] ||
        die "cass clone does not match cass stats: clone=$cass_staged cass=$cass_live"
    rm -f "$dir/cass-live-stats.json"

    jq -n --argjson atuin "$(atuin_counts "$dir/atuin-history.db")" --argjson cass "$cass_staged" \
        '{atuin: $atuin, cass: $cass}' > "$dir/counts.json"
    say "counts: $(jq -c . "$dir/counts.json")"
}

# ---- commands ----------------------------------------------------------------

cmd_init() {
    local rc=0
    require_tools restic op
    restic_run cat config >/dev/null || rc=$?
    case "$rc" in
        0)  say "repository already exists; nothing to do" ;;
        10) restic_run init; say "repository created" ;;   # 10 = no repository
        *)  die "could not determine whether the repository exists (restic exit $rc)" ;;
    esac
}

on_backup_exit() {
    local rc=$?
    rm -rf "$STAGE"
    if [ "$rc" -eq 0 ]; then
        rm -f "$FAILED_MARK"
    else
        mkdir -p "$BACKUP_ROOT" && date > "$FAILED_MARK"
        notify "Agent history backup FAILED" "Exit $rc. See ~/Library/Logs/backup-agent-history.log"
    fi
}

cmd_backup() {
    trap on_backup_exit EXIT
    trap 'exit 143' HUP INT TERM
    require_tools restic op
    stage "$STAGE"
    restic_run unlock   # removes stale locks only
    say "uploading"
    (cd "$STAGE" && restic_run backup . --host "$HOST_RAW" --tag "$TAG" --ignore-inode) ||
        die "restic backup failed (exit $?)"
    say "done"
}

# Exit 0: fresh. 1: stale or last backup failed. 2: could not tell.
cmd_check_fresh() {
    local list="" age attempt rc=0
    for attempt in 1 2 3; do
        # The network may not be up yet just after the Mac wakes.
        if list="$(restic_run snapshots --no-lock --host "$HOST_RAW" --tag "$TAG" --json)"; then
            break
        fi
        list=""
        [ "$attempt" = 3 ] || sleep "$RETRY_SECONDS"
    done
    # Age in whole hours of the newest snapshot; "none" if there is no snapshot.
    # restic prints nanoseconds, which older Pythons cannot parse.
    if [ -n "$list" ] && age="$(printf '%s' "$list" | /usr/bin/python3 -I -c '
import json, re, sys
from datetime import datetime, timezone
times = [datetime.fromisoformat(re.sub(r"\.\d+", "", s["time"]).replace("Z", "+00:00"))
         for s in json.load(sys.stdin) or []]
print(int((datetime.now(timezone.utc) - max(times)).total_seconds() // 3600) if times else "none")
')"; then
        if [ "$age" = none ]; then
            notify "Agent history backup is STALE" "The repository has no snapshot."
            rc=1
        elif [ "$age" -ge "$MAX_AGE_HOURS" ]; then
            notify "Agent history backup is STALE" "Newest snapshot is $age hours old (limit $MAX_AGE_HOURS)."
            rc=1
        else
            say "newest snapshot is $age hours old"
        fi
    else
        notify "Agent history backup UNCHECKED" "Could not read the snapshot list. Run agents-doctor."
        rc=2
    fi
    if [ -e "$FAILED_MARK" ]; then
        notify "Agent history backup FAILED" "The last backup run did not succeed. Run agents-doctor."
        [ "$rc" -ne 0 ] || rc=1
    fi
    return "$rc"
}

cmd_verify() {
    local expected actual max_ts
    require_tools restic op sqlite3 jq cass
    rm -rf "$RESTORE"
    mkdir -p "$RESTORE"
    trap 'rm -rf "$RESTORE"' EXIT
    restic_run restore latest --host "$HOST_RAW" --tag "$TAG" --target "$RESTORE" --verify

    check_db "$RESTORE/atuin-history.db"
    check_db "$RESTORE/cass/agent_search.db"
    check_mirror "$RESTORE/raw-mirror/v1"
    expected="$(jq -cS . "$RESTORE/counts.json")"
    actual="$(jq -cnS --argjson atuin "$(atuin_counts "$RESTORE/atuin-history.db")" \
        --argjson cass "$(cass_counts "$RESTORE/cass/agent_search.db")" '{atuin: $atuin, cass: $cass}')"
    say "recorded at backup: $expected"
    say "restored:           $actual"
    [ "$expected" = "$actual" ] || die "restored counts differ from the counts recorded at backup"

    # Live databases keep growing, so these are reported rather than enforced.
    max_ts="$(sqlite3 "$RESTORE/atuin-history.db" 'SELECT max(timestamp) FROM history;')"
    say "live atuin rows up to the snapshot's newest entry: $(sqlite3 "$ATUIN_DB" "SELECT count(*) FROM history WHERE timestamp <= ${max_ts:-0};")"
    say "live now (atuin): $(atuin_counts "$ATUIN_DB")"
    say "live now (cass):  $(cass stats --json | jq -c '{conversations, messages}')"
    say "cass reading the restored db: $(cass stats --db "$RESTORE/cass/agent_search.db" --json | jq -c '{conversations, messages}')"
    say "verify passed"
}

cmd_lock_test() {
    require_tools restic op
    # shellcheck disable=SC2016
    with_creds "$BASH" -euc '
        locks() { restic list locks --no-lock -q | wc -l | tr -d " "; }
        restic unlock
        echo "lock-test: locks before: $(locks)"
        sleep 300 | restic backup --stdin --stdin-filename lock-test --tag lock-test >/dev/null 2>&1 &
        pid=$!
        for _ in $(seq 60); do [ "$(locks)" = 0 ] || break; sleep 2; done
        held=$(locks)
        kill -9 "$pid"
        pkill -P $$ sleep || true
        echo "lock-test: locks left by the killed backup: $held"
        [ "$held" != 0 ]
        restic unlock
        left=$(locks)
        echo "lock-test: locks after unlock: $left"
        [ "$left" = 0 ]
        restic check
        echo "lock-test: locks after an exclusive-lock check: $(locks)"
        [ "$(locks)" = 0 ]
    '
}

case "$CMD" in
    backup)    cmd_backup ;;
    init)      cmd_init ;;
    verify)    cmd_verify ;;
    check)     restic_run check "$@" ;;
    snapshots) restic_run snapshots --host "$HOST_RAW" --tag "$TAG" --json ;;
    lock-test) cmd_lock_test ;;
    check-fresh) cmd_check_fresh ;;
    notify-test) notify "Agent history backup" "Test notification: you will see failures like this." ;;
    stage)     [ $# -eq 1 ] || die "usage: $0 stage DIR"; stage "$1" ;;
    *)         die "unknown command '$CMD'" ;;
esac
