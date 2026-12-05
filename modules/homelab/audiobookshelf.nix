{fpLib, ...}: {
  flake.modules.nixos.audiobookshelf = {
    config,
    lib,
    ...
  }: let
    cfg = config.fireproof.homelab;
    domain = "audiobookshelf.${cfg.domain}";
    port = 8234;
  in {
    config = lib.mkIf config.fireproof.homelab.enable {
      systemd.services.audiobookshelf.unitConfig.RequiresMountsFor = ["/mnt/data"];

      services.restic.backups.homelab.paths = ["/var/lib/audiobookshelf"];

      services.oauth2-proxy.nginx.virtualHosts."${domain}".allowed_groups = ["default"];

      services.nginx.virtualHosts."${domain}" = fpLib.mkVirtualHost {
        inherit port;
        websockets = true;
      };

      fireproof.homelab.dashboard.monitors.audiobookshelf = {
        title = "Audiobookshelf";
        url = "https://${domain}";
        checkUrl = "http://127.0.0.1:${toString port}/healthcheck";
        icon = "sh:audiobookshelf";
        group = "media";
      };

      services.audiobookshelf = {
        enable = true;
        inherit port;
        # All interfaces for the mobile app on the tailnet (http://homelab:8234); the firewall
        # keeps the port off every other interface.
        host = "0.0.0.0";
        user = "media";
        group = "media";
      };

      # Create the audiobook, ebook, and podcast directories
      systemd.tmpfiles.rules = [
        "d /mnt/data/audiobooks 0775 media media -"
        "d /mnt/data/books 0775 media media -"
        "d /mnt/data/podcasts 0775 media media -"
      ];
    };
  };
}
