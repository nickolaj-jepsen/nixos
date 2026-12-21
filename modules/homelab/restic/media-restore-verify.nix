# A weekly restore of every database from the newest off-site snapshot. The Grafana alerts
# MediaRestoreFailed and MediaRestoreOverdue key on the unit and gauge names, which date from
# when it covered the media apps only.
{
  flake.modules.nixos.restic-media-restore-verify = {
    config,
    lib,
    pkgs,
    ...
  }: let
    backup = config.services.restic.backups.homelab;
    # Neither B2 credentials nor privileged filesystem access belong in the process
    # that parses a restored file. Pass just the file on stdin to a fresh UID.
    sandbox = pkgs.writeShellScript "restore-sandbox" ''
      exec systemd-run --wait --pipe --quiet --collect \
        -p DynamicUser=yes -p PrivateTmp=yes -p ProtectSystem=strict -p ProtectHome=yes \
        -p NoNewPrivileges=yes -p PrivateDevices=yes -p PrivateNetwork=yes \
        -p RestrictAddressFamilies=AF_UNIX -p RuntimeMaxSec=1h \
        -p Nice=10 -p IOSchedulingClass=idle -p MemoryMax=4G \
        ${pkgs.coreutils}/bin/env -i "$@"
    '';
    sqliteCheck = "${lib.getExe pkgs.python3} -I ${./media-restore-verify.py}";

    # Traces and the binary cache's index: 95% of the dump, and both refill by themselves.
    skipped = ["phoenix" "atticd"];
    checks = import ./_restore-checks.nix {
      inherit lib pkgs skipped;
      postgresql = config.services.postgresql.finalPackage;
      preload = config.services.postgresql.settings.shared_preload_libraries;
      databases = lib.subtractLists skipped config.services.postgresql.ensureDatabases;
      mariadb = config.services.mysql.package;
      kanidm = config.services.kanidm.package;
      kanidmSettings = config.services.kanidm.server.settings;
    };
    postgresDump = "${config.services.postgresqlBackup.location}/all.sql.gz";
    mysqlDumps = config.services.mysqlBackup.location;
    kanidmBackups = config.services.kanidm.server.settings.online_backup.path;
    vaultwarden = config.services.vaultwarden.backupDir;
  in {
    config = lib.mkIf config.fireproof.homelab.enable {
      systemd.services.media-restore-verify = {
        description = "Test recovery of the databases from the latest homelab Restic snapshot";
        wants = ["network-online.target"];
        after = ["network-online.target"];
        path = [pkgs.systemd backup.package];
        serviceConfig = {
          Type = "oneshot";
          TimeoutStartSec = "2h";
          StateDirectory = "restic-media-verify";
          StateDirectoryMode = "0700";
          CacheDirectory = "restic-media-verify";
          EnvironmentFile = backup.environmentFile;
          Environment = [
            "RESTIC_REPOSITORY=${backup.repository}"
            "RESTIC_PASSWORD_FILE=${backup.passwordFile}"
            "RESTIC_CACHE_DIR=/var/cache/restic-media-verify"
          ];
          ReadWritePaths = ["/var/lib/node-exporter-textfile"];
          Nice = 10;
          IOSchedulingClass = "idle";
          ProtectSystem = "strict";
          ProtectHome = true;
          PrivateDevices = true;
          NoNewPrivileges = true;
        };
        script = ''
          set -o pipefail
          scratch=$STATE_DIRECTORY/restore
          rm -rf "$scratch"
          restic --retry-lock 45m restore latest --host ${config.networking.hostName} \
            --target "$scratch" --include /var/backup/jellyfin --include /var/backup/arr \
            --include ${vaultwarden}/db.sqlite3 --include ${mysqlDumps} --include ${kanidmBackups}
          cd "$scratch"

          # Go on after a failure, so one broken dump doesn't hide another.
          failed=0
          fail() {
            echo "$1 failed its restore check" >&2
            failed=1
          }
          # SQLite's errors can quote the data, and the journal goes to Loki.
          sqlite() {
            [[ -s $1 ]] && ${sandbox} ${sqliteCheck} "$1" < "$1" >/dev/null 2>&1 || fail "$1"
          }

          sqlite var/backup/jellyfin/jellyfin.db
          ${lib.optionalString config.fireproof.homelab.jellyfinPlugins.enable ''
            sqlite var/backup/jellyfin/playback_reporting.db
            sqlite var/backup/jellyfin/introskipper/introskipper-v2.db
          ''}
          for app in radarr sonarr lidarr bazarr prowlarr sabnzbd; do
            sqlite "var/backup/arr/$app.sql"
          done
          sqlite .${vaultwarden}/db.sqlite3

          for db in ${lib.escapeShellArgs config.services.mysqlBackup.databases}; do
            ${sandbox} ${lib.getExe checks.mariadb} "$db" < ".${mysqlDumps}/$db.gz" || fail "mariadb $db"
          done

          # Kanidm writes these on its own schedule, and nothing else notices when it stops.
          newest=$(find .${kanidmBackups} -name 'backup-*.json.gz' -mtime -3 | sort | tail -n1)
          if [[ -n $newest ]]; then
            ${sandbox} ${lib.getExe checks.kanidm} < "$newest" || fail kanidm
          else
            fail "kanidm (no backup from the last 3 days)"
          fi

          # Streamed: the dump is too large to put on the SSD every week.
          restic --retry-lock 45m dump latest --host ${config.networking.hostName} ${postgresDump} |
            ${sandbox} ${lib.getExe checks.postgres} || fail postgres

          [ "$failed" -eq 0 ]
          out=/var/lib/node-exporter-textfile/media-restore.prom
          printf 'homelab_media_restore_last_success_timestamp_seconds %s\n' "$(date +%s)" > "$out.tmp"
          mv "$out.tmp" "$out"
        '';
        # Also run on timeout, and never keep credentials from the dumps here.
        postStop = ''rm -rf "$STATE_DIRECTORY/restore"'';
      };
      systemd.timers.media-restore-verify = {
        wantedBy = ["timers.target"];
        timerConfig = {
          OnCalendar = "Sun 10:00";
          RandomizedDelaySec = "30min";
          Persistent = true;
        };
      };
    };
  };
}
