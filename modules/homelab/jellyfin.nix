{fpLib, ...}: {
  flake.modules.nixos.jellyfin = {
    config,
    lib,
    ...
  }: let
    cfg = config.fireproof.homelab;
    domain = "jellyfin.${cfg.domain}";
  in {
    config = lib.mkIf config.fireproof.homelab.enable {
      services.restic.backups.homelab.paths = [config.services.jellyfin.dataDir];

      fireproof.homelab.exposure.publicVhosts."${domain}" = "TV and mobile clients can't follow the SSO redirect; Jellyfin's own login";
      services.nginx.virtualHosts."${domain}" = fpLib.mkVirtualHost {
        port = 8096;
        websockets = true;
        extraConfig = ''
          proxy_buffering off;
        '';
      };

      fireproof.homelab.dashboard.monitors.jellyfin = {
        title = "Jellyfin";
        url = "https://${domain}";
        icon = "sh:jellyfin";
        group = "media";
      };

      # Grant the media user access to GPU devices for hardware transcoding
      users.users.media.extraGroups = ["video" "render"];

      systemd.services.jellyfin = {
        unitConfig.RequiresMountsFor = ["/mnt/data"];
        environment = {
          LIBVA_DRIVER_NAME = "nvidia";
          NVD_BACKEND = "direct";
        };
      };

      services.jellyfin = {
        enable = true;
        # No openFirewall: clients come in through nginx, so 8096 stays off the LAN and public IPv6.
        user = "media";
        group = "media";
      };
    };
  };
}
