{fpLib, ...}: {
  flake.modules.nixos.attic = {
    config,
    lib,
    ...
  }: let
    cfg = config.fireproof.homelab;
    domain = "attic.${cfg.domain}";
    port = 8090;
  in {
    config = lib.mkIf config.fireproof.homelab.enable {
      age.secrets.atticd-env = {
        file = ./atticd-env.age;
        description = "Attic token signing secret";
        issuer = "in-house";
        roll = "auto";
        restartServices = ["atticd"];
        # DynamicUser: atticd user absent at activation; root reads EnvironmentFile before dropping privs, so default root:root 0400 works.
      };

      fireproof.homelab.exposure.publicVhosts."${domain}" = "atticd has its own JWT auth; nix clients and CI push with a bearer token, not browser SSO";
      services.nginx.virtualHosts."${domain}" = fpLib.mkVirtualHost {
        inherit port;
        # Each NAR is one PUT (some are several GiB); stream it instead of spooling to /tmp on the SSDs.
        extraConfig = ''
          client_max_body_size 0;
          proxy_request_buffering off;
        '';
      };

      fireproof.homelab.dashboard.monitors.attic = {
        title = "Attic";
        url = "https://${domain}";
        icon = "sh:nixos";
        group = "infra";
        altStatusCodes = [404];
      };

      services.postgresql = fpLib.mkPostgresDB {
        name = "atticd";
        login = true;
      };

      services.atticd = {
        enable = true;
        environmentFile = config.age.secrets.atticd-env.path;
        settings = {
          listen = "127.0.0.1:${toString port}";
          # Name the role: on 26.11 atticd can't resolve its DynamicUser's name and connects as "anonymous".
          database.url = "postgresql:///atticd?host=/run/postgresql&user=atticd";
          storage = {
            type = "local";
            path = "/var/lib/atticd/storage";
          };
          chunking = {
            nar-size-threshold = 65536;
            min-size = 16384;
            avg-size = 65536;
            max-size = 262144;
          };
          garbage-collection = {
            # Also written as hours in panel 11 of the hl-storage dashboard.
            interval = "12 hours";
            default-retention-period = "7 days";
          };
        };
      };
    };
  };
}
