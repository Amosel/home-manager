#!/bin/bash
# ============================================================================
# setup-admin.sh - One-time Backblaze B2 setup for encrypted agent-history
# backups. IT MUST BE RUN BY YOU (the account owner), NOT BY AN AUTOMATED AGENT.
#
# What it does
# ------------
#   1. Creates a per-host B2 bucket "<prefix>-<host>-<rand>" (kept all versions).
#   2. Creates a restricted application key (listBuckets,listFiles,readFiles,
#      writeFiles - NO deleteFiles - and writes it into 1Password).
#   3. Writes the generated restic password into 1Password.
#   4. Writes a per-host config file consumed by the nightly backup job.
#
# What it NEVER does
# ------------------
#   * prints, logs, or writes any *secret value* to the screen, files, or git.
#   * needs or stores an OP_SERVICE_ACCOUNT_TOKEN. It authenticates to
#     1Password as the signed-in human user (1Password desktop app integration
#     or a desktop `op signin`).
#
# What it leaves behind
# ---------------------
#   `b2 account authorize` overwrites the b2 CLI account cache
#   (~/.b2_account_info) with the ADMIN key. Clear it afterwards:
#       nix run --inputs-from <this repo> nixpkgs#backblaze-b2 -- account clear
#
# 1Password authentication (read this)
# ------------------------------------
#   This script uses `op` against the human user's session, never a service
#   account. Sign in first:
#       op signin            # or enable the 1Password app integration
#   Verify access with:
#       op vault list --format=json
#   OP_ACCOUNT can explicitly select the same account for every op command.
#   The 1Password vault is named exactly "backup-ops".
#
#   The vault must already exist (it cannot be created here). The runtime job
#   uses a separate service account: its token lives in the macOS Keychain
#   item account "backup-runner", service "backup-agent-history-op" (or a
#   0600 file) and is NOT created or read by this script.
#
#   Secrets are never logged: the restricted key and the restic password are
#   only written through op templates (on stdin) / the op CLI's own password
#   generator.
#
#   Step 0 creates and deletes a dummy item "setup-admin-probe-..." to prove
#   write access. The deleted probe stays in Recently Deleted for 30 days.
#
# Re-runs and failures
# --------------------
#   The script stops, changing nothing in B2 or 1Password except the probe, if
#   the items, config file, a "<prefix>-<host>-xxxx" bucket or the key name
#   already exist. It never deletes B2 resources; after a partial run it prints
#   what is left over and the commands to remove it.
#
# Ephemeral b2 CLI (not part of the system config)
# ------------------------------------------------
#   This script does NOT install b2 anywhere. It runs the CLI ephemerally
#   through this flake's locked nixpkgs input:
#       nix run --inputs-from <this repo> nixpkgs#backblaze-b2 -- <cmd>
#   (nixpkgs ships backblaze-b2 4.7.1, command-line tool for the Backblaze
#   B2 API. If the nixpkgs package disappeared, the intended fallback is
#   `uvx --from b2 b2 ...` — not used in this repo on purpose.)
#
# Requirements
# ------------
#   * nix + nixpkgs#backblaze-b2 (network on first use to fetch it)
#   * op CLI (1Password CLI 2.x) signed in via the 1Password desktop app
#   * jq, openssl
#   * You already have the account's *admin* application key (the master key
#     from the B2 web UI, or an admin-restricted key). Provide it as the
#     environment variables B2_APPLICATION_KEY_ID and B2_APPLICATION_KEY in
#     your shell before running this script. They are never echoed.
#
# Usage
# -----
#   export B2_APPLICATION_KEY_ID=...
#   export B2_APPLICATION_KEY=...
#   ./setup-admin.sh
#
# After it completes, review the printed summary, then run the nightly
# backup once by hand (see HUMAN_STEPS.md).
# ============================================================================

set -euo pipefail

# ---- ephemeral b2 CLI (pinned by flake.lock, never installed into the system)
REPO_DIR="$(cd "$(dirname "$0")" && pwd)"
B2() {
    nix run --inputs-from "$REPO_DIR" nixpkgs#backblaze-b2 -- "$@"
}

