{fpLib, ...}: {
  flake.modules.nixos.shelfmark = {
    config,
    lib,
    pkgs,
    ...
  }: let
    cfg = config.fireproof.homelab;
    domain = "shelfmark.${cfg.domain}";
    port = 8084;
    library = "/mnt/data/books";
    audiobooks = "/mnt/data/audiobooks";
    # SABnzbd's 640 files keep their mode when imported, and Grimmory reads the library as "other".
    makeReadable = pkgs.writeShellScript "shelfmark-make-readable" ''
      exec ${pkgs.coreutils}/bin/chmod -R a+rX -- "$1"
    '';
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

      # Shelfmark's nixpkgs wrapper forces the external bypasser. OceanofPDF sits
      # behind Cloudflare and its turnstile takes ~75-80s, so the default 60s
      # timeout always loses the challenge. Loopback only; openFirewall stays off.
      services.flaresolverr.enable = true;

      services.shelfmark = {
        enable = true;
        environment = {
          FLASK_HOST = "127.0.0.1";
          # Anna's Archive shut down 2026-12-16. OceanofPDF is the only remaining
          # direct-download provider that searches on its own; empty AA mirrors
          # disable the dead provider instead of querying it first. ENV wins over
          # /var/lib/shelfmark/plugins/*.json, so this survives a wiped config dir.
          DIRECT_DOWNLOAD_ENABLED = "true";
          AA_MIRROR_URLS = "";
          OCEANOFPDF_MIRROR_URLS = "https://oceanofpdf.com";
          # OrderableListField parses env as JSON, not CSV, and a saved list
          # without an oceanofpdf entry counts as off.
          SOURCE_PRIORITY = ''[{"id": "aa-slow-nowait", "enabled": true}, {"id": "aa-slow-wait", "enabled": true}, {"id": "welib", "enabled": true}, {"id": "zlib", "enabled": true}, {"id": "oceanofpdf", "enabled": true}]'';
          USING_EXTERNAL_BYPASSER = "true";
          EXT_BYPASSER_URL = "http://127.0.0.1:8191";
          EXT_BYPASSER_TIMEOUT = "120000";
          FLASK_PORT = port;
          INGEST_DIR = library;
          # Unset, audiobooks go to the ebook library. The template is the folder layout
          # Audiobookshelf reads author, series, number, year and title from.
          DESTINATION_AUDIOBOOK = audiobooks;
          FILE_ORGANIZATION_AUDIOBOOK = "organize";
          TEMPLATE_AUDIOBOOK_ORGANIZE = "{Author}/{Series}/{SeriesPosition - }{(Year) - }{Title}/{Title}{ - Part PartNumber}";
          # Loopback: the public vhost answers API calls with the SSO redirect.
          PROWLARR_URL = "http://127.0.0.1:${toString config.services.prowlarr.settings.server.port}";
          # Empty searches every enabled indexer, so ids can't go stale when Prowlarr changes.
          PROWLARR_INDEXERS = "";
          CUSTOM_SCRIPT = "${makeReadable}";
        };
      };

      # The category Shelfmark files its jobs under.
      services.sabnzbd.settings.categories.books = {
        name = "books";
        order = 0;
        pp = "";
        script = "Default";
        dir = "";
        newzbin = "";
        priority = -100;
      };

      systemd.services.shelfmark.unitConfig.RequiresMountsFor = ["/mnt/data"];
      # mergerfs honours only the primary gid, so media:media, not DynamicUser.
      systemd.services.shelfmark.serviceConfig = {
        DynamicUser = lib.mkForce false;
        User = "media";
        Group = "media";
        # SABnzbd's complete_dir: Shelfmark deletes a job there once it is imported.
        ReadWritePaths = [library audiobooks "/mnt/data/complete"];
        PrivateUsers = lib.mkForce false;
        UMask = lib.mkForce "0022";
      };
    };
  };
}
