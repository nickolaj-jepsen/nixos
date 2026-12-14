{
  fpLib,
  inputs,
  ...
}: {
  flake.modules.nixos.arr = {
    config,
    lib,
    pkgs,
    ...
  }: let
    inherit (config.fireproof) username;
    cfg = config.fireproof.homelab;
    user = "media";
    group = "media";

    # Live WAL-mode DBs that restic must not copy; arr-db-dump snapshots them instead.
    dumpDir = "/var/backup/arr";
    mediaDb = path: {
      inherit path;
      resticPath = path;
      runAs = ["User=${user}"];
    };
    dbs = {
      radarr = mediaDb "${config.services.radarr.dataDir}/radarr.db";
      sonarr = mediaDb "${config.services.sonarr.dataDir}/sonarr.db";
      lidarr = mediaDb "${config.services.lidarr.dataDir}/lidarr.db";
      bazarr = mediaDb "${config.services.bazarr.dataDir}/db/bazarr.db";
      sabnzbd = mediaDb "/var/lib/sabnzbd/admin/history1.db";
      seerr = {
        path = "/var/lib/seerr/db/db.sqlite3";
        resticPath = "/var/lib/private/seerr/db/db.sqlite3";
        runAs = ["DynamicUser=yes" "User=seerr" "StateDirectory=seerr" "StateDirectoryMode=0700"];
      };
      prowlarr = {
        path = "${config.services.prowlarr.dataDir}/prowlarr.db";
        resticPath = "/var/lib/private/prowlarr/prowlarr.db";
        # DynamicUser: /var/lib/private is root-only, so reach the DB through a StateDirectory mount (reuses the dir owner's uid).
        runAs = ["DynamicUser=yes" "User=prowlarr" "StateDirectory=prowlarr"];
      };
    };

    apps = ["sonarr" "radarr" "lidarr" "prowlarr"];
    healthConfig = pkgs.writeText "arr-health.json" (builtins.toJSON {
      ports =
        lib.genAttrs apps (name: config.services.${name}.settings.server.port)
        // {sabnzbd = config.services.sabnzbd.settings.misc.port;};
      dumps = lib.mapAttrs (name: _: "${dumpDir}/${name}.sql") dbs;
    });

    # No ungated /api: API clients come over the tailnet, straight to http://homelab:<port>.
    mkArrVHost = port: fpLib.mkVirtualHost {inherit port;};
  in {
    config = lib.mkIf config.fireproof.homelab.enable {
      fireproof.homelab.dashboard.monitors = let
        mkMonitor = name: title: checkUrl: {
          inherit title checkUrl;
          url = "https://${name}.${cfg.domain}";
          icon = "sh:${name}";
          group = "downloads";
        };
        arrPing = name: "http://127.0.0.1:${toString config.services.${name}.settings.server.port}/ping";
      in {
        sonarr = mkMonitor "sonarr" "Sonarr" (arrPing "sonarr");
        radarr = mkMonitor "radarr" "Radarr" (arrPing "radarr");
        lidarr = mkMonitor "lidarr" "Lidarr" (arrPing "lidarr");
        prowlarr = mkMonitor "prowlarr" "Prowlarr" (arrPing "prowlarr");
        bazarr = mkMonitor "bazarr" "Bazarr" "http://127.0.0.1:${toString config.services.bazarr.settings.general.port}/";
        sabnzbd = mkMonitor "sabnzbd" "SABnzbd" "http://127.0.0.1:${toString config.services.sabnzbd.settings.misc.port}";
      };

      systemd.services =
        lib.genAttrs ["bazarr" "lidarr" "radarr" "sabnzbd" "sonarr"] (_: {
          unitConfig.RequiresMountsFor = ["/mnt/data"];
        })
        // {
          # Restore: stop the app, delete <db>*, `sqlite3 <db> < <name>.sql`, chown to the app's user.
          arr-db-dump = {
            serviceConfig = {
              Type = "oneshot";
              UMask = "0077";
            };
            # As the DB's owner: a root sqlite3 can leave a root-owned -shm the app can't open.
            # .dump alone can return success on a corrupt DB. Check the same
            # read transaction, keep the previous dump on failure, and continue
            # with the other apps before reporting failure to systemd.
            script = ''
              set -o pipefail
              failed=0
              dump() {
                local name=$1 db=$2 check
                shift 2
                local tmp=${dumpDir}/$name.sql.tmp
                if systemd-run --wait --pipe --quiet --collect "$@" \
                    ${lib.getExe pkgs.sqlite} -readonly -bail "$db" 'BEGIN; PRAGMA integrity_check(1);' .dump | {
                      read -r check && [[ $check == ok ]] && cat
                    } > "$tmp" && [[ $(tail -n1 "$tmp") == 'COMMIT;' ]]; then
                  mv "$tmp" "${dumpDir}/$name.sql"
                else
                  echo "$name: SQLite integrity check failed or dump incomplete" >&2
                  rm -f "$tmp"
                  failed=1
                fi
              }
              ${lib.concatStringsSep "\n" (lib.mapAttrsToList (name: db: "dump ${name} ${db.path} ${lib.concatMapStringsSep " " (p: "-p ${p}") db.runAs}") dbs)}
              exit "$failed"
            '';
            preStart = "install -d -m700 ${dumpDir}";
          };
          arr-health = {
            serviceConfig = {
              Type = "oneshot";
              StateDirectory = "arr-health";
              StateDirectoryMode = "0700";
              LoadCredential =
                map (name: "${name}:${builtins.dirOf dbs.${name}.resticPath}/config.xml") apps
                ++ ["sabnzbd:/var/lib/sabnzbd/sabnzbd.ini"];
              ProtectSystem = "strict";
              ReadWritePaths = ["/var/lib/node-exporter-textfile"];
              PrivateTmp = true;
              ProtectHome = true;
              NoNewPrivileges = true;
              IPAddressDeny = "any";
              IPAddressAllow = "localhost";
            };
            script = ''
              dir=/var/lib/node-exporter-textfile
              ${lib.getExe pkgs.python3} ${./arr-health.py} ${healthConfig} > "$dir/arr.prom.tmp"
              mv "$dir/arr.prom.tmp" "$dir/arr.prom"
            '';
          };
          # wants, not requires: a failed dump must not skip the file backup.
          restic-backups-homelab = {
            wants = ["arr-db-dump.service"];
            after = ["arr-db-dump.service"];
          };
        };

      systemd.timers.arr-health = {
        wantedBy = ["timers.target"];
        timerConfig = {
          OnBootSec = "2min";
          OnUnitActiveSec = "5min";
        };
      };

      # for linux ISOs
      # ids pinned: containers run as media via a numeric --user, which a null uid breaks.
      users.groups."${group}" = {
        gid = 988;
        members = [username];
      };
      users.users."${user}" = {
        inherit group;
        uid = 991;
        isSystemUser = true;
      };

      services = {
        # Manual UI/API settings: recycle bins at /mnt/data/.recycle/<app>, SAB
        # remove-completed, notifications, profile assignment and Allowed Hosts
        # (vhost, loopback and tailnet). Sonarr/Radarr delay Usenet 30 min
        # without the highest-quality bypass; Discord alerts on manual imports.
        # A mass rename drops Jellyfin watched state because items are keyed by path.
        oauth2-proxy.nginx.virtualHosts = {
          "radarr.${cfg.domain}".allowed_groups = ["arr"];
          "sonarr.${cfg.domain}".allowed_groups = ["arr"];
          "lidarr.${cfg.domain}".allowed_groups = ["arr"];
          "prowlarr.${cfg.domain}".allowed_groups = ["arr"];
          "sabnzbd.${cfg.domain}".allowed_groups = ["arr"];
          "bazarr.${cfg.domain}".allowed_groups = ["arr"];
        };
        nginx.virtualHosts = {
          "radarr.${cfg.domain}" = mkArrVHost 7878;
          "sonarr.${cfg.domain}" = mkArrVHost 8989;
          "lidarr.${cfg.domain}" = mkArrVHost 8686;
          "prowlarr.${cfg.domain}" = mkArrVHost 9696;
          "sabnzbd.${cfg.domain}" = mkArrVHost 8080;
          "bazarr.${cfg.domain}" = mkArrVHost config.services.bazarr.settings.general.port;
        };

        restic.backups.homelab = {
          paths = [
            "/var/lib/radarr"
            "/var/lib/sonarr"
            "/var/lib/lidarr"
            # DynamicUser: /var/lib/prowlarr is only a symlink, which restic stores as-is.
            "/var/lib/private/prowlarr"
            "/var/lib/sabnzbd"
            "/var/lib/bazarr"
            dumpDir
          ];
          exclude =
            lib.mapAttrsToList (_: db: "${db.resticPath}*") dbs
            ++ [
              # arrs logs and media cover
              "/var/lib/*/.config/*/logs.db*"
              "/var/lib/private/prowlarr/logs.db*"
              "/var/lib/*/.config/*/logs/"
              "/var/lib/*/.config/*/MediaCover/"
              "/var/lib/private/prowlarr/logs/"
              "/var/lib/sabnzbd/Downloads/"
              "/var/lib/sabnzbd/logs/"
            ];
        };

        sabnzbd = {
          inherit user group;
          enable = true;
          # SAB strips execute bits from files. Keep imports readable to Jellyfin via group media.
          settings.misc.permissions = "750";
          package = pkgs.sabnzbd.override {
            python3 =
              pkgs.python3
              // {
                withPackages = packages:
                  pkgs.python3.withPackages (ps:
                    (import ./_orjson.nix {inherit inputs pkgs;}) (packages ps));
              };
          };
          configFile = null;
        };
        radarr = {
          inherit user group;
          enable = true;
        };
        sonarr = {
          inherit user group;
          enable = true;
        };
        lidarr = {
          inherit user group;
          enable = true;
        };
        bazarr = {
          # Manual config in /var/lib/bazarr/config/config.yaml (restic-backed):
          # Default da+en, no cutoff; upgrades on, 7 days.
          # Sonarr: download only monitored.
          # Sync (96 series / 86 movies) only when a download scores at or below those.
          # Providers: OpenSubtitles.com, subf2m, gestdown, supersubtitles, yify, animetosho, embedded.
          # Sonarr/Radarr import srt.
          # SRT archive: /mnt/data/.subtitle-backup/.
          # Bound to 127.0.0.1 (Settings > General): it has no login, so the SSO gate is its only one.
          inherit user group;
          enable = true;
          # Override the UI: image subtitles don't satisfy the da/en profile,
          # but stay available until Bazarr finds a text replacement.
          settings = {
            general = {
              use_embedded_subs = true;
              ignore_pgs_subs = true;
              ignore_vobsub_subs = true;
              subfolder = "current";
              use_jellyfin = true;
              # Retry every video still missing a da/en subtitle every 6 h; a
              # video that keeps failing moves to a 1-week gap after the first
              # week rather than being searched at full rate forever.
              wanted_search_frequency = 6;
              wanted_search_frequency_movie = 6;
              adaptive_searching = true;
              adaptive_searching_delay = "1w";
              adaptive_searching_delta = "1w";
              # Profile 1 in Bazarr's backed-up DB is Default (Danish + English).
              serie_default_profile = 1;
              movie_default_profile = 1;
            };
            # Prefer the original-language audio track for automatic alignment.
            subsync = {
              use_subsync = true;
              use_original_language = true;
              gss = true;
            };
            jellyfin = {
              url = "http://127.0.0.1:8096";
              refresh_method = "immediate";
            };
          };
        };
        prowlarr.enable = true;
      };
    };
  };
}