# ---- configuration (edit me if needed) ──────────────────────────────────────
# EDIT ME: bucket prefix. The bucket name is <prefix>-<host>-<rand> and is
# sanitized to B2's rules (lowercase letters, digits, dashes; 3-63 chars).
# The 1Password item names keep the raw host name.
PREFIX="backup"
HOST="$(hostname -s)"
HOST_SANITIZED="$(printf '%s' "$HOST" | tr '[:upper:]' '[:lower:]' | tr -c 'a-z0-9-' '-' | sed 's/-\+/-/g; s/^-//; s/-$//')"
RANDOM_SUFFIX="$(openssl rand -hex 2)"
BUCKET="${PREFIX}-${HOST_SANITIZED}-${RANDOM_SUFFIX}"
KEY_NAME="${HOST_SANITIZED}-backup"

BACKUP_ROOT="$HOME/.config/backup-agent-history"
CONFIG_FILE="$BACKUP_ROOT/config"
ITEM_B2="$HOST-b2"
ITEM_RESTIC="$HOST-restic"
VAULT="backup-ops"

say()  { printf '%s\n' "$*"; }
err()  { printf '%s\n' "$*" >&2; }
die()  { printf 'error: %s\n' "$*" >&2; exit 1; }

set +x   # never trace: the application key passes through shell variables

# ---- failure report -------------------------------------------------------
# State for the EXIT trap, so any failure names what was left behind.
PROBE_TITLE=""
BUCKET_CREATED=0
KEY_ATTEMPTED=0
KEY_ID=""
KEY_SECRET=""
B2_ITEM_WRITTEN=0
RESTIC_ITEM_WRITTEN=0
COMPLETE=0
B2_CMD="nix run --inputs-from $REPO_DIR nixpkgs#backblaze-b2 --"

on_exit() {
    local status=$?
    set +e
    KEY_SECRET=""
    if [ -n "$PROBE_TITLE" ]; then
        err ""
        err "The probe item may still exist. Remove it with:"
        err "  op item delete '$PROBE_TITLE' --vault '$VAULT'"
    fi
    if [ "$COMPLETE" = 1 ] || { [ "$BUCKET_CREATED" = 0 ] && [ "$KEY_ATTEMPTED" = 0 ]; }; then
        return "$status"
    fi
    err ""
    err "SETUP INCOMPLETE. Nothing in B2 was deleted. Left over:"
    if [ -n "$KEY_ID" ]; then
        err "  application key '$KEY_NAME', key ID: $KEY_ID"
        err "    delete it:  $B2_CMD key delete $KEY_ID"
    elif [ "$KEY_ATTEMPTED" = 1 ]; then
        err "  an application key named '$KEY_NAME' may exist; its ID is unknown"
        err "    find it:    $B2_CMD key list"
        err "    delete it:  $B2_CMD key delete <key ID>"
    fi
    if [ "$BUCKET_CREATED" = 1 ]; then
        err "  bucket '$BUCKET'"
        err "    delete it:  $B2_CMD bucket delete $BUCKET"
    fi
    if [ "$B2_ITEM_WRITTEN" = 1 ]; then
        err "  1Password item '$ITEM_B2'"
        err "    delete it:  op item delete '$ITEM_B2' --vault '$VAULT'"
    fi
    if [ "$RESTIC_ITEM_WRITTEN" = 1 ]; then
        err "  1Password item '$ITEM_RESTIC'"
        err "    delete it:  op item delete '$ITEM_RESTIC' --vault '$VAULT'"
    fi
    err "Remove these before re-running; the script stops if they exist."
    [ "$status" -ne 0 ] || status=1
    exit "$status"
}
trap on_exit EXIT
trap 'exit 130' HUP INT TERM

# ---- 1Password helpers ----------------------------------------------------

