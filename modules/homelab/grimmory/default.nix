# Grimmory (maintained community fork of BookLore): EPUB/PDF and audiobook library with
# a web reader, OPDS, and a native KOReader kosync endpoint for two-way read-progress
# sync.
#
# Docker-only upstream (Spring Boot), so the app runs as an OCI container. It only
# speaks MySQL/MariaDB, so it uses the shared native MariaDB engine — declaring its
# database and a TCP password user here, and reaching host MariaDB over the docker
# bridge gateway.
#
# The shared /mnt/data/books library is mounted read-only with DISK_TYPE=NETWORK so
# Grimmory only indexes it — it never rewrites files and so can't fight Shelfmark or
# Audiobookshelf over the same tree (read-only also means a world-readable
# mount is enough, no uid juggling). Shelfmark already drops downloads into that
# path, so the "Shelfmark integration" is just the shared library. It files several
# books per author folder, so the Grimmory library (a setting in its database) must be
# "Book per file": "Book per folder" merges them all into one book.
#
# /mnt/data/audiobooks is a second library, also "Book per file" (a folder with two or
# more audio files is one book), with only the audiobook format allowed.
# - Leave its "watch" off: for a new author or series the watcher files the top folder as
#   the book, which then has no tracks. The nightly rescan adds new books correctly.
# - The rescan ignores the library's mode (LibraryProcessingService.rescanLibrary, still so
#   in 3.7.0) and splits a folder into one book per track if an ebook lies beside the audio,
#   or if its m4a/m4b names differ once "NN - ", "Part N" and trailing numbers are removed.
#   Keep ebooks in a subfolder, and write "01 - Title", not "01 Title".
{fpLib, ...}: {
  flake.modules.nixos.grimmory = {
    config,
    lib,
    pkgs,
    ...
  }: let
    cfg = config.fireproof.homelab;
    domain = "grimmory.${cfg.domain}";
    port = 6060;
    library = "/mnt/data/books";
    audiobooks = "/mnt/data/audiobooks";
    stateDir = "/var/lib/grimmory";
    db = "grimmory";
    # Dedicated, pinned id for the container process; only owns stateDir. /books is
    # read-only + world-readable, so this id needs no membership in the media group.
    uid = 2000;
    gid = 2000;
    envFile = config.age.secrets.grimmory-env.path;
  in {
    config = lib.mkIf config.fireproof.homelab.enable {
      # Grimmory's OIDC settings live in its database (Settings > Authentication):
      # issuer https://idm.<domain>/oauth2/openid/grimmory, client grimmory, no secret.
      services.kanidm.provision.systems.oauth2.grimmory = {
        public = true;
        displayName = "Grimmory";
        imageFile = fpLib.selfhstIcon pkgs "grimmory" "sha256-CQpBtbk2scdLidzvoPOALdkY2E8ZOhM6EbDUjLwvMEI=";
        # An app's redirect must also be in Grimmory's own list of mobile redirect URIs, in the same settings.
        originUrl = [
          "https://${domain}/oauth2-callback"
          "grimmory://oauth2-callback"
          "is.schmitzkr.grimreader://oidc-callback" # GrimReader (Android)
        ];
        originLanding = "https://${domain}";
        # Grimmory always asks for groups and offline_access too, and Kanidm refuses the
        # whole request when one scope is not granted.
        scopeMaps.homelab-users = ["openid" "email" "profile" "groups" "offline_access"];
      };

      # Single secret line: DATABASE_PASSWORD=<password> — read by the container
      # (docker --env-file) and sourced by the MariaDB hook below, which escapes
      # SQL quotes/backslashes. owner=mysql lets that hook read it; root (dockerd)
      # reads it regardless.
      age.secrets.grimmory-env = {
        file = ./grimmory-env.age;
        description = "Grimmory's DATABASE_PASSWORD";
        issuer = "in-house";
        roll = "auto";
        owner = "mysql";
        restartServices = ["mysql" "docker-grimmory"];
      };

      # The container depends on the daemon at boot; docker.nix defaults this off.
      virtualisation.docker.enableOnBoot = true;

      systemd.tmpfiles.rules = [
        "d ${stateDir} 0750 ${toString uid} ${toString gid} -"
        "d ${stateDir}/data 0750 ${toString uid} ${toString gid} -"
      ];

      # Declare our database + backup against the shared MariaDB engine (mariadb.nix).
      services.mysql.ensureDatabases = [db];
      services.mysqlBackup.databases = [db];

      # ensureUsers only does socket auth; the container logs in over TCP with a
      # password, so provision the user here. Idempotent and re-applied each start, so
      # rotating the secret just takes effect on the next restart.
      systemd.services.mysql.postStart = lib.mkAfter ''
        set -a
        . ${envFile}
        set +a
        esc=''${DATABASE_PASSWORD//\\/\\\\}
        esc=''${esc//\'/\'\'}
        ${config.services.mysql.package}/bin/mysql -N -e \
          "CREATE USER IF NOT EXISTS '${db}'@'%' IDENTIFIED BY '$esc';
           ALTER USER '${db}'@'%' IDENTIFIED BY '$esc';
           GRANT ALL PRIVILEGES ON ${db}.* TO '${db}'@'%';"
      '';

      virtualisation.oci-containers.containers.grimmory = {
        image = "grimmory/grimmory:v3.7.0@sha256:aab055e8fe7ab34d5821b7ab3ad7b2b118f9aa8dfdd7e74764f9ea3aa35cc241";
        environment = {
          USER_ID = toString uid;
          GROUP_ID = toString gid;
          TZ = config.time.timeZone;
          DATABASE_URL = "jdbc:mariadb://host.docker.internal:3306/${db}";
          DATABASE_USERNAME = db;
          # Treat the shared library as read-only: index metadata into the DB,
          # never touch the files (keeps KOReader content hashes stable).
          DISK_TYPE = "NETWORK";
          SWAGGER_ENABLED = "false";
          # Defaults to any origin, for CORS and the websocket.
          ALLOWED_ORIGINS = "https://${domain}";
        };
        environmentFiles = [envFile]; # DATABASE_PASSWORD
        volumes = [
          "${stateDir}/data:/app/data"
          "${library}:/books:ro"
          "${audiobooks}:/audiobooks:ro"
        ];
        ports = ["127.0.0.1:${toString port}:${toString port}"];
        # Resolve the host (running MariaDB) from inside the default bridge.
        extraOptions = ["--add-host=host.docker.internal:host-gateway"];
      };

      systemd.services.docker-grimmory = {
        unitConfig.RequiresMountsFor = ["/mnt/data"];
        after = ["mysql.service"];
        requires = ["mysql.service"];
        # Spring Boot can outrace a cold MariaDB; let systemd retry instead.
        serviceConfig = {
          Restart = lib.mkForce "always";
          RestartSec = "15s";
        };
      };

      # Works around KOReader OPDS Accept header (koreader#15751); drop once fixed.
      services.nginx.appendHttpConfig = ''
        map $http_accept $grimmory_opds_accept {
          default                 $http_accept;
          "application/opds+json" "*/*";
        }
      '';

      services.nginx.virtualHosts."${domain}" = fpLib.mkVirtualHost {
        inherit port;
        websockets = true;
        # GHSA-g6j8-cfr8-wcqj: Komga ignores library permissions through 3.7.0.
        # KOReader uses OPDS and kosync, not this compatibility API.
        extraLocations."/komga".return = "404";
        extraLocations."/api/v1/opds" = {
          proxyPass = "http://127.0.0.1:${toString port}";
          extraConfig = "proxy_set_header Accept $grimmory_opds_accept;";
        };
      };
      fireproof.homelab.exposure.publicVhosts."${domain}" = "KOReader's OPDS and kosync auth can't do the OIDC browser flow; relies on Grimmory's per-user credentials";

      # A wrong web login answers 400; OPDS and kosync answer 401. A KOReader left with a
      # stale password off the LAN gets banned like anyone else.
      services.fail2ban.jails.grimmory-login = {
        filter.Definition.failregex = ''^<HOST> \S+ \S+ \[[^]]*\] "(?:POST /api/v1/auth/login\S* HTTP/[^"]+" 40[01]|[A-Z]+ /api/(?:v1/opds|koreader/)\S* HTTP/[^"]+" 401) .* "${lib.escapeRegex domain}"$'';
        settings = {
          enabled = true;
          port = "http,https";
          backend = "auto";
          logpath = "/var/log/nginx/access.log";
        };
      };

      fireproof.homelab.dashboard.monitors.grimmory = {
        title = "Grimmory";
        url = "https://${domain}";
        icon = "sh:booklore";
        group = "media";
      };

      services.restic.backups.homelab.paths = ["${stateDir}/data"];
    };
  };
}
