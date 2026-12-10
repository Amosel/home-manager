#!/bin/bash
# Encrypted, per-host backup of coding-agent history to Backblaze B2 (restic).
# Installed as ~/bin/backup-agent-history.sh by home-manager; run by launchd.
#
#   backup     (default) snapshot locally, check it, upload. Fails if a count
#              fell below 80% of the last successful run; after a deliberate
#              clean-up run `backup --accept-drop` once.
#   scheduled  what launchd runs every hour: `backup`, once a day from 10:00,
#              when the network is up; otherwise silent. After a backup it also
#              runs `agents-doctor` (weekly) and `verify` (every 30 days)
#   init       create the restic repository; succeeds if it already exists
#   verify     restore the latest snapshot and check databases, counts, mirror;
#              with --alert, a failure also sends a failure ping
#   check      restic check (arguments are passed through)
#   snapshots  list this host's snapshots as JSON
#   lock-test  leave a stale lock on purpose and prove it can be removed
#   stage DIR  local snapshot and checks only, into a directory that does not
#              exist yet; no credentials, no network
#   ping-test  send a success ping to the monitoring check
#   ping-fail  send a failure ping (used by `agents-doctor --alert`)
#
# Alerts: `backup` pings the address in ~/.config/backup-agent-history/ping-url
# on success, and that address plus /fail on failure. The monitoring service
# raises the alert when success pings stop. Nothing else is sent.
#
# The config file holds BUCKET= and HOST=. HOST names this machine in the
# 1Password items and the snapshots; the system hostname changes with the
# network, so it is not used.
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
# System directories come before user-writable ones, so a planted program
# cannot stand in for a system tool. cass lives only in ~/.local/bin.
PATH="$HOME_DIR/.nix-profile/bin:/usr/bin:/bin:/opt/homebrew/bin:$HOME_DIR/.local/bin"
export PATH

BACKUP_ROOT="$HOME_DIR/Library/Application Support/com.dicklesworthstone.backup-agent-history"
CONFIG_FILE="$HOME_DIR/.config/backup-agent-history/config"
PING_FILE="$HOME_DIR/.config/backup-agent-history/ping-url"
SECURITY=/usr/bin/security
CURL=/usr/bin/curl
ATUIN_DB="$HOME_DIR/.local/share/atuin/history.db"
CASS_DATA="$HOME_DIR/Library/Application Support/com.coding-agent-search.coding-agent-search"
TAG="agent-history"
# Stable path, so restic can compare each run with the previous one.
STAGE="$BACKUP_ROOT/staging/current"
RESTORE="$BACKUP_ROOT/restore"
BASELINE="$BACKUP_ROOT/last-counts.json"
MIN_PERCENT=80            # of the last successful run's counts
RUN_HOUR=10               # `scheduled` backs up once a day from this hour

say() { printf 'backup: %s\n' "$*"; }
die() { printf 'backup: error: %s\n' "$*" >&2; exit 1; }

