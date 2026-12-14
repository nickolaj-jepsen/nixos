{fpLib, ...}: {
  flake.modules.nixos.audiobookshelf = {
    config,
    lib,
    pkgs,
    ...
  }: let
    cfg = config.fireproof.homelab;
    domain = "audiobookshelf.${cfg.domain}";
    port = 8234;
    idm = fpLib.kanidm cfg.domain;
    issuer = idm.issuer "audiobookshelf";
    # Audiobookshelf's own names for what its "Auto-populate" and form fill in.
    oidcSettings = pkgs.writeText "audiobookshelf-oidc.json" (builtins.toJSON {
      authActiveAuthMethods = ["local" "openid"];
      authOpenIDIssuerURL = issuer;
      authOpenIDAuthorizationURL = "${idm.origin}/ui/oauth2";
      authOpenIDTokenURL = "${idm.origin}/oauth2/token";
      authOpenIDUserInfoURL = "${issuer}/userinfo";
      authOpenIDJwksURL = "${issuer}/public_key.jwk";
      authOpenIDClientID = "audiobookshelf";
      authOpenIDTokenSigningAlgorithm = "ES256";
      authOpenIDButtonText = "Login with Fireproof Auth";
      authOpenIDMatchExistingBy = "username";
      authOpenIDAutoLaunch = false;
      authOpenIDAutoRegister = false;
      # Empty, not unset: the redirect is this in front of /auth/openid/callback, and the
      # UI's default of /audiobookshelf is not a redirect the Kanidm client allows.
      authOpenIDSubfolderForRedirectURLs = "";
    });
  in {
    config = lib.mkIf config.fireproof.homelab.enable {
      systemd.services.audiobookshelf = {
        unitConfig.RequiresMountsFor = ["/mnt/data"];
        serviceConfig.LoadCredential = "oidc-secret:${config.age.secrets.kanidm-audiobookshelf.path}";
        # Audiobookshelf keeps its OIDC settings in its database and offers no way to set
        # them but its UI, so they are merged into that row before each start. What the UI
        # saves under Settings > Authentication lasts until the next restart. A new install
        # has no database until its first start: restart it once.
        preStart = ''
          db=/var/lib/${config.services.audiobookshelf.dataDir}/config/absdatabase.sqlite
          [ -e "$db" ] || exit 0
          # readfile() gives NULL for a file it cannot read, and a NULL patch would blank
          # every setting: the row is written only when both files were read.
          changed=$(${lib.getExe pkgs.sqlite} "$db" "
            WITH new(patch) AS (
              SELECT json_set(settings, '\$.authOpenIDClientSecret', secret)
              FROM (SELECT
                CAST(readfile('${oidcSettings}') AS TEXT) AS settings,
                rtrim(CAST(readfile('$CREDENTIALS_DIRECTORY/oidc-secret') AS TEXT), char(10)) AS secret)
              WHERE json_valid(settings) AND secret <> ''')
            UPDATE settings SET value = json_patch(value, (SELECT patch FROM new))
            WHERE key = 'server-settings' AND json_valid(value) AND (SELECT patch FROM new) IS NOT NULL;
            SELECT changes();")
          if [ "$changed" != 1 ]; then
            echo "The OIDC settings were not written to $db" >&2
            exit 1
          fi
        '';
      };

      services.restic.backups.homelab.paths = ["/var/lib/audiobookshelf"];

      age.secrets.kanidm-audiobookshelf.restartServices = ["audiobookshelf"];
      # The mobile app signs in this way only on a public URL, which the gate below is not.
      services.kanidm.provision.systems.oauth2.audiobookshelf = {
        displayName = "Audiobookshelf";
        basicSecretFile = config.age.secrets.kanidm-audiobookshelf.path;
        imageFile = fpLib.selfhstIcon pkgs "audiobookshelf" "sha256-l3f2AWAnMgPnPvt6R3NN5At6V3TQdAdgBIhbAT70FGY=";
        originUrl = [
          "https://${domain}/auth/openid/callback"
          "https://${domain}/auth/openid/mobile-redirect"
        ];
        originLanding = "https://${domain}";
        # Matched on preferred_username: "nickolaj", not "nickolaj@idm.…".
        preferShortUsername = true;
        scopeMaps.homelab-users = ["openid" "email" "profile"];
      };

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
