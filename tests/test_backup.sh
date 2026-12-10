#!/bin/bash
# End-to-end test of scripts/backup-agent-history.sh with synthetic data, a
# local restic repository and stand-ins for op, cass, security and curl.
# Nothing real is read: HOME is a temporary directory and no network is used.
#
# Needs restic, sqlite3 and jq on PATH. Usage: tests/test_backup.sh
set -euo pipefail

SRC="$(cd "$(dirname "$0")/.." && pwd)/scripts/backup-agent-history.sh"
T="$(mktemp -d "${TMPDIR:-/tmp}/backup-test-XXXXXXXX")"
trap 'rm -rf "$T"' EXIT
H="$T/home"
BIN="$H/.nix-profile/bin"
CASS="$H/Library/Application Support/com.coding-agent-search.coding-agent-search"
STATE="$H/Library/Application Support/com.dicklesworthstone.backup-agent-history"
mkdir -p "$BIN" "$H/.local/bin" "$H/.config/backup-agent-history" "$H/.local/share/atuin" \
    "$CASS/schedule" "$CASS/raw-mirror/v1/blobs" "$CASS/raw-mirror/v1/manifests"

for tool in restic sqlite3 jq; do
    path="$(command -v "$tool")" || { echo "test: $tool not found on PATH" >&2; exit 2; }
    ln -s "$path" "$BIN/$tool"
done

