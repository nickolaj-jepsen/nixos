{
  flake.modules.nixos.restic-media-restore-verify = {
    config,
    lib,
    pkgs,
    ...
  }: let
    backup = config.services.restic.backups.homelab;
    check = pkgs.writeShellScript "verify-media-dump" ''
      # Neither B2 credentials nor privileged filesystem access belong in the
      # SQLite process. Pass just one restored file on stdin to a fresh UID.
      exec systemd-run --wait --pipe --quiet --collect \
        -p DynamicUser=yes -p PrivateTmp=yes -p ProtectSystem=strict -p ProtectHome=yes \
        -p NoNewPrivileges=yes -p PrivateDevices=yes -p PrivateNetwork=yes \
        -p RestrictAddressFamilies=AF_UNIX -p RuntimeMaxSec=10min \
        ${pkgs.coreutils}/bin/env -i ${lib.getExe pkgs.python3} -I ${./media-restore-verify.py} "$1"
    '';
  in {
    config = lib.mkIf config.fireproof.homelab.enable {
      systemd.services.media-restore-verify = {
        description = "Test recovery of media databases from the latest homelab Restic snapshot";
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
          scratch=$STATE_DIRECTORY/restore
          rm -rf "$scratch"
          restic --retry-lock 45m restore latest --host ${config.networking.hostName} \
            --target "$scratch" --include /var/backup/jellyfin --include /var/backup/arr
          cd "$scratch/var/backup"
          verify() {
            if [[ ! -s $1 ]] || ! ${check} "$1" < "$1" >/dev/null 2>&1; then
              echo "$1 failed its restore check" >&2
              exit 1
            fi
          }
          verify jellyfin/jellyfin.db
          ${lib.optionalString config.fireproof.homelab.jellyfinPlugins.enable ''
            verify jellyfin/playback_reporting.db
            verify jellyfin/introskipper/introskipper-v2.db
          ''}
          for app in radarr sonarr lidarr bazarr prowlarr sabnzbd seerr; do
            verify "arr/$app.sql"
          done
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
