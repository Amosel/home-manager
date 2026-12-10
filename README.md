# macOS Home Manager Dev Environment

Workstation configuration for macOS on Apple Silicon (`aarch64-darwin`). The macOS profile is `amoselmaliah`, with home directory `/Users/amoselmaliah`. Development continues on `main`; the separate Ubuntu Droplet profile is retained for reference.

[home.nix](home.nix), [flake.nix](flake.nix), [flake.lock](flake.lock), and the imported modules are the source of truth. This repo manages global workstation tooling; project dependencies belong in project environments. Keep credentials outside the repo and Nix expressions.

## Everyday use

```bash
cd ~/.config/home-manager
home-manager switch --flake .#amoselmaliah   # apply changes (`hms` does the same)
./scripts/verify.sh                          # smoke checks
```

New machine, updating inputs, or a failed activation: [docs/setup.md](docs/setup.md).

## More

| Topic | Read |
| --- | --- |
| Which file does what | [docs/repository-layout.md](docs/repository-layout.md) |
| Installed tools, transcription, secret scans | [docs/tooling.md](docs/tooling.md) |
| Agent-history backup (daily, emails on failure) | [modules/agent-history/README.md](modules/agent-history/README.md) |
| Local models | [docs/local-llm/README.md](docs/local-llm/README.md) |
| Containers on Apple Silicon | [docs/containers.md](docs/containers.md) |
| Global Codex hooks | [docs/codex-hooks.md](docs/codex-hooks.md) |
| Retired Droplet profile | [docs/droplet.md](docs/droplet.md) |