# Login item JSON. Values travel through the environment into jq, so none of
# them appear in any process's argument list. Custom fields have no "purpose".
item_json() { # title key_id key_secret note
    ITEM_TITLE="$1" ITEM_KEY_ID="$2" ITEM_KEY_SECRET="$3" ITEM_NOTE="$4" jq -n '{
        title: env.ITEM_TITLE,
        category: "LOGIN",
        fields: [
            { id: "application_key_id", type: "STRING", label: "application_key_id", value: env.ITEM_KEY_ID },
            { id: "application_key", type: "CONCEALED", label: "application_key", value: env.ITEM_KEY_SECRET },
            { id: "notesPlain", type: "STRING", purpose: "NOTES", label: "notesPlain", value: env.ITEM_NOTE }
        ]
    }'
}

# On failure, OP_ERROR holds op's stderr. stdout (the created item) is dropped.
OP_ERROR=""
create_from_template() { # title key_id key_secret note
    OP_ERROR="$(item_json "$@" | op item create --vault "$VAULT" - 2>&1 >/dev/null)"
}
create_restic_item() {
    OP_ERROR="$(op item create --category login --vault "$VAULT" --title "$ITEM_RESTIC" \
        --generate-password='letters,digits,symbols,32' </dev/null 2>&1 >/dev/null)"
}
create_b2_item() {
    create_from_template "$ITEM_B2" "$KEY_ID" "$KEY_SECRET" \
        "backup bucket $BUCKET (listBuckets,listFiles,readFiles,writeFiles; no deleteFiles)"
}

print_op_error() {
    local message="$OP_ERROR"
    if [ -n "$KEY_SECRET" ]; then
        message="${message//"$KEY_SECRET"/[redacted]}"
    fi
    err "$message"
}

# Number of items with this title (case-insensitive, like op:// references).
# Fails if the vault cannot be listed; op's own error goes to stderr.
item_count() { # title
    local list
    list="$(op item list --vault "$VAULT" --format=json </dev/null)" || return 1
    printf '%s' "$list" | jq -es --arg title "$1" '
        if length == 1 and (.[0] | type == "array")
        then [.[0][] | select((.title | ascii_downcase) == ($title | ascii_downcase))] | length
        else error("unexpected item list") end'
}

# Try a write, then retry once. If a failed attempt turns out to have created
# the item, do not retry: a duplicate would make op:// references ambiguous.
write_item() { # title create_function
    local attempt count
    for attempt in 1 2; do
        "$2" && return 0
        err "op item create for '$1' failed (attempt $attempt of 2):"
        print_op_error
        if count="$(item_count "$1")" && [ "$count" != 0 ]; then
            err "'$1' now exists despite the error; not retrying. Inspect it in 1Password."
            [ "$count" = 1 ] || return 1
            return 0
        fi
        [ "$attempt" = 2 ] || sleep 3
    done
    return 1
}

# ---- preflight ────────────────────────────────────────────────────────────

command -v nix    >/dev/null 2>&1 || die "nix not found in PATH (needed to run b2 ephemerally)"
command -v op     >/dev/null 2>&1 || die "op not found in PATH"
command -v openssl >/dev/null 2>&1 || die "openssl not found in PATH"
command -v jq     >/dev/null 2>&1 || die "jq not found in PATH"

[ -n "${B2_APPLICATION_KEY_ID:-}" ]  || die "B2_APPLICATION_KEY_ID is not set; export it in your shell before running this script"
[ -n "${B2_APPLICATION_KEY:-}" ]    || die "B2_APPLICATION_KEY is not set; export it in your shell before running this script"

# Validate the bucket name against B2's charset.
if ! printf '%s' "$BUCKET" | grep -qE '^[a-z0-9][a-z0-9-]{2,62}$'; then
    die "computed bucket name '$BUCKET' is not valid for B2; adjust PREFIX or rename before running"
fi

# The vault must be readable before any mutation. Capture the complete listing
# to avoid grep -q / pipefail SIGPIPE races. op errors go to stderr.
say "step 0/5: checking the 1Password vault '$VAULT'..."
if VAULT_LIST="$(op vault list --format=json)"; then
    :
