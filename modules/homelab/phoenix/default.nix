{fpLib, ...}: {
  flake.modules.nixos.phoenix = {
    config,
    lib,
    pkgs,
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

    # The pinned amd64 image loads its Python 3.13 venv via PYTHONPATH, so
    # .pth files don't run. Cover the native orjson package with the upstream
    # alias until Phoenix ships a fixed parser. Recheck the ABI on image bumps.
    site = "/phoenix/.venv/lib/python3.13/site-packages";
    meteorjson = pkgs.fetchPypi {
      pname = "meteorjson";
      version = "3.13.0";
      format = "wheel";
      dist = "cp313";
      python = "cp313";
      abi = "cp313";
      platform = "manylinux2014_x86_64.manylinux_2_17_x86_64";
      hash = "sha256-BgxvMPvZbpQT/zSlMgwwdLUOhiTE5VIcAfAleXc8Dq8=";
    };
    compat = pkgs.fetchPypi {
      pname = "meteorjson_orjson";
      version = "0.1.0";
      format = "wheel";
      dist = "py3";
      python = "py3";
      hash = "sha256-pvs6KF1qg4i1qvneP/chrO3LOxlamMl2f07emZjm20A=";
    };
    parser = pkgs.runCommand "phoenix-meteorjson" {nativeBuildInputs = [pkgs.unzip];} ''
      unzip -q ${meteorjson} 'meteorjson/*' -d "$out"
      unzip -q ${compat} '_meteorjson_orjson/orjson/*'
      mv _meteorjson_orjson/orjson "$out/orjson"
    '';
  in {
    config = lib.mkIf (cfg.enable && cfg.phoenix.enable) {
      # Initial UI login: admin@localhost plus the password in this file. Keep
      # PHOENIX_SECRET stable: changing it invalidates sessions/API keys and
      # makes stored provider credentials unreadable. Backups contain trace content.
      age.secrets.phoenix-env = {
        file = ./phoenix-env.age;
        description = "PHOENIX_SECRET and the initial admin password";
        issuer = "in-house";
        roll = "auto";
        flags = ["stateful"];
        restartServices = ["docker-phoenix"];
      };
      age.secrets.phoenix-oidc = {
        file = ./phoenix-oidc.age;
        description = "Phoenix's PHOENIX_OAUTH2_KANIDM_CLIENT_SECRET for its Kanidm client";
        issuer = "in-house";
        roll = "auto";
        generate = "PHOENIX_OAUTH2_KANIDM_CLIENT_SECRET={password}\n";
        restartServices = ["docker-phoenix"];
      };
      fireproof.homelab.kanidm.clientSecretsFromEnv.phoenix = {
        secret = "phoenix-oidc";
        variable = "PHOENIX_OAUTH2_KANIDM_CLIENT_SECRET";
      };
      # A first sign-in makes a Phoenix account of its own, beside admin@localhost.
      services.kanidm.provision.systems.oauth2.phoenix = {
        displayName = "Arize Phoenix";
        imageFile = fpLib.selfhstIcon pkgs "opentelemetry" "sha256-yJJZpIpCM6j8oMWI1ld8NQN0unxilqUODEz+q+CqJ7E=";
        originUrl = "https://${domain}/oauth2/kanidm/tokens";
        originLanding = "https://${domain}";
        scopeMaps.homelab-users = ["openid" "email" "profile"];
        # One value, so the claim is a string. Without it Phoenix makes the account a viewer.
        claimMaps.phoenix_role = {
          joinType = "ssv";
          valuesByGroup.homelab-admins = ["admin"];
        };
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
          # The callback is built on this, not on the request's Referer.
          PHOENIX_ROOT_URL = "https://${domain}";
          # "KANIDM" names the provider: it is in the callback path too.
          PHOENIX_OAUTH2_KANIDM_DISPLAY_NAME = "Fireproof Auth";
          PHOENIX_OAUTH2_KANIDM_CLIENT_ID = "phoenix";
          PHOENIX_OAUTH2_KANIDM_OIDC_CONFIG_URL = "${(fpLib.kanidm cfg.domain).issuer "phoenix"}/.well-known/openid-configuration";
          # Off by default, and Kanidm refuses a login without it.
          PHOENIX_OAUTH2_KANIDM_USE_PKCE = "true";
          PHOENIX_OAUTH2_KANIDM_ROLE_ATTRIBUTE_PATH = "phoenix_role";
        };
        environmentFiles = [config.age.secrets.phoenix-env.path config.age.secrets.phoenix-oidc.path];
        user = "${toString uid}:${toString uid}";
        volumes = [
          "${stateDir}:/data"
          "${pgSocket}:${pgSocket}:ro"
          "${parser}/meteorjson:${site}/meteorjson:ro"
          "${parser}/orjson:${site}/orjson:ro"
        ];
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
