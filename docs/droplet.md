# Droplet profile (retired)

Droplet development ended on 2026-10-11. Its profile remains a separate flake and deliberately avoids importing macOS-specific modules. The application command below is retained for reference and applies only to the Droplet:

```bash
home-manager switch -b hm-backup --flake ~/.config/home-manager/droplet#codex@codex-vast-flint-fae5
```

The profiles target `codex` at `/home/codex` and `root` at `/root`; account creation and sudo privileges are managed separately. The `hm-backup` suffix preserves existing dotfiles that collide with managed files, provided the backup destination does not already exist.

The Droplet profile converts Brewfile CLI tools to Nix packages where available; `mactex-no-gui` maps to `texliveSmall`. Homebrew taps and GUI apps remain macOS-only. Other exclusions: `cocoapods` and `cargo-lipo` are Darwin-specific; `ruby-build`, `container-use`, `diskdiet-mcp`, and several Cargo entries have no package in the locked Nixpkgs (`beaker`, `cargo-run-script`, `cbindgen`, `cosmwasm-check`, `genson-rs`, `imessage-exporter`, `ralph-cli`, `uniffi_bindgen`). Cargo supplies `cargo tree` directly. PostgreSQL is installed as software only; Home Manager does not enable its system service. `1password-cli`, `ngrok`, and `trunk-io` are the only allowed unfree packages.
