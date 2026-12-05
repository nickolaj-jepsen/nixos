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

      fireproof.homelab.exposure.publicVhosts."${domain}" = "mobile apps sign in with Audiobookshelf's own accounts";
      services.nginx.virtualHosts."${domain}" = fpLib.mkVirtualHost {
        inherit port;
        websockets = true;
      };

      fireproof.homelab.dashboard.monitors.audiobookshelf = {
        title = "Audiobookshelf";
        url = "https://${domain}";
        icon = "sh:audiobookshelf";
        group = "media";
      };

      services.audiobookshelf = {
        enable = true;
        inherit port;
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
