{fpLib, ...}: {
  flake.modules.nixos.navidrome = {
    config,
    lib,
    pkgs,
    ...
  }: let
    cfg = config.fireproof.homelab;
    domain = "navidrome.${cfg.domain}";
    port = 4533;
  in {
    config = lib.mkIf config.fireproof.homelab.enable {
      systemd.services.navidrome.unitConfig.RequiresMountsFor = ["/mnt/data"];

      age.secrets.navidrome-env = {
        file = ../../secrets/hosts/homelab/navidrome-env.age;
        description = "Navidrome environment";
        restartServices = ["navidrome"];
      };

      services.restic.backups.homelab.paths = ["/var/lib/navidrome"];

      services.oauth2-proxy.nginx.virtualHosts."${domain}".allowed_groups = ["default"];

      services.nginx.virtualHosts."${domain}" = fpLib.mkVirtualHost {
        inherit port;
        websockets = true;
        extraConfig = ''
          auth_request_set $email  $upstream_http_x_auth_request_email;
          proxy_set_header Remote-User $email;
        '';
      };

      fireproof.homelab.dashboard.monitors.navidrome = {
        title = "Navidrome";
        url = "https://${domain}";
        checkUrl = "http://127.0.0.1:${toString port}/ping";
        icon = "sh:navidrome";
        group = "media";
      };

      services.navidrome = {
        enable = true;
        package = pkgs.unstable.navidrome;
        user = "media";
        group = "media";
        environmentFile = config.age.secrets.navidrome-env.path;
        settings = {
          # All interfaces for Subsonic apps on the tailnet (http://homelab:4533): the firewall
          # keeps the port off every other interface, and ExtAuth below trusts loopback only.
          Address = "0.0.0.0";
          Port = port;
          MusicFolder = "/mnt/data/music";
          # The watcher catches most adds; this nets writes that bypass the mergerfs mount's inotify.
          "Scanner.Schedule" = "@every 24h";
          LogLevel = "info";
          "ExtAuth.TrustedSources" = "127.0.0.1/32";
          "ExtAuth.UserHeader" = "Remote-User";
        };
      };

      systemd.tmpfiles.rules = [
        "d /mnt/data/music 0775 media media -"
        "Z /var/lib/navidrome 0750 media media -"
      ];
    };
  };
}
