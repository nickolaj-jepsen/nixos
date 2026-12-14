{fpLib, ...}: {
  flake.modules.nixos.seerr = {
    config,
    lib,
    pkgs,
    ...
  }: let
    cfg = config.fireproof.homelab;
    domain = "seerr.${cfg.domain}";
    port = 5055;
    # Seed only the first start. Seerr generates keys and fills in its defaults
    # (request permission, no automatic approval). The wizard owns the links.
    initial = pkgs.writeText "seerr-initial.json" (builtins.toJSON {
      main = {
        applicationUrl = "https://${domain}";
        # NOT_CONFIGURED. Without this Seerr thinks it's migrating Overseerr.
        mediaServerType = 4;
        defaultQuotas = {
          movie = {
            quotaLimit = 5;
            quotaDays = 7;
          };
          tv = {
            quotaLimit = 2;
            quotaDays = 7;
          };
        };
      };
      # The wizard requires a hostname, but /auth/jellyfin rejects one if
      # jellyfin.ip is already set. Enter 127.0.0.1:8096 in the wizard.
      jellyfin.externalHostname = "https://jellyfin.${cfg.domain}";
    });
  in {
    config = lib.mkIf cfg.enable {
      services.seerr = {
        enable = true;
        # A fresh install doesn't need the legacy Jellyseerr layout.
        stateRevision = 1;
        inherit port;
      };
      systemd.services.seerr = {
        environment.HOST = "127.0.0.1";
        serviceConfig = {
          StateDirectoryMode = "0700";
          UMask = "0077";
          CapabilityBoundingSet = "";
          LockPersonality = true;
          RestrictAddressFamilies = ["AF_UNIX" "AF_INET" "AF_INET6"];
          RestrictNamespaces = true;
          SystemCallArchitectures = "native";
        };
        preStart = ''
          if [[ ! -e $STATE_DIRECTORY/settings.json && ! -e $STATE_DIRECTORY/db/db.sqlite3 ]]; then
            install -m600 ${initial} "$STATE_DIRECTORY/settings.json.tmp"
            mv "$STATE_DIRECTORY/settings.json.tmp" "$STATE_DIRECTORY/settings.json"
          fi
        '';
      };

      # An unclaimed wizard can configure the server. Keep it behind the Arr
      # admin gate until the Jellyfin admin has linked the library and Arr apps.
      services.oauth2-proxy.nginx.virtualHosts."${domain}".allowed_groups = ["arr"];
      services.nginx.virtualHosts."${domain}" = fpLib.mkVirtualHost {inherit port;};
      fireproof.homelab.dashboard.monitors.seerr = {
        title = "Seerr";
        url = "https://${domain}";
        checkUrl = "http://127.0.0.1:${toString port}/api/v1/settings/public";
        icon = "sh:seerr";
        group = "media";
      };

      # arr-db-dump takes care of the live WAL database (see arr.nix).
      services.restic.backups.homelab = {
        paths = ["/var/lib/private/seerr"];
        exclude = ["/var/lib/private/seerr/logs" "/var/lib/private/seerr/cache"];
      };
    };
  };
}
