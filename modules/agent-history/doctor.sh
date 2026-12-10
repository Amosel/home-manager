#!/bin/bash
# ============================================================================
# agents-doctor - health checks for the encrypted coding-agent history
# backup pipeline (backup + doctor). Read-only except for the optional canary.
#
# Checks:
#   1. tools + versions (restic, cass, atuin, sqlite3, op, jq)
#   2. launchd job loaded (org.nix-community.home.backup-agent-history)
#   3. Atuin + cass data files present / readable
#   4. latest restic snapshot age
#   5. Atuin vs cass per-connector conversation counts
#   6. canary session reaching Atuin (marked synthetic row; cass is checked
#      via its health endpoint - no fake cass conversation is invented here)
#   7. restic check (read-only subset, no lock)
#
# Repository access goes through backup-agent-history.sh, next to this script.
#
# Usage:
#   agents-doctor            run all checks (canary enabled)
#   agents-doctor --no-canary  skip the synthetic canary session
#   agents-doctor --alert      send a failure ping if a critical check fails; a
#                              passing run sends nothing, so that success pings
#                              keep meaning "a backup was made"
#
# Exit code: 0 if all critical checks pass, 1 otherwise.
# ============================================================================

set -uo pipefail

HOME_DIR="${HOME:-$(eval echo "~$(whoami)")}"
CONFIG_FILE="$HOME_DIR/.config/backup-agent-history/config"

ATUIN_DB="$HOME_DIR/.local/share/atuin/history.db"
CASS_DATA="$HOME_DIR/Library/Application Support/com.coding-agent-search.coding-agent-search"
CASS_DB="$CASS_DATA/agent_search.db"
CASS_RAW_MIRROR="$CASS_DATA/raw-mirror"

PATH="$HOME_DIR/.nix-profile/bin:/usr/bin:/bin:/opt/homebrew/bin:$HOME_DIR/.local/bin"
export PATH


SKIP_CANARY=0
ALERT=0
while [ $# -gt 0 ]; do
    case "$1" in
        --no-canary) SKIP_CANARY=1 ;;
        --alert)     ALERT=1 ;;
        -h|--help)   echo "usage: agents-doctor [--no-canary] [--alert]"; exit 0 ;;
        *) echo "unknown argument: $1" >&2; exit 2 ;;
    esac
    shift
done

BUCKET=""
[ ! -r "$CONFIG_FILE" ] || BUCKET="$(sed -n 's/^BUCKET=//p' "$CONFIG_FILE" | head -n 1)"

PASS=0; FAIL=0; WARN=0; NOTE=0
ok()   { PASS=$((PASS+1)); printf '  \033[32mPASS\033[0m  %s\n' "$*"; }
fail() { FAIL=$((FAIL+1)); printf '  \033[31mFAIL\033[0m  %s\n' "$*"; }
warn() { WARN=$((WARN+1)); printf '  \033[33mWARN\033[0m  %s\n' "$*"; }
info() { NOTE=$((NOTE+1)); printf '  \033[36mINFO\033[0m  %s\n' "$*"; }
section() { printf '\n\033[1m== %s ==\033[0m\n' "$*"; }

# ---- helpers ---------------------------------------------------------------

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/agents-doctor-XXXXXXXX")"
chmod 700 "$TMP_DIR"
# shellcheck disable=SC2329
cleanup() { rm -rf "$TMP_DIR"; }
trap cleanup EXIT

WRAPPER="$(cd "$(dirname "$0")" && pwd)/backup-agent-history.sh"
MAX_AGE_HOURS=36

# ---- 1. tools + versions --------------------------------------------------
section "tools + versions"

for tool in restic cass atuin sqlite3 op jq; do
    if command -v "$tool" >/dev/null 2>&1; then
        case "$tool" in
            restic) v="$(restic version 2>&1 | head -1)" ;;
            cass)   v="$(cass --version 2>&1 | head -1)" ;;
            atuin)  v="$(atuin --version 2>&1 | head -1)" ;;
            sqlite3) v="$(sqlite3 --version 2>&1 | head -1)" ;;
            op)     v="$(op --version 2>&1 | head -1)" ;;
            jq)     v="$(jq --version 2>&1 | head -1)" ;;
        esac
        ok "$tool: ${v:-unknown}"
    else
        fail "$tool: not found in PATH ($PATH)"
    fi
done

# ---- 2. launchd job loaded --------------------------------------------------
section "launchd job"
if launchctl list org.nix-community.home.backup-agent-history >/dev/null 2>&1; then
    ok "launchd job loaded (org.nix-community.home.backup-agent-history)"
else
    fail "launchd job NOT loaded in launchctl list"
fi

if [ -s "$HOME_DIR/.config/backup-agent-history/ping-url" ]; then
    ok "alert address configured"
else
    fail "no ping-url file: nothing will alert you if backups stop (see HUMAN_STEPS.md)"
fi

# ---- 3. data files -----------------------------------------------------------
section "data files"

if [ -r "$ATUIN_DB" ]; then
    ATUIN_COUNT="$(sqlite3 "$ATUIN_DB" "select count(*) from history where deleted_at is null;" 2>/dev/null || echo '?')"
    ok "Atuin history DB present (rows: $ATUIN_COUNT)"
else
    fail "Atuin history DB missing: $ATUIN_DB"
    ATUIN_COUNT='?'
fi

