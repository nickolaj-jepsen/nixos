{fpLib, ...}: {
  flake.modules.nixos.immich = {
    config,
    lib,
    pkgs,
    ...
  }: let
    domain = "immich.${config.fireproof.homelab.domain}";
    port = 2283;
  in {
    config = lib.mkIf config.fireproof.homelab.enable {
      # Immich's OAuth settings live in its database (Administration > Settings > OAuth):
      # issuer https://idm.<domain>/oauth2/openid/immich, client immich, no secret,
      # signing algorithm ES256 (Kanidm signs nothing with RS256).
      services.kanidm.provision.systems.oauth2.immich = {
        public = true;
        displayName = "Immich";
        imageFile = fpLib.selfhstIcon pkgs "immich" "sha256-tVCpS0Rd8vOw3kBcZTw9yUrroCEQtPVkJP9YPsB6pFw=";
        originUrl = [
          "https://${domain}/auth/login"
          "https://${domain}/user-settings"
          "https://${domain}/api/oauth/mobile-redirect"
          "app.immich:///oauth-callback"
        ];
        originLanding = "https://${domain}";
        scopeMaps.homelab-users = ["openid" "email" "profile"];
      };

      services.restic.backups.homelab.paths = ["/var/lib/immich"];

      fireproof.homelab.exposure.publicVhosts."${domain}" = "the mobile app backs up through it; Immich's own login";
      services.nginx.virtualHosts."${domain}" = fpLib.mkVirtualHost {
        inherit port;
        websockets = true;
        extraConfig = ''
          client_max_body_size 50000M;
          proxy_read_timeout 600s;
          send_timeout 600s;
        '';
      };

      fireproof.homelab.dashboard.monitors.immich = {
        title = "Immich";
        url = "https://${domain}";
        checkUrl = "http://127.0.0.1:${toString port}/api/server/ping";
        icon = "sh:immich";
        group = "media";
      };

      # Immich logs nothing for a failed login, so they are read from nginx.
      services.fail2ban.jails.immich-login = {
        filter.Definition.failregex = ''^<HOST> \S+ \S+ \[[^]]*\] "POST /api/auth/login\S* HTTP/[^"]+" 401 .* "${lib.escapeRegex domain}"$'';
        settings = {
          enabled = true;
          port = "http,https";
          backend = "auto";
          logpath = "/var/log/nginx/access.log";
        };
      };

      users.users.immich.extraGroups = ["video" "render"];

      services.immich = {
        enable = true;
        package = pkgs.unstable.immich;
        host = "127.0.0.1";
        inherit port;
        machine-learning = {
          enable = true;
          # The v2 models run at half precision, which the GTX 970 can't: every search fails.
          environment.MACHINE_LEARNING_MODEL_REVISION = "main";
        };
        accelerationDevices = [
          "/dev/nvidia0"
          "/dev/nvidiactl"
          "/dev/nvidia-uvm"
          "/dev/nvidia-uvm-tools"
          "/dev/nvidia-modeset"
        ];
      };

      systemd.services.immich-server.environment = {
        LIBVA_DRIVER_NAME = "nvidia";
        NVD_BACKEND = "direct";
      };
    };
  };
}
