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

  # Weekly health check, so nobody has to remember one. Silent when healthy.
  launchd.agents.agents-doctor = {
    enable = true;
    config = {
      ProgramArguments = [
        "${lib.getExe pkgs.bash}"
        "${homeDir}/bin/agents-doctor"
        "--no-canary"
        "--alert"
      ];
      StartCalendarInterval = {
        Weekday = 0; # Sunday
        Hour = 12;
        Minute = 0;
      };
      StandardOutPath = logFile;
      StandardErrorPath = logFile;
    };
  };

  # Monthly restore test of the latest snapshot. Downloads the whole backup.
  # Silent when it passes.
  launchd.agents.backup-agent-history-verify = {
    enable = true;
    config = {
      ProgramArguments = [
        "${lib.getExe pkgs.bash}"
        "${wrapperScript}"
        "verify"
        "--alert"
      ];
      StartCalendarInterval = {
        Day = 1;
        Hour = 13;
        Minute = 0;
      };
      StandardOutPath = logFile;
      StandardErrorPath = logFile;
    };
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
      # Hourly, so that it runs while the Mac is in use; the wrapper does
      # nothing until the last backup is 20 hours old. Overlap with any cass
      # job is handled by the wrapper taking cass's locks, not by timing.
      StartCalendarInterval = {
        Minute = 30;
      };
      StandardOutPath = logFile;
      StandardErrorPath = logFile;
      EnvironmentVariables = {
        PATH = "${homeDir}/.nix-profile/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin";
      };
    };
  };
}
