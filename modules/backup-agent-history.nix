{
  config,
  lib,
  pkgs,
  nixpkgs-restic,
  ...
}:

let
  homeDir = config.home.homeDirectory;
  wrapperScript = "${homeDir}/bin/backup-agent-history.sh";
  logFile = "${homeDir}/Library/Logs/backup-agent-history.log";

in
{
  home.packages = with pkgs; [
    # 0.20.0 from its own pinned input; see flake.nix.
    nixpkgs-restic.legacyPackages.${pkgs.stdenv.hostPlatform.system}.restic
    sqlite # provides the sqlite3 binary the wrapper relies on
    # `agents-doctor` on PATH; it must run from ~/bin, next to the wrapper.
    (writeShellScriptBin "agents-doctor" ''exec "$HOME/bin/agents-doctor" "$@"'')
    # b2 CLI is intentionally not installed: admin tasks run it ephemerally
    # (see docs/agent-history-backup.md).
  ];

  home.file."bin/backup-agent-history.sh" = {
    source = ../scripts/backup-agent-history.sh;
    executable = true;
  };

  home.file."bin/agents-doctor" = {
    source = ../scripts/agents-doctor.sh;
    executable = true;
  };

  home.activation.backupAgentHistoryLogs = ''
    mkdir -p "${homeDir}/Library/Logs"
  '';

  launchd.agents.backup-agent-history = {
    enable = true;
    config = {
      ProgramArguments = [
        "${lib.getExe pkgs.bash}"
        "${wrapperScript}"
        "scheduled"
      ];
      # Hourly, so that it runs while the Mac is in use; the wrapper decides
      # when a backup, health check or restore test is due. Overlap with any
      # cass job is handled by the wrapper taking cass's locks, not by timing.
      StartCalendarInterval = {
        Minute = 0;
      };
      StandardOutPath = logFile;
      StandardErrorPath = logFile;
      EnvironmentVariables = {
        PATH = "${homeDir}/.nix-profile/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin";
      };
    };
  };
}
