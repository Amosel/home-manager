# Setup, updates and reproducibility

## New machine

This configuration contains personal paths and Git identity. For another user, first adapt `home.nix`, the profile in `flake.nix`, and hard-coded paths/identity in the modules. PATH entries for Android Studio, Flutter, Daml, and other SDKs do not install those SDKs. Git's configured `ksdiff` tool requires a separate Kaleidoscope installation.

Install Xcode Command Line Tools and Nix first. Finish the macOS installer prompt before continuing:

```bash
xcode-select --install
curl -L https://nixos.org/nix/install | sh
. /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh
```

Enable `nix-command flakes` in `~/.config/nix/nix.conf` (merge with existing settings):

```ini
experimental-features = nix-command flakes
```

Clone this repo into `~/.config/home-manager`, then build and activate using the committed lock file:

```bash
cd ~/.config/home-manager
nix build .#homeConfigurations.amoselmaliah.activationPackage
./result/activate
```

Start a fresh shell, then run:

```bash
~/.config/home-manager/scripts/verify.sh
```

For the broader bootstrap, run `./bootstrap.sh` from an existing checkout. It installs missing Xcode tools, Nix, and Homebrew; enables flakes; runs `brew bundle --no-lock`; activates Home Manager; and attempts verification. `DOTFILES_REPO_URL` optionally supplies a clone URL and triggers `git pull` when the target checkout already exists. Review these side effects before running it.

## Apply and update

Apply configuration changes without updating dependencies:

```bash
cd ~/.config/home-manager
nix build .#homeConfigurations.amoselmaliah.activationPackage
home-manager switch --flake .#amoselmaliah
./scripts/verify.sh
```

To update flake inputs, run `nix flake update`, review `git diff -- flake.lock`, then build and apply as above. This updates the inputs that follow a branch. It does not move the restic input, which is pinned to a commit in `flake.nix`, or update separately versioned release derivations or Homebrew packages.

If activation reports an existing-file conflict, inspect that file first. `home-manager switch -b hm-backup --flake .#amoselmaliah` can preserve conflicting files under a backup suffix. Sourcing `.zshrc` alone does not apply Nix changes.

`home-manager switch --rollback` returns to the previous generation.

`./scripts/verify.sh` checks command availability, repository paths, and headless Neovim startup. Optional tools produce warnings; required failures produce a nonzero exit. It does not verify service health, authentication, transcription accuracy, or every installed tool.

Install Codex independently using its [official installer](https://chatgpt.com/codex/install.sh):

```bash
curl -fsSL https://chatgpt.com/codex/install.sh | sh
```

The `chatgpt-export-workspaces` wrapper is added only when its external script exists at evaluation time.

`scripts/apply.sh` does the same with a pause: it runs `tests/test_*.sh`, builds,
shows what would change, waits for you to type `yes` at the terminal, activates
that exact build and confirms it is the active one. It does not commit or push.

Status, 2026-12-05: its `yes` prompt and switch step have only been tested with a
fake `nix`, never on a real change. Nothing needs doing now; treat its first
real use as the test, and remove this note once it has worked.

## Activation and reproducibility boundaries

- OpenClaw activation merges workspace and gateway settings into `~/.openclaw/openclaw.json`. Managed values win; other existing keys survive. Gateway configuration uses loopback port 18789. This does not install or start the OpenClaw gateway.
- Activation installs an **unpinned** `clawhub` npm package into `~/.npm-global` when its executable is missing. This requires network access and falls outside `flake.lock`.
- `bootstrap.sh` uses live Nix/Homebrew installers, including Homebrew's GitHub `HEAD` script, and an unlocked Home Manager runner. The manual build above uses the repo's locked Home Manager input.
- `Brewfile` versions are not pinned and overlap some Nix tools. Homebrew bundle changes are separate from `home-manager switch`.
- The optional export script and independently installed SDKs are not reproduced by the Nix lock file.
