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
    # b2 CLI is intentionally NOT pinned here: setup-admin.sh runs it
    # ephemerally with `nix run --inputs-from`, so flake.lock pins it.
  ];

  home.file."bin/backup-agent-history.sh" = {
    source = ../scripts/backup-agent-history.sh;
    executable = true;
  };

  home.file."bin/agents-doctor" = {
    source = ../scripts/agents-doctor.sh;
    executable = true;
  };

  # Notices what the backup job cannot report itself: no run at all, an old
  # snapshot, or unreadable repository. Daytime, so the notification is seen.
  launchd.agents.backup-agent-history-freshness = {
    enable = true;
    config = {
      ProgramArguments = [
        "${lib.getExe pkgs.bash}"
        "${wrapperScript}"
        "check-fresh"
      ];
      StartCalendarInterval = map (hour: { Hour = hour; Minute = 0; }) [
        10
        15
        20
      ];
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
      ];
      # Before the cass nightly job (03:00). Overlap with any cass job is
      # handled by the wrapper taking cass's locks, not by this time.
      StartCalendarInterval = {
        Hour = 1;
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
