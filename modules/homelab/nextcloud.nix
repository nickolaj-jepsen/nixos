{
  flake.modules.nixos.nextcloud = {
    config,
    lib,
    pkgs,
    ...
  }: let
    cfg = config.fireproof.homelab;
    host = "nextcloud.${cfg.domain}";
    # sociallogin names the callback, and each account's link, after it: renaming it unlinks everyone.
    provider = "kanidm";
    issuer = "https://idm.${cfg.domain}/oauth2/openid/nextcloud";
  in {
    config = lib.mkIf config.fireproof.homelab.enable {
      fireproof.homelab.dashboard.monitors.nextcloud = {
        title = "Nextcloud";
        url = "https://${config.services.nextcloud.hostName}";
        icon = "sh:nextcloud";
        group = "home";
      };

      fireproof.homelab.exposure.publicVhosts.${config.services.nextcloud.hostName} = "sync clients and DAV can't follow the SSO redirect; Nextcloud's own login";

      services = {
        restic.backups.homelab.paths = [config.services.nextcloud.home];

        nginx.virtualHosts.${config.services.nextcloud.hostName} = {
          forceSSL = true;
          enableACME = true;
          # oauth2-proxy's session cookie is not for the apps: see fpLib.mkVirtualHost.
          locations."~ \\.php(?:$|/)".extraConfig = "fastcgi_param HTTP_COOKIE $sso_stripped_cookie if_not_empty;";
        };

        nextcloud = {
          package = pkgs.nextcloud33;
          enable = true;
          https = true;
          database.createLocally = true;
          hostName = host;
          config = {
            dbtype = "pgsql";
          };
          # Hour in UTC: heavy background jobs run 01:00-05:00 instead of whenever cron fires.
          settings.maintenance_window_start = 1;
          extraApps = {
            inherit (config.services.nextcloud.package.packages.apps) sociallogin;
          };
        };
      };

      age.secrets.kanidm-nextcloud.restartServices = ["nextcloud-sociallogin"];
      services.kanidm.provision.systems.oauth2.nextcloud = {
        displayName = "Nextcloud";
        originUrl = "https://${host}/apps/sociallogin/custom_oidc/${provider}";
        originLanding = "https://${host}";
        basicSecretFile = config.age.secrets.kanidm-nextcloud.path;
        # sociallogin 6.7 sends no code_challenge.
        allowInsecureClientDisablePkce = true;
        scopeMaps.homelab-users = ["openid" "email" "profile"];
        # Not the `groups` scope: Kanidm then overwrites this claim with group UUIDs and SPNs.
        claimMaps.groups.valuesByGroup = {
          homelab-users = ["nextcloud"];
          homelab-admins = ["admin"];
        };
      };

      # sociallogin keeps its providers, client secret included, in the database, as a typed
      # sensitive array: occ config:import only writes strings, and config:app:set would put
      # the secret on a command line. So the JSON goes through stdin to the app's own setter.
      systemd.services.nextcloud-sociallogin = let
        nc = config.services.nextcloud;
        # occ's PHP, with the extensions the module adds (Redis for the cache); nc.phpPackage has none.
        php = config.services.phpfpm.pools.nextcloud.phpPackage;
        setProviders = pkgs.writeText "set-sociallogin-providers.php" ''
          <?php
          require_once 'lib/base.php';
          $providers = json_decode(stream_get_contents(STDIN), true, 512, JSON_THROW_ON_ERROR);
          \OCP\Server::get(\OCP\IAppConfig::class)->setValueArray('sociallogin', 'custom_providers', $providers, false, true);
        '';
      in {
        description = "Point Nextcloud's sociallogin at Kanidm";
        wantedBy = ["multi-user.target"];
        after = ["nextcloud-setup.service"];
        requires = ["nextcloud-setup.service"];
        environment.NEXTCLOUD_CONFIG_DIR = "${nc.datadir}/config";
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          User = "nextcloud";
          WorkingDirectory = nc.finalPackage;
          LoadCredential = "secret:${config.age.secrets.kanidm-nextcloud.path}";
        };
        path = [pkgs.jq];
        script = ''
          jq -n --rawfile secret "$CREDENTIALS_DIRECTORY/secret" '{custom_oidc: [{
            name: "${provider}",
            title: "Fireproof Auth",
            authorizeUrl: "https://idm.${cfg.domain}/ui/oauth2",
            tokenUrl: "https://idm.${cfg.domain}/oauth2/token",
            userInfoUrl: "${issuer}/userinfo",
            logoutUrl: "",
            clientId: "nextcloud",
            clientSecret: ($secret | rtrimstr("\n")),
            scope: "openid profile email",
            displayNameClaim: "name",
            groupsClaim: "groups",
            groupMapping: {admin: "admin", nextcloud: "nextcloud"},
            defaultGroup: "",
            style: ""
          }]}' | ${php}/bin/php ${setProviders}
        '';
      };

      # Daily healthcheck → #sys-info: catches the classic silent Nextcloud failures
      # (background cron stopped; error-level setup checks) that no host metric
      # reveals. Posts only when something is wrong; warnings stay in the admin page.
      systemd.services.nextcloud-healthcheck = {
        description = "Nextcloud cron/setup healthcheck → Discord";
        after = ["phpfpm-nextcloud.service"];
        serviceConfig = {
          Type = "oneshot";
          EnvironmentFile = config.age.secrets.discord-webhook-sys-info.path;
          ExecStart = lib.getExe (pkgs.writeShellApplication {
            name = "nextcloud-healthcheck";
            runtimeInputs = [config.services.nextcloud.occ pkgs.jq pkgs.curl pkgs.coreutils];
            text = ''
              problems=""
              now=$(date +%s)
              lastcron=$(nextcloud-occ config:app:get core lastcron 2>/dev/null | tr -dc '0-9' || true)
              [ -n "$lastcron" ] || lastcron=0
              if [ "$lastcron" -gt 0 ] && [ "$((now - lastcron))" -gt 3600 ]; then
                problems="$problems cron has not run in $(( (now - lastcron) / 60 )) min;"
              fi
              # The exit code is non-zero for mere warnings, so filter on severity instead.
              checks=$(nextcloud-occ setupchecks --output=json 2>/dev/null || true)
              if errors=$(printf '%s' "$checks" | jq -er '[.[][] | select(.severity == "error") | .name] | join(", ")'); then
                [ -z "$errors" ] || problems="$problems setup check errors: $errors;"
              else
                problems="$problems occ setupchecks returned no usable output;"
              fi
              if [ -n "$problems" ]; then
                jq -nc --arg c "Nextcloud healthcheck:$problems" '{content: $c}' \
                  | curl -fsS -H 'Content-Type: application/json' -d @- "$DISCORD_WEBHOOK_SYS_INFO" >/dev/null
              fi
            '';
          });
        };
      };
      systemd.timers.nextcloud-healthcheck = {
        wantedBy = ["timers.target"];
        timerConfig = {
          OnCalendar = "daily";
          Persistent = true;
        };
      };
    };
  };
}
