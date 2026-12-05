# Apple Container and Socktainer

On Apple Silicon macOS 26+, the final two `Brewfile` entries install Apple's
`container` runtime and `socktainer`, its Docker API adapter. The existing
`bootstrap.sh` installs them through `brew bundle`; `home-manager switch` does
not run the Brewfile. To install only this pair:

```bash
brew install container socktainer
```

Keep their versions compatible: the reviewed installation uses Container 1.5.0
and Socktainer 1.5.3. These Homebrew versions are not pinned by `flake.lock`.
See the [Socktainer installation requirements](https://github.com/socktainer/socktainer#requirements-).

The Docker CLI is Nix-managed. Compose is separate: check `docker compose
version`. This machine currently uses Docker Desktop's Compose plugin. On a
fresh host, `brew install docker-compose` supplies the plugin; merge
`/opt/homebrew/lib/docker/cli-plugins` into `cliPluginsExtraDirs` in
`~/.docker/config.json`, preserving existing settings.

Start the adapter as your normal user in a separate terminal and leave it running:

```bash
socktainer --volume-sync=fsync
# In another terminal:
docker --context socktainer info
docker --context socktainer compose version
```

Socktainer starts Apple Container when needed and registers its Docker context.
Use `--context socktainer` explicitly. The `fsync` mode honors database flushes
for named volumes. Homebrew's Socktainer service uses a different home/socket;
it does not reuse this user's storage automatically. No service is enabled by
these Brewfile entries. Project Compose files, volume names, and lifecycle
commands remain project-local; Personal Search documents them in
`~/dev/projects/personal-search/docs/local-runtime.md`.