if [ -r "$CASS_DB" ]; then
    CASS_COUNT="$(cass stats --json 2>/dev/null | jq -r '.conversations // "?"' 2>/dev/null || echo '?')"
    ok "cass canonical DB present (conversations: $CASS_COUNT)"
else
    fail "cass canonical DB missing: $CASS_DB"
    CASS_COUNT='?'
fi

if [ -d "$CASS_RAW_MIRROR" ]; then
    ok "raw mirror present ($(du -sh "$CASS_RAW_MIRROR" 2>/dev/null | cut -f1))"
else
    warn "raw mirror missing: $CASS_RAW_MIRROR (backup will miss it)"
fi

# ---- 4. snapshot age ---------------------------------------------------------
section "last snapshot (restic)"

if [ -z "$BUCKET" ]; then
    warn "BUCKET not configured ($CONFIG_FILE) - skipping restic checks"
elif "$BASH" "$WRAPPER" snapshots > "$TMP_DIR/snap.json" 2> "$TMP_DIR/snap.err"; then
    # Newest snapshot's age in hours. restic prints nanoseconds, which older
    # Pythons cannot parse, so the fraction is dropped.
    if AGE_RESULT="$(/usr/bin/python3 -I -c '
import json, re, sys
from datetime import datetime, timezone
times = [datetime.fromisoformat(re.sub(r"\.\d+", "", s["time"]).replace("Z", "+00:00"))
         for s in json.load(open(sys.argv[1])) or []]
if not times:
    sys.exit(3)
newest = max(times)
age = (datetime.now(timezone.utc) - newest).total_seconds() / 3600
print(newest.isoformat(), "%.1f" % age, "fresh" if age <= float(sys.argv[2]) else "stale")
' "$TMP_DIR/snap.json" "$MAX_AGE_HOURS" 2>/dev/null)"; then
        case "$AGE_RESULT" in
            *fresh) ok "latest snapshot (time, age in hours): $AGE_RESULT" ;;
            *)      fail "latest snapshot is older than $MAX_AGE_HOURS h: $AGE_RESULT" ;;
        esac
    else
        fail "no snapshot found, or the snapshot list could not be parsed"
    fi
else
    cat "$TMP_DIR/snap.err" >&2
    fail "could not list snapshots (see error above)"
fi

# ---- 5. atuin vs cass counts --------------------------------------------------
section "counts per connector"

printf '  atuin history rows: '
printf '%s\n' "$ATUIN_COUNT"

printf '  cass per-agent conversations:\n'
if cass stats --json 2>/dev/null > "$TMP_DIR/cass-stats.json"; then
    jq -r '.by_agent[]? | "    \(.agent): \(.count)"' "$TMP_DIR/cass-stats.json"
    jq -r '.conversations as $c | "    total: \($c) conversations"' "$TMP_DIR/cass-stats.json"
else
    fail "cass stats --json failed"
fi

# ---- 6. canary session --------------------------------------------------------
section "canary session"

if [ "$SKIP_CANARY" = "1" ]; then
    info "canary skipped (--no-canary)"
else
    CANARY_TS="$(date +%s)"
    CANARY_TAG="doctor-canary-$CANARY_TS"
    echo "  creating canary session marker: $CANARY_TAG"
    CANARY_ID="$(atuin history start --author "$CANARY_TAG" -- "echo $CANARY_TAG" 2>/dev/null)" || CANARY_ID=""
    if [ -n "$CANARY_ID" ]; then
        if atuin history end --exit 0 "$CANARY_ID" >/dev/null 2>&1; then
            N="$(sqlite3 "$ATUIN_DB" "select count(*) from history where author='$CANARY_TAG';" 2>/dev/null || echo '?')"
            if [ "$N" != '?' ] && [ "$N" -gt 0 ]; then
                ok "canary session recorded in Atuin (row count: $N) -- it remains in history (marked)"
            else
                fail "canary session not recorded in Atuin (row count: $N)"
            fi
        else
            fail "atuin history end failed (exit $?)"
        fi
    else
        fail "atuin history start failed"
    fi
    if cass health >/dev/null 2>&1; then
        ok "cass health check passed"
    else
        warn "cass health check failed (not fatal - run: cass health)"
    fi
    info "no synthetic cass conversation was created (cass indexes real agent sessions; a fake one is not safe to invent)"
fi

# ---- 7. restic check (read-only subset) ---------------------------------------
section "restic check (read-only subset)"

if [ -z "$BUCKET" ]; then
    warn "skipping restic check (BUCKET not configured)"
elif "$BASH" "$WRAPPER" check --no-lock --read-data-subset "5%" > "$TMP_DIR/check.out" 2>&1; then
    ok "restic check passed (read-only, 5% data subset)"
    tail -5 "$TMP_DIR/check.out"
else
    cat "$TMP_DIR/check.out" >&2
    fail "restic check failed (see above)"
fi

# ---- summary -------------------------------------------------------------------
section "summary"
printf '  pass: %d  fail: %d  warn: %d  info: %d\n' "$PASS" "$FAIL" "$WARN" "$NOTE"

if [ "$FAIL" -gt 0 ]; then
    echo "agents-doctor: FAIL ($FAIL checks failed)"
    [ "$ALERT" = 0 ] || "$BASH" "$WRAPPER" ping-fail
    exit 1
fi
echo "agents-doctor: OK"
exit 0
