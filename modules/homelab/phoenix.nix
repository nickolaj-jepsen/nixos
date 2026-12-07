{fpLib, ...}: {
  flake.modules.nixos.phoenix = {
    config,
    lib,
    ...
  }: let
    cfg = config.fireproof.homelab;
    domain = "phoenix.${cfg.domain}";
    port = 6006;
    stateDir = "/var/lib/phoenix/data";
    # The SQLite cutover kept users/API keys, not traces/sessions. The old
    # /var/lib/phoenix/phoenix.db is unused but retained for rollback.
    pgSocket = "/run/postgresql";
    # Match the nonroot image so PostgreSQL can authenticate the container via peer.
    uid = 65532;
  in {
    config = lib.mkIf (cfg.enable && cfg.phoenix.enable) {
      # Initial UI login: admin@localhost plus the password in this file. Keep
      # PHOENIX_SECRET stable: changing it invalidates sessions/API keys and
      # makes stored provider credentials unreadable. Backups contain trace content.
      age.secrets.phoenix-env = {
        file = ../../secrets/hosts/homelab/phoenix-env.age;
        description = "PHOENIX_SECRET and the initial admin password";
        issuer = "in-house";
        roll = "auto";
        flags = ["stateful"];
        restartServices = ["docker-phoenix"];
      };
      virtualisation.docker.enableOnBoot = true;

      users.users.phoenix = {
        isSystemUser = true;
        group = "phoenix";
        inherit uid;
      };
      users.groups.phoenix.gid = uid;
      services.postgresql = fpLib.mkPostgresDB {
        name = "phoenix";
        login = true;
      };
      systemd.services.docker-phoenix = {
        # Setup provisions the database and role on first activation.
        requires = ["postgresql.service" "postgresql-setup.service"];
        after = ["postgresql.service" "postgresql-setup.service" "systemd-tmpfiles-setup.service"];
      };
      systemd.tmpfiles.rules = ["d ${stateDir} 0700 phoenix phoenix -"];
      virtualisation.oci-containers.containers.phoenix = {
        image = "arizephoenix/phoenix:version-22.0.1-nonroot@sha256:53bbfd959a5fa32680bf81607d4ba548d87a87133307c3feb9d2076e70b597ea";
        environment = {
          PHOENIX_WORKING_DIR = "/data";
          PHOENIX_SQL_DATABASE_URL = "postgresql:///phoenix?host=${pgSocket}&user=phoenix";
          PHOENIX_ENABLE_AUTH = "true";
          PHOENIX_USE_SECURE_COOKIES = "true";
          PHOENIX_CSRF_TRUSTED_ORIGINS = "https://${domain}";
          PHOENIX_DEFAULT_RETENTION_POLICY_DAYS = "30";
        };
        environmentFiles = [config.age.secrets.phoenix-env.path];
        user = "${toString uid}:${toString uid}";
        volumes = ["${stateDir}:/data" "${pgSocket}:${pgSocket}:ro"];
        ports = ["127.0.0.1:${toString port}:6006"];
        extraOptions = ["--cap-drop=ALL" "--security-opt=no-new-privileges"];
      };

      services.oauth2-proxy.nginx.virtualHosts."${domain}".allowed_groups = ["default"];

      fireproof.homelab.exposure.ungatedLocations."${domain}"."/v1/" = "OTLP ingestion and the REST API carry a bearer key, not an SSO cookie";
      services.nginx.virtualHosts."${domain}" = fpLib.mkVirtualHost {
        inherit port;
        websockets = true;
        extraConfig = "client_max_body_size 16m;";
        extraLocations."/v1/" = {
          proxyPass = "http://127.0.0.1:${toString port}";
          extraConfig = ''
            auth_request off;
            client_max_body_size 16m;
          '';
        };
      };

      fireproof.homelab.dashboard.monitors.phoenix = {
        title = "Arize Phoenix";
        url = "https://${domain}";
        checkUrl = "http://127.0.0.1:${toString port}/readyz";
        icon = "si:opentelemetry";
        group = "infra";
      };
    };
  };
}
