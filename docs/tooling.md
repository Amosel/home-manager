# Included tooling

- **Shell:** Zsh completion, autosuggestions and syntax highlighting; Bash; Starship, fzf, zoxide, direnv/nix-direnv, Atuin, tmux, `lla`, and `eza`. Atuin automatic sync and update checks are disabled. Tmux prefix: `Ctrl-a`.
- **Development:** Git, `gh`, `glab`, `uv`, `pipx`, Node.js/fnm, Docker CLI, Kubernetes tools, Ansible, language servers, formatters, and linters. Installing a CLI does not provision its daemon, cluster, or credentials.
- **Editor:** Neovim with Nix-managed plugins, Treesitter, Telescope, Neo-tree, Gitsigns, completion, LSP, format-on-save, and linting. Active configuration: `modules/editor.nix`.
- **Media/documents:** FFmpeg, yt-dlp, whisper.cpp, Poppler, OCRmyPDF, Pandoc, Tika (`tika-app`), and ExifTool.
- **Security:** Trivy, Gitleaks, SOPS, ShellCheck, Hadolint, Statix, and Deadnix.
- **Agents/search:** Hermes, `search`, `xurl`, and helpers described below. Authentication remains separate.

Useful shell shortcuts: `hms` applies this profile; `v` launches Neovim. Bare `ls` uses `lla`; `ls` with arguments uses `/bin/ls`. `lraw` always uses `/bin/ls`.

## Transcription and secret scans

The hash-pinned Whisper `large-v3-turbo` model is linked at `~/.local/share/whisper-models/ggml-large-v3-turbo.bin`.

```bash
# Normalize media and write .txt, .srt, and .vtt outputs
whisper-transcribe recording.m4a output/recording

# Force CPU execution when Metal is unavailable
WHISPER_NO_GPU=1 whisper-transcribe recording.m4a output/recording

# Scan with redacted Gitleaks output
scan-secrets             # working tree, excluding Git history
scan-secrets --history   # Git history
scan-secrets --env       # current environment through stdin
scan-secrets --all       # sequential scans; stops on first failure
```

Lower-level helpers: `whisper-convert <input> <output.wav>`, `whisper-fast <16kHz.wav>`, and `whisper-evidence <16kHz.wav> <output_stem>`.
