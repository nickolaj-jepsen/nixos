# Gauges no exporter has: what each service uses, what fills the system disk, how old the
# dumps are and which commit runs. The Homelab dashboards in Grafana read them.
{self, ...}: {
  flake.modules.nixos.host-gauges = {
    config,
    lib,
    pkgs,
    ...
  }: let
    textfileDir = "/var/lib/node-exporter-textfile";
    revision = self.rev or self.dirtyRev or "unknown";

    dumps = pkgs.writeText "dumps.json" (builtins.toJSON {
      postgres = "${config.services.postgresqlBackup.location}/all.sql.gz";
      mariadb = "${config.services.mysqlBackup.location}/grimmory.gz";
      vaultwarden = "${config.services.vaultwarden.backupDir}/db.sqlite3";
      # Kanidm dates the file name and keeps seven; the newest one counts.
      kanidm = "${config.services.kanidm.server.settings.online_backup.path}/backup-*.json.gz";
    });

    # Everything on / above about 1 GB. du counts before btrfs compression, so the sum can pass
    # what df says. Docker's image layers are subvolumes, which -x skips.
    diskParts = {
      nix-store = ["/nix/store"];
      nix-cache = ["/var/lib/private/atticd"];
      home = ["/home"];
      nextcloud = ["/var/lib/nextcloud"];
      photos = [config.services.immich.mediaLocation];
      postgres = ["/var/lib/postgresql"];
      dumps = ["/var/backup"];
      jellyfin = [config.services.jellyfin.dataDir];
      plex = ["/var/lib/plex"];
      romm = ["/var/lib/romm"];
      containers = ["/var/lib/containers" "/var/lib/docker"];
      logs = ["/var/log"];
      caches = ["/var/cache"];
    };

    hardening = {
      ProtectSystem = "strict";
      ReadWritePaths = [textfileDir];
      PrivateTmp = true;
      PrivateNetwork = true;
      NoNewPrivileges = true;
      CapabilityBoundingSet = ["CAP_DAC_READ_SEARCH"];
    };
  in {
    config = lib.mkIf config.fireproof.homelab.enable {
      environment.etc."homelab-revision".text =
        builtins.substring 0 8 revision + lib.optionalString (lib.hasSuffix "-dirty" revision) "-dirty";

      systemd.services.host-gauges = {
        description = "Write service, dump and deploy gauges for node_exporter";
        wantedBy = ["multi-user.target"];
        serviceConfig =
          hardening
          // {
            ExecStart = "${lib.getExe pkgs.python3} ${./host-gauges.py} ${dumps}";
            Restart = "always";
            RestartSec = "30s";
            ProtectHome = true;
          };
      };

      systemd.services.disk-parts = {
        description = "Measure what fills the system disk";
        path = [pkgs.coreutils];
        serviceConfig =
          hardening
          // {
            Type = "oneshot";
            ProtectHome = "read-only";
            Nice = 19;
            IOSchedulingClass = "idle";
          };
        # du exits 1 when a file vanishes while it reads, which is normal on a live system.
        script = ''
          out=${textfileDir}/disk-parts.prom
          part() {
            local name=$1 size
            shift
            size=$({ du -sxcB1 -- "$@" 2>/dev/null || true; } | tail -n1 | cut -f1)
            if [[ -n $size ]]; then printf 'homelab_disk_part_bytes{part="%s"} %s\n' "$name" "$size"; fi
          }
          {
            ${lib.concatStringsSep "\n  " (lib.mapAttrsToList (name: paths: "part ${name} ${lib.escapeShellArgs paths}") diskParts)}
          } >"$out.tmp"
          mv "$out.tmp" "$out"
        '';
      };
      systemd.timers.disk-parts = {
        wantedBy = ["timers.target"];
        timerConfig = {
          OnBootSec = "10min";
          OnCalendar = "00/3:40";
        };
      };

      # systemd opens the file as root before it drops to postgres, which cannot write there.
      systemd.services.newest-photo = {
        description = "Write the date of the newest Immich photo for node_exporter";
        after = ["postgresql.service"];
        serviceConfig = {
          Type = "oneshot";
          User = "postgres";
          StandardOutput = "truncate:${textfileDir}/newest-photo.prom";
          ExecStart = lib.escapeShellArgs [
            "${config.services.postgresql.package}/bin/psql"
            "-XAtd"
            config.services.immich.database.name
            "-f"
            (pkgs.writeText "newest-photo.sql" ''
              select 'homelab_newest_photo_timestamp_seconds ' || extract(epoch from max("fileCreatedAt"))::bigint
              from asset where "deletedAt" is null and "fileCreatedAt" < now()
            '')
          ];
        };
      };
      systemd.timers.newest-photo = {
        wantedBy = ["timers.target"];
        timerConfig = {
          OnBootSec = "5min";
          OnCalendar = "00/6:20";
        };
      };
    };
  };
}
