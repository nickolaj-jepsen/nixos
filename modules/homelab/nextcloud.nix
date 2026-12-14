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

      # sociallogin keeps its providers, client secret included, in the database.
      systemd.services.nextcloud-sociallogin = {
        description = "Point Nextcloud's sociallogin at Kanidm";
        wantedBy = ["multi-user.target"];
        after = ["nextcloud-setup.service"];
        requires = ["nextcloud-setup.service"];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        path = [config.services.nextcloud.occ pkgs.jq];
        # Through stdin, so the secret never shows in a process list. custom_providers is an
        # object, not a JSON string: sociallogin stores it typed as an array, and import refuses a type change.
        script = ''
          jq -n --rawfile secret ${config.age.secrets.kanidm-nextcloud.path} '{apps: {sociallogin: {custom_providers: {custom_oidc: [{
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
          }]}}}}' | nextcloud-occ config:import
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
