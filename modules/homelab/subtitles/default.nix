# Subtitle coverage as textfile gauges. Jellyfin is the only thing that knows
# which subtitle tracks a video really has, so its library DB is where coverage
# is counted; Bazarr's own "missing" list is only what it believes it fetched.
{
  flake.modules.nixos.subtitles = {
    config,
    lib,
    pkgs,
    ...
  }: let
    jellyfin = config.services.jellyfin;
    # Written by jellyfin-db-backup ahead of the 00:00 restic run. Read immutable,
    # so SQLite opens that file alone: no -wal/-shm beside the snapshot and
    # nothing locked while Jellyfin runs. How old the snapshot is belongs to
    # jellyfin-storage's dump timestamp, not to this scan's timestamp.
    snapshot = "/var/backup/jellyfin/jellyfin.db";
  in {
    config = lib.mkIf (config.fireproof.homelab.enable && jellyfin.enable) {
      systemd.services.subtitle-coverage = {
        description = "Write subtitle coverage gauges from Jellyfin's library snapshot";
        # Only stat() of the subtitle sidecars needs the pool.
        unitConfig.RequiresMountsFor = ["/mnt/data"];
        serviceConfig = {
          Type = "oneshot";
          ProtectSystem = "strict";
          ReadWritePaths = ["/var/lib/node-exporter-textfile"];
          PrivateTmp = true;
          ProtectHome = true;
          NoNewPrivileges = true;
          CapabilityBoundingSet = ["CAP_DAC_READ_SEARCH"];
          PrivateNetwork = true;
        };
        script = ''
          dir=/var/lib/node-exporter-textfile
          if ${lib.getExe pkgs.python3} ${./subtitles.py} ${snapshot} > "$dir/subtitles.prom.tmp"; then
            mv "$dir/subtitles.prom.tmp" "$dir/subtitles.prom"
          else
            # No readable snapshot: drop the series rather than serve old counts.
            rm -f "$dir/subtitles.prom.tmp" "$dir/subtitles.prom"
            exit 1
          fi
        '';
      };
      # Daily, hours after the 00:00 backup refreshed the snapshot: a subtitle
      # inventory does not need to follow Bazarr's retries in real time.
      systemd.timers.subtitle-coverage = {
        wantedBy = ["timers.target"];
        timerConfig = {
          OnCalendar = "*-*-* 04:00:00";
          Persistent = true;
        };
      };
    };
  };
}