# Tell the monitoring check. The address is passed on stdin, not as an argument,
# and a failed ping never changes the result of the backup.
ping_monitor() { # "" for success, "/fail" for failure
    local url=""
    [ ! -r "$PING_FILE" ] || IFS= read -r url < "$PING_FILE" || true
    if [ -z "$url" ]; then
        say "warning: no $PING_FILE, so nothing will alert you"
    elif [[ ! "$url" =~ ^https://[A-Za-z0-9._/-]+$ ]]; then
        say "warning: $PING_FILE does not hold a plain https address; no ping sent"
    elif ! printf 'url = "%s%s"\n' "${url%/}" "$1" |
        "$CURL" --silent --fail --max-time 10 --retry 3 --output /dev/null --config -; then
        say "warning: the monitoring ping could not be sent"
    fi
}

CMD="${1:-backup}"
[ $# -eq 0 ] || shift

# One staging/restoring run at a time; a second one waits its turn.
case "$CMD" in
    backup|scheduled|verify)
        if [ "${BACKUP_LOCKED:-}" != 1 ]; then
            mkdir -p "$BACKUP_ROOT"
            BACKUP_LOCKED=1 exec /usr/bin/lockf -k -t 7200 "$BACKUP_ROOT/wrapper.lock" "$BASH" "$0" "$CMD" "$@"
        fi
        ;;
esac

# ---- config ------------------------------------------------------------------

# The config file is read as data, never executed.
setting() { sed -n "s/^$1=//p" "$CONFIG_FILE" | head -n 1; }

load_host() {
    [ -r "$CONFIG_FILE" ] || die "$CONFIG_FILE missing (see HUMAN_STEPS.md)"
    HOST_NAME="$(setting HOST)"
    [[ "$HOST_NAME" =~ ^[A-Za-z0-9-]{1,63}$ ]] || die "no valid HOST= line in $CONFIG_FILE"
}

# ---- credentials -------------------------------------------------------------

# Run a command with the restic credentials in its environment.
with_creds() {
    local token token_file="$BACKUP_ROOT/op-service-account-token" env_file rc=0
    load_host
    BUCKET="$(setting BUCKET)"
    [[ "$BUCKET" =~ ^[a-z0-9-]{6,63}$ ]] || die "no valid BUCKET= line in $CONFIG_FILE"
    if ! token="$("$SECURITY" find-generic-password -a backup-runner -s backup-agent-history-op -w 2>/dev/null)" || [ -z "$token" ]; then
        [ -r "$token_file" ] || die "no service-account token in Keychain or $token_file (see HUMAN_STEPS.md)"
        token="$(cat "$token_file")"
    fi
    env_file="$(mktemp "${TMPDIR:-/tmp}/backup-env-XXXXXXXX")"
    # op:// references only, never values.
    cat > "$env_file" <<REFS
B2_ACCOUNT_ID=op://backup-ops/${HOST_NAME}-b2/application_key_id
B2_ACCOUNT_KEY=op://backup-ops/${HOST_NAME}-b2/application_key
RESTIC_PASSWORD=op://backup-ops/${HOST_NAME}-restic/password
REFS
    OP_SERVICE_ACCOUNT_TOKEN="$token" RESTIC_REPOSITORY="b2:$BUCKET" \
        op run --env-file "$env_file" -- /usr/bin/env -u OP_SERVICE_ACCOUNT_TOKEN "$@" || rc=$?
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
    MIRROR_COUNT="${result% *}"
    say "raw mirror ok: $MIRROR_COUNT manifests, all blobs present"
}

# ---- local snapshot ----------------------------------------------------------

stage() { # directory that does not exist yet
    local dir="$1" cass_staged cass_live
    require_tools sqlite3 jq cass
    [ ! -e "$dir" ] || die "$dir already exists; stage needs a new directory"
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
        --argjson mirror "$MIRROR_COUNT" \
        '{atuin: $atuin, cass: $cass, mirror_manifests: $mirror}' > "$dir/counts.json"
    say "counts: $(jq -c . "$dir/counts.json")"
}

# ---- commands ----------------------------------------------------------------

# Names the counts that are zero, or well below the last successful run.
shrunk() { # counts.json
    local previous='{}'
    [ ! -r "$BASELINE" ] || previous="$(cat "$BASELINE")"
    jq -r --argjson previous "$previous" --argjson min "$MIN_PERCENT" '
        def metrics: {
            "atuin history": .atuin.history,
            "cass conversations": .cass.conversations,
            "cass messages": .cass.messages,
            "mirror manifests": .mirror_manifests };
        ($previous | metrics) as $old | metrics | to_entries
        | map(select((.value // 0) == 0 or .value * 100 < ($old[.key] // 0) * $min)
              | "\(.key): \($old[.key] // "none") -> \(.value)")
        | join(", ")' "$1"
}

on_backup_exit() {
    local rc=$?
    rm -rf "$STAGE"
    if [ "$rc" -eq 0 ]; then ping_monitor ""; else ping_monitor /fail; fi
}

# A job after the daily backup, when its last success is old enough. A failure
# sends its own alert and leaves no stamp, so it is tried again the next day.
run_if_due() { # name, days, command...
    local stamp="$BACKUP_ROOT/last-$1" days="$2"
    shift 2
    [ -z "$(find "$stamp" -mmin "-$((days * 1440 - 60))" 2>/dev/null)" ] || return 0
    if "$@"; then touch "$stamp"; fi
}

# A sleeping Mac wakes for a few seconds without a network, so one fixed time
# is not enough. Skipping is silent: the monitoring check raises the alert if
# success pings stay away.
cmd_scheduled() {
    local day since="$BACKUP_ROOT/due-since" here
    [ $# -eq 0 ] || die "usage: $0 scheduled"
    # A backup is due if none succeeded since the most recent RUN_HOUR.
    day="$(date +%Y%m%d)"
    [ "$((10#$(date +%H)))" -ge "$RUN_HOUR" ] || day="$(date -v-1d +%Y%m%d)"
    touch -t "$day$(printf '%02d' "$RUN_HOUR")00" "$since"
    [ -z "$(find "$BASELINE" -newer "$since" 2>/dev/null)" ] || return 0
    "$CURL" --silent --head --max-time 10 --output /dev/null https://my.1password.com || return 0

    "$BASH" "$0" backup
    here="$(cd "$(dirname "$0")" && pwd)"
    run_if_due health-check 7 "$BASH" "$here/agents-doctor" --no-canary --alert
    run_if_due restore-test 30 "$BASH" "$0" verify --alert
}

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

cmd_backup() {
    local accept_drop=0 drops counts
    trap on_backup_exit EXIT
    trap 'exit 143' HUP INT TERM
    case "$*" in
        '') ;;
        --accept-drop) accept_drop=1 ;;
        *) die "usage: $0 backup [--accept-drop]" ;;
    esac
    require_tools restic op
    load_host
    rm -rf "$STAGE"   # left over only if an earlier run was killed
    stage "$STAGE"
    drops="$(shrunk "$STAGE/counts.json")"
    if [ -n "$drops" ]; then
        [ "$accept_drop" = 1 ] || die "counts dropped, nothing uploaded: $drops (if intended: $0 backup --accept-drop)"
        say "accepting dropped counts: $drops"
    fi
    counts="$(cat "$STAGE/counts.json")"
    restic_run unlock   # removes stale locks only
    say "uploading"
    (cd "$STAGE" && restic_run backup . --host "$HOST_NAME" --tag "$TAG" --ignore-inode) ||
        die "restic backup failed (exit $?)"
    printf '%s\n' "$counts" > "$BASELINE"
    say "done"
}

# A passing restore test sends nothing: success pings mean "a backup was made".
on_verify_exit() {
    local rc=$?
    rm -rf "$RESTORE"
    if [ "$rc" -ne 0 ] && [ "$VERIFY_ALERT" = 1 ]; then ping_monitor /fail; fi
}

cmd_verify() {
    local expected actual max_ts
    VERIFY_ALERT=0
    case "$*" in
        '') ;;
        --alert) VERIFY_ALERT=1 ;;
        *) die "usage: $0 verify [--alert]" ;;
    esac
    trap on_verify_exit EXIT
    trap 'exit 143' HUP INT TERM
    require_tools restic op sqlite3 jq cass
    load_host
    rm -rf "$RESTORE"
    mkdir -p "$RESTORE"
    restic_run restore latest --host "$HOST_NAME" --tag "$TAG" --target "$RESTORE" --verify

    check_db "$RESTORE/atuin-history.db"
    check_db "$RESTORE/cass/agent_search.db"
    check_mirror "$RESTORE/raw-mirror/v1"
    expected="$(jq -cS . "$RESTORE/counts.json")"
    actual="$(jq -cnS --argjson atuin "$(atuin_counts "$RESTORE/atuin-history.db")" \
        --argjson cass "$(cass_counts "$RESTORE/cass/agent_search.db")" \
        --argjson mirror "$MIRROR_COUNT" --argjson expected "$expected" \
        '{atuin: $atuin, cass: $cass}
         + if $expected | has("mirror_manifests") then {mirror_manifests: $mirror} else {} end')"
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
        /usr/bin/pkill -P $$ sleep || true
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
    backup)    cmd_backup "$@" ;;
    scheduled) cmd_scheduled "$@" ;;
    init)      cmd_init ;;
    verify)    cmd_verify "$@" ;;
    check)     restic_run check "$@" ;;
    snapshots) load_host; restic_run snapshots --host "$HOST_NAME" --tag "$TAG" --json ;;
    lock-test) cmd_lock_test ;;
    ping-test) ping_monitor "" ;;
    ping-fail) ping_monitor /fail ;;
    stage)     [ $# -eq 1 ] || die "usage: $0 stage DIR"; stage "$1" ;;
    *)         die "unknown command '$CMD'" ;;
esac