else
    OP_STATUS=$?
    die "op vault list failed (exit $OP_STATUS); vault visibility is unknown. Check the human session/account selection (OP_ACCOUNT)."
fi
if ! printf '%s\n' "$VAULT_LIST" | jq -e '
    type == "array" and all(.[];
        type == "object" and (.name | type == "string") and
        (.id | type == "string"))
' >/dev/null 2>&1; then
    die "op vault list returned unexpected JSON; vault visibility is unknown"
fi
VAULT_MATCH_COUNT="$(printf '%s\n' "$VAULT_LIST" | jq --arg vault "$VAULT" '
    [.[] | select(.name == $vault or .id == $vault)] | length
')"
unset VAULT_LIST
case "$VAULT_MATCH_COUNT" in
    1) ;;
    0) die "vault '$VAULT' is absent from this session's readable vault list (exact name/ID match). Service-account visibility does not establish human-session access. Check OP_ACCOUNT and the exact vault name/ID; no vault was created." ;;
    *) die "vault '$VAULT' matches multiple readable vaults; set VAULT to the intended vault ID" ;;
esac

# ---- step 0 continued: nothing may already exist, and writes must work -----

for title in "$ITEM_B2" "$ITEM_RESTIC"; do
    count="$(item_count "$title")" || die "could not list items in vault '$VAULT' (see op error above)"
    [ "$count" = 0 ] || die "1Password item '$title' already exists in '$VAULT'; stopping, nothing changed"
done
[ ! -e "$CONFIG_FILE" ] || die "$CONFIG_FILE already exists (setup was already run?); stopping, nothing changed"

say "step 0/5: write test (create and delete a dummy item in '$VAULT')..."
PROBE_TITLE="setup-admin-probe-${HOST_SANITIZED}-${RANDOM_SUFFIX}"
if ! create_from_template "$PROBE_TITLE" "dummy-id" "dummy-not-a-secret" "setup-admin.sh write test; safe to delete"; then
    print_op_error
    die "write test failed: cannot create an item in '$VAULT' (op error above)"
fi
if ! OP_ERROR="$(op item delete "$PROBE_TITLE" --vault "$VAULT" </dev/null 2>&1 >/dev/null)"; then
    print_op_error
    die "write test failed: created the dummy item but could not delete it (op error above)"
fi
PROBE_TITLE=""
say "  write test passed"

# ---- step 1: authorize, then check B2 for earlier resources ----------------

say "step 1/5: authorizing b2 with the admin key..."
B2 account authorize >/dev/null || die "b2 account authorize failed"

BUCKET_LIST="$(B2 bucket list --json)" || die "b2 bucket list failed"
EXISTING_BUCKETS="$(printf '%s' "$BUCKET_LIST" | jq -rs --arg re "^${PREFIX}-${HOST_SANITIZED}-[0-9a-f]{4}$" '
    if length == 1 and (.[0] | type == "array" and all(.[]; .bucketName | type == "string"))
    then [.[0][].bucketName | select(test($re))] | join(" ")
    else error("unexpected bucket list") end')" || die "could not parse 'b2 bucket list --json'"
KEY_LIST="$(B2 key list)" || die "b2 key list failed"
EXISTING_KEYS="$(printf '%s\n' "$KEY_LIST" | awk -v name="$KEY_NAME" '$2 == name { print $1 }')"

[ -z "$EXISTING_BUCKETS" ] || err "bucket already exists: $EXISTING_BUCKETS"
[ -z "$EXISTING_KEYS" ] || err "application key '$KEY_NAME' already exists, ID: $(printf '%s' "$EXISTING_KEYS" | tr '\n' ' ')"
[ -z "$EXISTING_BUCKETS$EXISTING_KEYS" ] || die "earlier B2 resources found; stopping, no bucket, key or item created"

