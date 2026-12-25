# The `metrics` database: totals from Phoenix, atticd, the media apps' dumps and the desktop's Claude
# Code transcripts, for Grafana to query. Why each number is loaded the way it is stands in its .sql file.
# Grafana reaches it through modules/homelab/grafana-pdc; the desktop half is ./claude-usage.nix.
{fpLib, ...}: {
  flake.modules.nixos.facts = {
    config,
    lib,
    pkgs,
    ...
  }: let
    cfg = config.fireproof.homelab;
    user = "metrics";
    sql = lib.fileset.toSource {
      root = ./.;
      fileset = lib.fileset.fileFilter (file: file.hasExt "sql") ./.;
    };
    postgresql = config.services.postgresql.finalPackage;

    facts-load = pkgs.writeShellApplication {
      name = "facts-load";
      runtimeInputs = [postgresql pkgs.coreutils pkgs.gnused pkgs.sqlite];
      runtimeEnv.FACTS_SQL = sql;
      text = builtins.readFile ./load.sh;
    };

    # What the loader's user cannot read. Only the tables the queries read: the rest of these dumps
    # holds the apps' API keys.
    copyDumps = pkgs.writeShellScript "facts-copy-dumps" ''
      set -eu
      PATH=${lib.makeBinPath [pkgs.coreutils pkgs.gnugrep]}
      umask 077
      cd "$RUNTIME_DIRECTORY"
      for app in sonarr radarr; do
        LC_ALL=C grep -aE '^(CREATE TABLE IF NOT EXISTS|INSERT INTO) "?(History|QualityDefinitions|EpisodeFiles|MovieFiles)"?[ (]' \
          "/var/backup/arr/$app.sql" >"$app.sql"
      done
      cp /var/backup/jellyfin/jellyfin.db jellyfin.db
      # In no database, and some folders in the bins are closed to others as well.
      {
        echo day,app,bytes
        for app in sonarr radarr; do
          size=$(du -sb "/mnt/data/.recycle/$app")
          echo "$(date +%F),$app,''${size%%[[:space:]]*}"
        done
      } >recycle.csv
      chown ${user}:${user} sonarr.sql radarr.sql jellyfin.db recycle.csv
    '';

    sandbox = {
      Type = "oneshot";
      UMask = "0077";
      Nice = 10;
      IOSchedulingClass = "idle";
      ProtectSystem = "strict";
      ProtectHome = true;
      PrivateTmp = true;
      PrivateDevices = true;
      PrivateNetwork = true;
      NoNewPrivileges = true;
      ProtectKernelTunables = true;
      ProtectKernelModules = true;
      ProtectControlGroups = true;
      LockPersonality = true;
      RestrictAddressFamilies = ["AF_UNIX"];
    };

    loader = what: args: extra:
      lib.recursiveUpdate {
        description = "Load ${what} into the metrics database";
        requires = ["facts-setup.service"];
        after = ["facts-setup.service"];
        serviceConfig =
          sandbox
          // {
            User = user;
            ExecStart = "${lib.getExe facts-load} ${args}";
            # The dumps in the runtime directory count: it is a tmpfs.
            MemoryMax = "2G";
            TimeoutStartSec = "15min";
          };
      }
      extra;

    timer = calendar: {
      wantedBy = ["timers.target"];
      timerConfig = {
        OnCalendar = calendar;
        Persistent = true;
        # Also right after a switch, so a new table is not empty until tonight. The weekly restore
        # test fails on a database without a filled table.
        OnActiveSec = "2min";
      };
    };
  in {
    config = lib.mkIf cfg.enable {
      age.secrets.grafana-reader-password = {
        file = ./grafana-reader-password.age;
        description = "Password of the Postgres role grafana_reader; Grafana Cloud's `metrics` data source holds a copy";
        issuer = "in-house";
        # The copy in Grafana is typed in by hand.
        roll = "manual";
        generate = "{password}\n";
        owner = "postgres";
        restartServices = ["facts-setup"];
      };

      users.users.${user} = {
        isSystemUser = true;
        group = user;
      };
      users.groups.${user} = {};

      services.postgresql = lib.mkMerge [
        (fpLib.mkPostgresDB {
          name = user;
          login = true;
          # Nothing else here talks TCP to Postgres, and the tunnel's end must reach one database as one role.
          authentication = lib.mkBefore ''
            host ${user} grafana_reader 127.0.0.1/32 scram-sha-256
            host all all all reject
          '';
        })
        {ensureUsers = [{name = "grafana_reader";}];}
      ];

      # On the PATH for a load by hand, and for the desktop, which pipes its totals in over ssh.
      environment.systemPackages = [facts-load];

      systemd.services = {
        # Before every load rather than once: Phoenix and atticd make their tables on their own first start.
        facts-setup = {
          description = "Tables, views and grants of the metrics database";
          requires = ["postgresql.target"];
          after = ["postgresql.target"];
          path = [postgresql];
          environment.READER_PASSWORD_FILE = config.age.secrets.grafana-reader-password.path;
          serviceConfig = sandbox // {User = "postgres";};
          script = ''
            sql() { psql -XAtq -v ON_ERROR_STOP=1 -v VERBOSITY=sqlstate "$@"; }
            sql -d ${user} -v version=${builtins.hashFile "sha256" ./views.sql} -f ${sql}/setup.sql
            sql -d atticd -f ${sql}/grants-atticd.sql
            ${lib.optionalString cfg.phoenix.enable "sql -d phoenix -f ${sql}/grants-phoenix.sql"}
          '';
        };

        facts-phoenix = lib.mkIf cfg.phoenix.enable (loader "agent usage from Phoenix" "phoenix" {});
        facts-cache = loader "the binary cache's day" "cache" {};
        facts-media = loader "the media library's day" "media /run/facts-media" {
          # Tonight's dumps, when the backup is still making them.
          after = ["facts-setup.service" "arr-db-dump.service" "jellyfin-db-backup.service"];
          unitConfig.RequiresMountsFor = ["/mnt/data"];
          serviceConfig = {
            RuntimeDirectory = "facts-media";
            RuntimeDirectoryMode = "0700";
            # As root: the dumps are closed to everybody else.
            ExecStartPre = "+${copyDumps}";
          };
        };
      };

      systemd.timers = {
        facts-phoenix = lib.mkIf cfg.phoenix.enable (timer "*:07");
        # Late, so the day it writes is nearly whole. It reads all of atticd's chunk table.
        facts-cache = timer "23:45";
        facts-media = timer "00:45";
      };
    };
  };
}
