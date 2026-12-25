# Tranquil PDS: the AT Protocol server that holds both of the user's accounts (repos,
# blobs, signing keys): fireproof.website (the Tangled one) and nickolaj.fireproof.website.
# Handles are verified by `_atproto` TXT records in Cloudflare; the PDS itself answers
# on pds.fireproof.website. Losing /var/lib/tranquil-pds, the database or MASTER_KEY
# loses the accounts.
{
  fpLib,
  inputs,
  ...
}: {
  flake.homelabModules.pds = {
    config,
    lib,
    pkgs,
    ...
  }: let
    cfg = config.fireproof.homelab;
    domain = "pds.fireproof.website";
    # 3000, the default, is bm-cms's.
    port = 3010;
    db = config.services.tranquil-pds.user;
  in {
    imports = [inputs.tranquil.nixosModules.default];

    config = lib.mkIf (cfg.enable && cfg.pds.enable) {
      age.secrets.tranquil-env = {
        file = ./tranquil-env.age;
        description = "Tranquil PDS JWT_SECRET, DPOP_SECRET and MASTER_KEY";
        issuer = "in-house (openssl rand -base64 48)";
        roll = "manual";
        # MASTER_KEY encrypts the accounts' signing keys at rest.
        flags = ["stateful"];
        restartServices = ["tranquil-pds"];
      };
      age.secrets.tranquil-oidc = {
        file = ./tranquil-oidc.age;
        description = "Tranquil PDS SSO_OIDC_CLIENT_ID and SSO_OIDC_CLIENT_SECRET for its Kanidm client";
        issuer = "in-house";
        roll = "auto";
        generate = "SSO_OIDC_CLIENT_ID=tranquil-pds\nSSO_OIDC_CLIENT_SECRET={password}\n";
        restartServices = ["tranquil-pds"];
      };
      fireproof.homelab.kanidm.clientSecretsFromEnv.tranquil-pds = {
        secret = "tranquil-oidc";
        variable = "SSO_OIDC_CLIENT_SECRET";
      };
      services.kanidm.provision.systems.oauth2.tranquil-pds = {
        displayName = "Tranquil PDS";
        imageFile = fpLib.selfhstIcon pkgs "bluesky" "sha256-VfXUAg68ty4ZwDyTrY3C6WxIwYtfP8z/qNtijPBZdzU=";
        originUrl = "https://${domain}/oauth/sso/callback";
        originLanding = "https://${domain}";
        scopeMaps.homelab-users = ["openid" "email" "profile"];
      };

      services.postgresql = fpLib.mkPostgresDB {name = db;};

      services.tranquil-pds = {
        enable = true;
        environmentFiles = [
          config.age.secrets.tranquil-env.path
          config.age.secrets.tranquil-oidc.path
        ];
        settings = {
          server = {
            hostname = domain;
            host = "127.0.0.1";
            inherit port;
            # An account without a verified address is refused login and every record write.
            # Codes for an unverified address are not even queued; verify it before dropping this.
            disable_account_verification_gate = true;
            invite_code_required = true;
          };
          database.url = "postgresql:///${db}?host=/run/postgresql";
          # Setting from_address is what turns mail on.
          email = {
            from_address = cfg.mail.sender;
            smarthost = {
              host = "127.0.0.1";
              port = 25;
              tls = "none";
            };
          };
          # Tranquil's default relays, plus Tangled's index: tangled.org reads accounts from
          # it and does not follow the others, so without it the timeline fails to load.
          firehose.crawlers = [
            "https://relay.fire.hose.cam"
            "https://relay3.fr.hose.cam"
            "https://bsky.network"
            "https://northamerica.firehose.network"
            "https://europe.firehose.network"
            "https://asia.firehose.network"
            "https://atproto.africa"
            "https://relay.upcloud.world"
            "https://index.tangled.network"
          ];
          sso.oidc = {
            issuer = (fpLib.kanidm cfg.domain).issuer "tranquil-pds";
            display_name = "Fireproof Auth";
          };
        };
      };

      systemd.services.tranquil-pds = {
        requires = ["postgresql.target"];
        after = ["postgresql.target"];
        # Not in settings: the build-time validation would then demand client_id and
        # client_secret, which only exist in the tranquil-oidc file. Env beats the TOML.
        environment.SSO_OIDC_ENABLED = "true";
        # The upstream module writes settings to /etc but never restarts on a change.
        restartTriggers = [config.environment.etc."tranquil-pds/config.toml".source];
      };

      fireproof.homelab.exposure.publicVhosts.${domain} = "AT Protocol PDS: relays, app views and other PDSes fetch the repo and blobs; it authenticates writes itself";
      services.nginx.virtualHosts.${domain} = fpLib.mkVirtualHost {
        inherit port;
        websockets = true;
        # Blobs are up to 10 GiB; subscribeRepos firehose connections stay open for good.
        extraConfig = ''
          client_max_body_size 10G;
          proxy_request_buffering off;
          proxy_read_timeout 1d;
          proxy_send_timeout 1d;
        '';
      };

      fireproof.homelab.dashboard.monitors.pds = {
        title = "PDS";
        url = "https://${domain}/xrpc/_health";
        icon = "mdi:account-key";
        group = "infra";
      };

      # Blobs; the database is in the nightly pg_dumpall.
      services.restic.backups.homelab.paths = [config.services.tranquil-pds.dataDir];
    };
  };
}