say "bucket:  $BUCKET"
say "item:    op://$VAULT/$ITEM_B2 (restricted key: listBuckets,listFiles,readFiles,writeFiles)"
say "item:    op://$VAULT/$ITEM_RESTIC (restic password)"
printf 'Proceed? [y/N] '
read -r reply
[ "$reply" = "y" ] || { echo "aborted"; exit 1; }

# ---- step 2: create the bucket --------------------------------------------
# Lifecycle = keep all versions: no lifecycle rules are applied, so old
# versions of files are never deleted by the bucket itself.

say "step 2/5: creating bucket '$BUCKET' (allPrivate, keep-all-versions)..."
BUCKET_ID="$(B2 bucket create "$BUCKET" allPrivate)" || die "b2 bucket create failed (see error above; check '$B2_CMD bucket list')"
BUCKET_CREATED=1
say "  bucket created (bucket id: ${BUCKET_ID})"

# ---- step 3: create the restricted application key -------------------------
# Do NOT use --all-capabilities. Do NOT pass deleteFiles. The whole point of
# this step is that the key stored in 1Password is unable to delete anything.

say "step 3/5: creating restricted application key '$KEY_NAME'..."
KEY_ATTEMPTED=1
KEY_OUTPUT="$(B2 key create --bucket "$BUCKET" "$KEY_NAME" "listBuckets,listFiles,readFiles,writeFiles")" \
    || die "b2 key create failed"
# Expect exactly "<key id> <secret>". The raw output is never printed.
[[ "$KEY_OUTPUT" =~ ^[A-Za-z0-9]+\ [^[:space:]]+$ ]] || die "could not parse 'b2 key create' output"
KEY_ID="${KEY_OUTPUT%% *}"
KEY_SECRET="${KEY_OUTPUT#* }"
unset KEY_OUTPUT
say "  key created (key id: ${KEY_ID}) -- secret value was never printed"

# ---- step 4: write the secrets into 1Password ------------------------------

say "step 4/5: writing secrets to 1Password vault '$VAULT'..."

# 4a. Restricted key item, template on stdin.
write_item "$ITEM_B2" create_b2_item || die "could not write '$ITEM_B2' to 1Password"
B2_ITEM_WRITTEN=1
KEY_SECRET=""
say "  wrote $ITEM_B2"

# 4b. Restic password item. op generates the password automatically; the
# value never appears in the shell.
write_item "$ITEM_RESTIC" create_restic_item || die "could not write '$ITEM_RESTIC' to 1Password"
RESTIC_ITEM_WRITTEN=1
say "  wrote $ITEM_RESTIC (random 32-char password)"

# ---- step 5: per-host config for the nightly job ---------------------------
# Consumed by ~/bin/backup-agent-history.sh at runtime. Contains the bucket
# name only (non-secret) and is written 0600 anyway.

mkdir -p "$BACKUP_ROOT"
cat > "$CONFIG_FILE" <<EOF
BUCKET=$BUCKET
EOF
chmod 600 "$CONFIG_FILE"
COMPLETE=1
say "  wrote $CONFIG_FILE (BUCKET=$BUCKET, mode 0600)"

# ---- done ────────────────────────────────────────────────────────────────-
say ""
say "DONE. Next steps (manual, see HUMAN_STEPS.md):"
say "  1. Create the backup service account and store its token in the Keychain"
say "     (account: backup-runner, service: backup-agent-history-op) or as a"
say "     0600 file at $BACKUP_ROOT/op-service-account-token - see HUMAN_STEPS.md."
say "  2. Create the restic repository: ~/bin/backup-agent-history.sh init"
say "  3. Run the wrapper once by hand to verify: ~/bin/backup-agent-history.sh"
say "  4. Required: clear the cached admin key from this machine"
say "       $B2_CMD account clear"
say ""
say "Item references (never print the values):"
say "  op://$VAULT/$ITEM_B2"
say "  op://$VAULT/$ITEM_RESTIC"
say "  (1Password vault: $VAULT)"

# The repository is created by: ~/bin/backup-agent-history.sh init
