#!/bin/bash
# Tests scripts/apply.sh in a throwaway repository with a fake nix. Nothing is
# built or switched on this machine.
set -euo pipefail

SRC="$(cd "$(dirname "$0")/.." && pwd)/scripts/apply.sh"
T="$(mktemp -d "${TMPDIR:-/tmp}/apply-test-XXXXXXXX")"
trap 'rm -rf "$T"' EXIT
T="$(cd "$T" && pwd -P)"
H="$T/home"
REPO="$T/repo"
PROFILE="$H/.local/state/nix/profiles/home-manager"
mkdir -p "$T/bin" "$REPO/scripts" "$REPO/tests" "$(dirname "$PROFILE")"

script() { # path, body
    printf '#!/bin/bash\n%s\n' "$2" > "$1"
    chmod +x "$1"
}
generation() { # name, activate body
    mkdir -p "$T/$1/home-files" "$T/$1/LaunchAgents"
    ln -s "/nix/store/$1-file" "$T/$1/home-files/managed"
    script "$T/$1/activate" "$2"
}
generation old 'exit 0'
generation good "touch '$T/activated'; ln -sfn '$T/good' '$PROFILE'"
generation broken 'exit 1'
generation silent "touch '$T/activated'"   # succeeds but changes nothing

script "$T/bin/nix" 'case "$1" in
    build) [ ! -e "'"$T"'/build-fails" ] || exit 1; cat "'"$T"'/next" ;;
    store) echo "pkg: 1 -> 2" ;;
esac'
script "$REPO/tests/test_fake.sh" '[ ! -e "'"$T"'/tests-fail" ]'

# The only change to the script under test: where the answer is read from.
grep -qx 'TTY=/dev/tty' "$SRC" || { echo "test: TTY= line not found" >&2; exit 2; }
sed "s|^TTY=/dev/tty\$|TTY=$T/answer|" "$SRC" > "$REPO/scripts/apply.sh"
chmod +x "$REPO/scripts/apply.sh"
git -C "$REPO" init -q
git -C "$REPO" add .

FAILED=0
reset() { # generation to build, answer
    rm -f "$T/activated" "$T/tests-fail" "$T/build-fails"
    ln -sfn "$T/old" "$PROFILE"
    echo "$T/$1" > "$T/next"
    printf '%s\n' "$2" > "$T/answer"
}
run() { # expected exit status
    local rc=0
    env HOME="$H" PATH="$T/bin:$PATH" "$REPO/scripts/apply.sh" < /dev/null > "$T/out" 2>&1 || rc=$?
    [ "$rc" = "$1" ]
}
check() { # description, command...
    local what="$1"; shift
    if "$@"; then echo "ok    $what"; else echo "FAIL  $what"; sed 's/^/        /' "$T/out" | tail -8; FAILED=1; fi
}
said() { grep -q -- "$1" "$T/out"; }
not_activated() { [ ! -e "$T/activated" ]; }

reset good yes
check "yes applies the build" run 0
check "and verifies it" said "applied and verified"
check "after showing the package changes" said "pkg: 1 -> 2"

reset good y
check "anything but yes does not apply" run 3
check "nothing was activated" not_activated

reset good yes; rm "$T/answer"
check "no terminal means no approval" run 1
check "nothing was activated" not_activated

reset good yes; touch "$T/tests-fail"
check "a failing test stops it" run 1
check "at the test step" said "stopped at test"
check "nothing was activated" not_activated

reset good yes; touch "$T/build-fails"
check "a failing build stops it" run 1
check "at the build step" said "stopped at build"

reset good yes; touch "$REPO/scripts/new-file"
check "an untracked file stops it" run 1
check "and names it" said "scripts/new-file"
rm "$REPO/scripts/new-file"

reset old yes
check "an already active build needs nothing" run 0
check "and says so" said "nothing to apply"

reset broken yes
check "a failing activation is reported" run 1
check "at the switch step" said "stopped at switch"

reset silent yes
check "an activation that changes nothing is not success" run 1
check "caught by verification" said "stopped at verify"

[ "$FAILED" = 0 ] && echo "all tests passed" || { echo "tests FAILED"; exit 1; }
