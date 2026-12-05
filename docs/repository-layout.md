# Repository layout

| File | Responsibility |
| --- | --- |
| `home.nix` | Module composition, username, home directory, Home Manager state version |
| `flake.nix` / `flake.lock` | Apple Silicon profile and locked Nixpkgs, Home Manager, Hermes inputs, plus a separate Nixpkgs commit used only for restic |
| `droplet/flake.nix` / `droplet/flake.lock` | Separately locked Linux profile inputs |
| `droplet/home.nix` | Linux CLI, Bash, Git, and editor profile for the Droplet's root/admin and codex accounts |
| `modules/packages.nix` | CLI packages, pinned search/xurl releases, `scan-secrets` |
| `modules/shell.nix` | Zsh/Bash, PATH, aliases, terminal tools, environment variables |
| `modules/git.nix` | Git identity, Delta, Kaleidoscope commands, GitHub CLI |
| `modules/editor.nix` | Neovim plugins, LSP, completion, formatting, linting |
| `modules/ai.nix` | OpenClaw activation, `skill-audit`, the `local-llm` command, and a copy of the Whisper definitions |
| `modules/whisper.nix` | Whisper model and `whisper-*` commands (currently duplicated in `ai.nix`) |
| `modules/mlx.nix` | The `mlx-codex` command |
| `modules/backup-agent-history.nix` | restic, the backup scripts and their launchd jobs |
| `scripts/backup-agent-history.sh` / `scripts/agents-doctor.sh` | Agent-history backup and its health check |
| `tests/` | Backup and local-model adapter tests |
| `config/local-llm/` / `scripts/local-llm` | Unpinned, explicitly executed Ollama/MLX setup and model roles |
| `Brewfile` | macOS Homebrew bundle; Linux-compatible CLI equivalents are mapped into `droplet/home.nix` |
| `bootstrap.sh` | Machine bootstrap and activation |
| `scripts/verify.sh` | Installed-environment smoke checks |

`nvim/default.nix` is a legacy stub. `vm/flake.nix` declares an `x86_64-linux` profile but imports the macOS-specific `home.nix`; it is not a ready-to-use Linux configuration.
