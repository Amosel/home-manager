#!/bin/bash
# Apply this repo to the machine: test, build, show the changes, ask, switch to
# exactly the build that was shown, and confirm it is the one now active.
# Does not commit or push.
#
# Usage: scripts/apply.sh
# Exit:  0 applied, or nothing to apply; 1 a step failed; 3 you did not say yes.
#
# The answer is read from the terminal, not from standard input, so a pipe or a
# script without a terminal cannot approve by accident. This is a guard against
# mistakes, not a security boundary: anything running as you can switch directly.
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
PROFILE="$HOME/.local/state/nix/profiles/home-manager"
ATTR="homeConfigurations.amoselmaliah.activationPackage"
TTY=/dev/tty

STEP=start
say()  { printf 'apply: %s\n' "$*"; }
step() { STEP="$1"; printf '\napply: == %s ==\n' "$STEP"; }
die()  { printf 'apply: stopped at %s: %s\n' "$STEP" "$*" >&2; exit 1; }

links() { # generation: every managed home file and what it points to
    local dir
    dir="$(cd "$1/home-files" 2>/dev/null && pwd -P)" || return 0
    # shellcheck disable=SC2016
    (cd "$dir" && find . -type l -exec sh -c \
        'for f; do printf "%s %s\n" "$f" "$(readlink "$f")"; done' _ {} + | sort)
}

cd "$REPO"

step test
for t in tests/test_*.sh modules/*/test.sh; do
    [ -e "$t" ] || continue
    say "$t"
    "$t" || die "$t failed"
done

step build
# Flakes ignore untracked files, so a new module would silently be left out.
untracked="$(git ls-files --others --exclude-standard -- '*.nix' modules scripts config)" || die "git failed"
[ -z "$untracked" ] || die "untracked files would not be part of the build (git add them): $untracked"
new="$(nix build --no-link --print-out-paths ".#$ATTR")" || die "nix build failed"
[ -x "$new/activate" ] || die "the build has no activate script: $new"

step changes
old="$(cd "$PROFILE" 2>/dev/null && pwd -P)" || die "no active generation at $PROFILE"
if [ "$old" = "$(cd "$new" && pwd -P)" ]; then
    say "nothing to apply: this build is already active"
    exit 0
fi
say "packages:"
nix store diff-closures "$old" "$new" || die "could not compare the generations"
say "home files (< active, > new):"
diff <(links "$old") <(links "$new") || true
say "launch agents (< active, > new):"
diff -r "$old/LaunchAgents" "$new/LaunchAgents" 2>/dev/null || true
say "reviewed build: $new"

step approval
{ exec 3<"$TTY"; } 2>/dev/null || die "no terminal to ask on; run this yourself"
printf 'apply: type yes to switch: '
answer=""
IFS= read -r answer <&3 || true
exec 3<&-
if [ "$answer" != yes ]; then
    printf '\napply: not applied\n'
    exit 3
fi

step switch
"$new/activate" || die "activation failed; the previous generation is $old"

step verify
active="$(cd "$PROFILE" && pwd -P)"
[ "$active" = "$(cd "$new" && pwd -P)" ] ||
    die "the active generation is not the reviewed build (active: $active)"
say "applied and verified: $active"
