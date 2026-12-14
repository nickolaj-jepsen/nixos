{fpLib, ...}: {
  flake.modules.nixos.shelfmark = {
    config,
    lib,
    ...
  }: let
    cfg = config.fireproof.homelab;
    domain = "shelfmark.${cfg.domain}";
    port = 8084;
    library = "/mnt/data/books";
    audiobooks = "/mnt/data/audiobooks";
  in {
    config = lib.mkIf config.fireproof.homelab.enable {
      services.restic.backups.homelab.paths = [config.services.shelfmark.environment.CONFIG_DIR];

      services.nginx.virtualHosts."${domain}" = fpLib.mkVirtualHost {
        inherit port;
        websockets = true;
      };

      # Gate behind SSO: Shelfmark's own auth is unset until configured in-app.
      services.oauth2-proxy.nginx.virtualHosts."${domain}".allowed_groups = ["arr"];

      fireproof.homelab.dashboard.monitors.shelfmark = {
        title = "Shelfmark";
        url = "https://${domain}";
        checkUrl = "http://127.0.0.1:${toString port}";
        icon = "sh:calibre-web-automated-book-downloader";
        group = "downloads";
      };

      services.shelfmark = {
        enable = true;
        environment = {
          FLASK_HOST = "127.0.0.1";
          FLASK_PORT = port;
          INGEST_DIR = library;
          # Unset, audiobooks go to the ebook library. The template is the folder layout
          # Audiobookshelf reads author, series, number, year and title from.
          DESTINATION_AUDIOBOOK = audiobooks;
          FILE_ORGANIZATION_AUDIOBOOK = "organize";
          TEMPLATE_AUDIOBOOK_ORGANIZE = "{Author}/{Series}/{SeriesPosition - }{(Year) - }{Title}/{Title}{ - Part PartNumber}";
        };
      };

      systemd.services.shelfmark.unitConfig.RequiresMountsFor = ["/mnt/data"];
      # mergerfs honours only the primary gid, so media:media, not DynamicUser.
      systemd.services.shelfmark.serviceConfig = {
        DynamicUser = lib.mkForce false;
        User = "media";
        Group = "media";
        ReadWritePaths = [library audiobooks];
        PrivateUsers = lib.mkForce false;
        UMask = lib.mkForce "0022";
      };
    };
  };
}