script() { # path, body
    printf '#!/bin/bash\n%s\n' "$2" > "$1"
    chmod +x "$1"
}
# op run --env-file FILE -- CMD...: point restic at the local repository.
script "$BIN/op" '[ "$1" = run ] || { echo stub-op; exit 0; }
while [ $# -gt 0 ] && [ "$1" != -- ]; do shift; done; shift
export RESTIC_REPOSITORY="$(cat "$HOME/repo-path")" RESTIC_PASSWORD=test RESTIC_CACHE_DIR="$HOME/cache"
exec "$@"'
cat > "$H/.local/bin/cass" <<'CASS_STUB'
#!/bin/bash
db="$HOME/Library/Application Support/com.coding-agent-search.coding-agent-search/agent_search.db"
while [ $# -gt 0 ]; do [ "$1" != --db ] || db="$2"; shift; done
sqlite3 "$db" "SELECT json_object('conversations', (SELECT count(*) FROM conversations), 'messages', (SELECT count(*) FROM messages));"
CASS_STUB
chmod +x "$H/.local/bin/cass"
script "$T/security" 'echo test-token'
script "$T/curl" 'case " $* " in *" --head "*) [ ! -e "$HOME/offline" ]; exit ;; esac
echo "ARGS $*" >> "$HOME/pings"; cat >> "$HOME/pings"'
# Planted programs in the user-writable directory must never be picked up.
for tool in sed awk tail; do
    script "$H/.local/bin/$tool" 'touch "$HOME/planted-was-run"; exit 1'
done

# The only change to the script under test: where security and curl live.
grep -qx 'SECURITY=/usr/bin/security' "$SRC" && grep -qx 'CURL=/usr/bin/curl' "$SRC" ||
    { echo "test: expected SECURITY= and CURL= lines not found" >&2; exit 2; }
sed -e "s|^SECURITY=/usr/bin/security\$|SECURITY=$T/security|" -e "s|^CURL=/usr/bin/curl\$|CURL=$T/curl|" \
    "$SRC" > "$T/backup-agent-history.sh"
cp "$(dirname "$SRC")/agents-doctor.sh" "$T/agents-doctor"

# ---- synthetic data ----------------------------------------------------------
sqlite3 "$H/.local/share/atuin/history.db" "CREATE TABLE history(id INTEGER PRIMARY KEY, timestamp INTEGER);
    WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i<10) INSERT INTO history SELECT i, i FROM n;"
sqlite3 "$CASS/agent_search.db" "CREATE TABLE agents(id INTEGER PRIMARY KEY, slug TEXT);
    CREATE TABLE conversations(id INTEGER PRIMARY KEY, agent_id INTEGER);
    CREATE TABLE messages(id INTEGER PRIMARY KEY);
    INSERT INTO agents VALUES (1, 'codex'); INSERT INTO conversations VALUES (1,1),(2,1);
    INSERT INTO messages VALUES (1),(2),(3);"
printf 'blob' > "$CASS/raw-mirror/v1/blobs/a"
printf '{"blob_relative_path":"blobs/a","blob_size_bytes":4}\n' > "$CASS/raw-mirror/v1/manifests/a.json"
printf 'BUCKET=test-bucket\nHOST=test-host\ntouch "$HOME/config-was-executed"\n' > "$H/.config/backup-agent-history/config"
printf 'https://example.invalid/ping/abc\n' > "$H/.config/backup-agent-history/ping-url"
echo "$T/repo" > "$H/repo-path"

# ---- helpers -----------------------------------------------------------------
FAILED=0
run() { env -i HOME="$H" PATH=/usr/bin:/bin TMPDIR="$T" /bin/bash "$T/backup-agent-history.sh" "$@" > "$T/out" 2>&1; }
doctor() { env -i HOME="$H" PATH=/usr/bin:/bin TMPDIR="$T" /bin/bash "$T/agents-doctor" --no-canary "$@" > "$T/out" 2>&1; }
pings() { wc -l < "$H/pings" | tr -d ' '; }
check() { # description, command...
    local what="$1"; shift
    if "$@"; then
        echo "ok    $what"
    else
        echo "FAIL  $what"; tail -n 8 "$T/out" | sed 's/^/        /'; FAILED=1
    fi
}
succeeds() { run "$@"; }
fails() { ! run "$@"; }
said() { grep -q -- "$1" "$T/out"; }
snapshots() { RESTIC_PASSWORD="test" restic -r "$T/repo" --cache-dir "$H/cache" snapshots --json | jq length; }
last_ping() { tail -n 1 "$H/pings"; }
pinged_ok() { [ "$(last_ping)" = 'url = "https://example.invalid/ping/abc"' ]; }
pinged_fail() { [ "$(last_ping)" = 'url = "https://example.invalid/ping/abc/fail"' ]; }

# ---- tests -------------------------------------------------------------------
check "init creates the repository" succeeds init
check "init again succeeds" succeeds init
check "init says it already exists" said "already exists"

check "backup succeeds" succeeds backup
check "success is pinged" pinged_ok
check "one snapshot exists" test "$(snapshots)" = 1
check "verify passes" succeeds verify
check "lock-test passes" succeeds lock-test

sqlite3 "$H/.local/share/atuin/history.db" "DELETE FROM history WHERE id > 7;"
check "backup fails when a count drops below 80%" fails backup
check "the drop is named" said "atuin history: 10 -> 7"
check "failure is pinged" pinged_fail
check "nothing was uploaded" test "$(snapshots)" = 1
check "--accept-drop uploads" succeeds backup --accept-drop
check "the new counts become the baseline" test "$(jq .atuin.history "$STATE/last-counts.json")" = 7
check "the next normal backup passes" succeeds backup

mv "$CASS/raw-mirror/v1/manifests/a.json" "$T/a.json"
check "backup fails when the mirror is empty" fails backup
check "because of the mirror count" said "mirror manifests: 1 -> 0"
mv "$T/a.json" "$CASS/raw-mirror/v1/manifests/a.json"

echo "$T/no-such-repo" > "$H/repo-path"
check "backup fails when the repository is unreachable" fails backup
check "because of the repository" said "repository does not exist"
check "that failure is pinged" pinged_fail
check "no staging copy is left behind" test ! -e "$STATE/staging/current"
echo "$T/repo" > "$H/repo-path"

mkdir "$T/precious" && echo keep > "$T/precious/file"
check "stage refuses an existing directory" fails stage "$T/precious"
check "because it exists" said "already exists"
check "and leaves it alone" test -f "$T/precious/file"
check "stage works with a new directory" succeeds stage "$T/new-stage"

# The doctor fails here (no atuin, unreachable repository).
echo "$T/no-such-repo" > "$H/repo-path"
before="$(pings)"
check "the doctor fails on a broken setup" test "$(doctor && echo pass || echo fail)" = fail
check "without --alert it pings nothing" test "$(pings)" = "$before"
check "with --alert it still fails" test "$(doctor --alert && echo pass || echo fail)" = fail
check "and sends a failure ping" pinged_fail
echo "$T/repo" > "$H/repo-path"

before="$(pings)"
check "a passing restore test succeeds" succeeds verify --alert
check "and pings nothing" test "$(pings)" = "$before"
echo "$T/no-such-repo" > "$H/repo-path"
check "a failing restore test without --alert fails" fails verify
check "and pings nothing" test "$(pings)" = "$before"
check "with --alert it fails" fails verify --alert
check "and sends a failure ping" pinged_fail
check "no restored copy is left behind" test ! -e "$STATE/restore"
echo "$T/repo" > "$H/repo-path"

# Stand-in doctor, to see when `scheduled` runs it.
script "$T/agents-doctor" 'echo "$*" >> "$HOME/doctor-runs"; [ ! -e "$HOME/doctor-broken" ]'
doctor_runs() { cat "$H/doctor-runs" 2>/dev/null | wc -l | tr -d ' '; }
before="$(snapshots)"
check "a scheduled run soon after a success succeeds" succeeds scheduled
check "and does nothing" test "$(snapshots)" = "$before"
touch -t 202001010000 "$STATE/last-counts.json"
touch "$H/offline"
pings_before="$(pings)"
check "a stale scheduled run without network exits quietly" succeeds scheduled
check "uploading nothing" test "$(snapshots)" = "$before"
check "and pinging nothing" test "$(pings)" = "$pings_before"
rm "$H/offline"
check "a stale scheduled run with network succeeds" succeeds scheduled
check "and makes a snapshot" test "$(snapshots)" = "$((before + 1))"
check "it ran the health check with alerts" grep -qx -- '--no-canary --alert' "$H/doctor-runs"
check "and the restore test" said "verify passed"
check "and recorded both" test -f "$STATE/last-health-check" -a -f "$STATE/last-restore-test"

day="$(date +%Y%m%d)"
[ "$((10#$(date +%H)))" -ge 10 ] || day="$(date -v-1d +%Y%m%d)"
before="$(snapshots)"
touch -t "${day}1001" "$STATE/last-counts.json"
check "a backup after the last 10:00 is not repeated" succeeds scheduled
check "so nothing is uploaded" test "$(snapshots)" = "$before"
touch -t "${day}0959" "$STATE/last-counts.json"
check "a backup from before the last 10:00 is due" succeeds scheduled
check "so one is uploaded" test "$(snapshots)" = "$((before + 1))"
check "the health check is not repeated within a week" test "$(doctor_runs)" = 1
check "nor the restore test within 30 days" test "$(grep -c 'verify passed' "$T/out")" = 0

touch "$H/doctor-broken"
rm "$STATE/last-health-check"
touch -t 202001010000 "$STATE/last-counts.json"
check "a failing health check does not fail the backup" succeeds scheduled
check "and is not recorded as done" test ! -e "$STATE/last-health-check"
rm "$H/doctor-broken"
before="$(snapshots)"
check "under the configured host" test "$(RESTIC_PASSWORD="test" restic -r "$T/repo" --cache-dir "$H/cache" snapshots --tag agent-history --json | jq -r '[.[].hostname] | unique | join(",")')" = test-host

config="$H/.config/backup-agent-history/config"
cp "$config" "$T/config"
grep -v '^HOST=' "$T/config" > "$config"
check "backup fails without a HOST= line" fails backup
check "and says so" said "no valid HOST="
cp "$T/config" "$config"

mv "$H/.config/backup-agent-history/ping-url" "$T/ping-url"
check "backup still succeeds with no ping address" succeeds backup
check "and warns about it" said "nothing will alert you"

check "the ping address is never a command argument" test "$(grep '^ARGS' "$H/pings" | grep -c example.invalid)" = 0
check "the config file is not executed" test ! -e "$H/config-was-executed"
check "planted programs were not run" test ! -e "$H/planted-was-run"

[ "$FAILED" = 0 ] && echo "all tests passed" || { echo "tests FAILED"; exit 1; }
