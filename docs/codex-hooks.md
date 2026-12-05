# Global Codex hooks

Definitions: [`config/codex-hooks.toml`](../config/codex-hooks.toml). Deployment authority:
`~/dev/scripts/skills/skill-manager/scripts/skill_manager.py hooks`.
Run `hooks plan`, `hooks apply --execute`, then `hooks validate`. Home Manager
provides workstation tooling; it does not write runtime `~/.codex/hooks.json`.
The manifest declares Python and Atuin by executable name;
no new package or Home Manager activation is required. See skill-manager's
`references/hooks.md` for schema, rollback, ownership and trust review.


The hook manifest is now TOML v2. Its sibling `config/hook-assets/` contains
hash-pinned deployment snapshots. It has no absolute workstation source paths;
tools resolve from PATH at apply time. Journal state defaults to
`~/.local/state/work-journal/.data/`. Old JSON manifest retired after migration.
