{fpLib, ...}: {
  flake.modules.nixos.bm-cms = {
    config,
    lib,
    ...
  }: let
    # The customer's own domain, not fireproof.homelab.domain.
    domain = "cms.bmtomrermontage.dk";
    port = 3000;
    db = "bmcms";
    envFile = config.age.secrets.bm-cms-env.path;
  in {
    config = lib.mkIf config.fireproof.homelab.enable {
      # No DEPLOY_HOOK_URL: CMS just warns, publish looks fine but never rebuilds.
      # DATABASE_PASSWORD must match DATABASE_URI's password (nix can't derive it).
      age.secrets.bm-cms-env = {
        file = ./bm-cms-env.age;
        description = "bm-cms DB password and URI, CMS secret";
        issuer = "in-house";
        roll = "auto";
        flags = ["stateful"];
        owner = "postgres";
      };
      age.secrets.ghcr-pull-token = {
        file = ./ghcr-pull-token.age;
        description = "GitHub token, package read";
        issuer = "GitHub";
        roll = "manual";
      };

      virtualisation.docker.enableOnBoot = true;

      services.postgresql = fpLib.mkPostgresDB {
        name = db;
        login = true;
        # uid 1001 (container) can't peer-auth; mkBefore beats default peer rule.
        authentication = lib.mkBefore "local ${db} ${db} scram-sha-256";
      };

      systemd.services.postgresql-setup.postStart = lib.mkAfter ''
        set -a
        . ${envFile}
        set +a
        psql -tAc "ALTER ROLE ${db} WITH PASSWORD '$DATABASE_PASSWORD'"
      '';

      virtualisation.oci-containers.containers.bm-cms = {
        image = import ./_image.nix;
        login = {
          registry = "ghcr.io";
          username = "nickolaj-jepsen";
          passwordFile = config.age.secrets.ghcr-pull-token.path;
        };
        # Must exactly match the browser origin (scheme+host) or every write 403s.
        environment.SERVER_URL = "https://${domain}";
        environmentFiles = [envFile];
        ports = ["127.0.0.1:${toString port}:${toString port}"];
        volumes = ["/run/postgresql:/run/postgresql"];
        extraOptions = ["--cap-drop=ALL" "--security-opt=no-new-privileges"];
      };

      # Retries: can still start before postgresql-setup finishes the role password.
      systemd.services.docker-bm-cms = {
        after = ["postgresql.target"];
        requires = ["postgresql.target"];
        serviceConfig = {
          Restart = lib.mkForce "always";
          RestartSec = "15s";
          MemoryMax = "1G";
        };
      };

      fireproof.homelab.dashboard.monitors.bm-cms = {
        title = "BM CMS";
        url = "https://${domain}/admin";
        icon = "sh:payload";
        group = "infra";
      };

      services.nginx.appendHttpConfig = ''
        limit_req_zone $binary_remote_addr zone=bmcmslogin:10m rate=5r/m;
      '';

      # 401 is a wrong login, 503 is the rate limit above turning one away.
      services.fail2ban.jails.bm-cms-login = {
        filter.Definition.failregex = ''^<HOST> \S+ \S+ \[[^]]*\] "POST /api/users/login\S* HTTP/[^"]+" (?:401|503) .* "${lib.escapeRegex domain}"$'';
        settings = {
          enabled = true;
          port = "http,https";
          backend = "auto";
          logpath = "/var/log/nginx/access.log";
        };
      };

      fireproof.homelab.exposure.publicVhosts."${domain}" = "the customer's CMS: editors sign in with Payload's own accounts, login is rate-limited";
      services.nginx.virtualHosts."${domain}" =
        fpLib.mkVirtualHost {
          inherit port;
          extraLocations."/api/users/login" = {
            proxyPass = "http://127.0.0.1:${toString port}";
            extraConfig = ''
              limit_req zone=bmcmslogin burst=5 nodelay;
            '';
          };
        }
        // {
          # add_header doesn't merge across levels; login has none of its own.
          extraConfig = ''
            add_header X-Robots-Tag "noindex, nofollow" always;
          '';
        };
    };
  };
}
