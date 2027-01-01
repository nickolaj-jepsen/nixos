{fpLib, ...}: {
  flake.modules.nixos.romm = {
    config,
    lib,
    pkgs,
    ...
  }: let
    cfg = config.fireproof.homelab;
    domain = "romm.${cfg.domain}";
    # 8080 (RomM's default, still the container's port) is sabnzbd's on this host.
    port = 8085;
    library = "/mnt/data/roms";
    stateDir = "/var/lib/romm";
    db = "romm";
    # mergerfs only honours the caller's primary gid
    uid = config.users.users.media.uid;
    gid = config.users.groups.media.gid;
    envFile = config.age.secrets.romm-env.path;
    issuer = (fpLib.kanidm cfg.domain).issuer "romm";
  in {
    config = lib.mkIf config.fireproof.homelab.enable {
      age.secrets.romm-env = {
        file = ./romm-env.age;
        # Its OIDC_CLIENT_* are Zitadel's, dead and overridden by romm-oidc: drop them at the next edit.
        description = "RomM DB password, app secret and metadata provider keys";
        issuer = "in-house and the metadata providers";
        roll = "manual";
        owner = "postgres";
        restartServices = ["postgresql-setup" "docker-romm"];
      };
      # Listed after romm-env, so its OIDC_CLIENT_* win over the old ones there.
      age.secrets.romm-oidc = {
        file = ./romm-oidc.age;
        description = "RomM OIDC_CLIENT_ID and OIDC_CLIENT_SECRET for its Kanidm client";
        issuer = "in-house";
        roll = "auto";
        generate = "OIDC_CLIENT_ID=romm\nOIDC_CLIENT_SECRET={password}\n";
        restartServices = ["docker-romm"];
      };
      fireproof.homelab.kanidm.clientSecretsFromEnv.romm = {
        secret = "romm-oidc";
        variable = "OIDC_CLIENT_SECRET";
      };
      services.kanidm.provision.systems.oauth2.romm = {
        displayName = "RomM";
        imageFile = fpLib.selfhstIcon pkgs "romm" "sha256-EXHHHkL0uMHjlUxVCSxiASLW4qBmkopgGNskChTLHhU=";
        originUrl = "https://${domain}/api/oauth/openid";
        originLanding = "https://${domain}";
        scopeMaps.homelab-users = ["openid" "email" "profile"];
      };

      virtualisation.docker.enableOnBoot = true;

      systemd.tmpfiles.rules = [
        "d ${stateDir} 0750 ${toString uid} ${toString gid} -"
        "d ${stateDir}/data 0750 ${toString uid} ${toString gid} -"
        "d ${stateDir}/redis 0750 ${toString uid} ${toString gid} -"
        "d ${library} 0775 media media -"
      ];

      services.postgresql = fpLib.mkPostgresDB {
        name = db;
        login = true;
        # peer auth would map the container's uid to media, not romm
        authentication = lib.mkBefore "local ${db} ${db} scram-sha-256";
      };

      # reapplies the password so a rotated secret takes effect
      systemd.services.postgresql-setup.postStart = lib.mkAfter ''
        set -a
        . ${envFile}
        set +a
        psql -v ON_ERROR_STOP=1 -v pw="$DB_PASSWD" <<'SQL'
        SELECT format('ALTER ROLE ${db} WITH PASSWORD %L', :'pw') \gexec
        SQL
      '';

      virtualisation.oci-containers.containers.romm = {
        image = "rommapp/romm:5.5.2@sha256:2a25d29b01e74189b6d64565a9a71ca4c5bd578a2acf45abdc13477599da7076";
        environment = {
          TZ = config.time.timeZone;
          ROMM_BASE_URL = "https://${domain}";
          ROMM_CORS_ALLOWED_ORIGINS = "https://${domain}";
          ROMM_SESSION_SECURE_COOKIE = "true";

          ROMM_DB_DRIVER = "postgresql";
          DB_NAME = db;
          DB_USER = db;
          # unix socket via DB_QUERY_JSON host=; DB_PORT still required (default 3306)
          DB_PORT = "5432";
          DB_QUERY_JSON = builtins.toJSON {host = "/run/postgresql";};

          OIDC_ENABLED = "true";
          OIDC_PROVIDER = "kanidm";
          # UI-only; /api/login + /api/token stay open on purpose (OIDC fallback)
          DISABLE_USERPASS_LOGIN = "true";
          OIDC_ALLOW_REGISTRATION = "false";
          OIDC_SERVER_APPLICATION_URL = issuer;
          OIDC_SERVER_METADATA_URL = "${issuer}/.well-known/openid-configuration";
          OIDC_REDIRECT_URI = "https://${domain}/api/oauth/openid";

          HASHEOUS_API_ENABLED = "true";
          PLAYMATCH_API_ENABLED = "true";
          HLTB_API_ENABLED = "true";
          LAUNCHBOX_API_ENABLED = "true";

          # scheduled, not inotify-based: mergerfs branch writes don't trigger it
          ENABLE_SCHEDULED_RESCAN = "true";
          ENABLE_SCHEDULED_CLEANUP_ORPHANED_RESOURCES = "true";
          ENABLE_SCHEDULED_RETROACHIEVEMENTS_PROGRESS_SYNC = "true";
          ENABLE_SCHEDULED_UPDATE_LAUNCHBOX_METADATA = "true";

          WEB_SERVER_CONCURRENCY = "4";
        };
        environmentFiles = [envFile config.age.secrets.romm-oidc.path];
        volumes = [
          "${stateDir}/data:/romm"
          "${stateDir}/redis:/redis-data"
          "${library}:/romm/library"
          "/run/postgresql:/run/postgresql"
        ];
        ports = ["127.0.0.1:${toString port}:8080"];
        extraOptions = ["--user=${toString uid}:${toString gid}" "--cap-drop=ALL" "--security-opt=no-new-privileges"];
      };

      systemd.services.docker-romm = {
        unitConfig.RequiresMountsFor = ["/mnt/data"];
        after = ["postgresql.target"];
        requires = ["postgresql.target"];
        serviceConfig = {
          Restart = lib.mkForce "always";
          RestartSec = "15s";
        };
      };

      services.oauth2-proxy.nginx.virtualHosts."${domain}".allowed_groups = ["default"];

      services.nginx.virtualHosts."${domain}" = fpLib.mkVirtualHost {
        inherit port;
        websockets = true;
        # unlimited on purpose: RomM caps size via MAX_ASSET_UPLOAD_SIZE_BYTES
        extraConfig = ''
          client_max_body_size 0;
        '';
      };

      fireproof.homelab.dashboard.monitors.romm = {
        title = "RomM";
        url = "https://${domain}";
        checkUrl = "http://127.0.0.1:${toString port}/api/heartbeat";
        icon = "sh:romm";
        group = "media";
      };

      # only unrecoverable state: art rescans, DB is already in postgresqlBackup
      services.restic.backups.homelab.paths = [
        "${stateDir}/data/assets"
        "${stateDir}/data/config"
      ];
    };
  };
}
