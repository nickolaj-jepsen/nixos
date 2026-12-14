{fpLib, ...}: {
  flake.modules.nixos.nextcloud = {
    config,
    lib,
    pkgs,
    ...
  }: let
    cfg = config.fireproof.homelab;
    host = "nextcloud.${cfg.domain}";
    # user_oidc keys its provider on this name and labels the login button with it:
    # another name adds a second provider beside the old one.
    provider = "Fireproof Auth";
    issuer = (fpLib.kanidm cfg.domain).issuer "nextcloud";
    # The Kanidm person behind each Nextcloud account. The accounts are older than
    # Kanidm, and a Nextcloud user id cannot be changed.
    accounts.nickolaj = "nickolaj1177";
    uidGroup = uid: "nextcloud-${uid}";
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
          # Kanidm signs in the accounts that exist; it never makes one.
          settings.user_oidc.disable_account_creation = true;
          extraApps = {
            inherit (config.services.nextcloud.package.packages.apps) user_oidc;
          };
        };
      };

      age.secrets.kanidm-nextcloud.restartServices = ["nextcloud-user-oidc"];
      services.kanidm.provision = {
        # Kanidm has no claim of one person's own, so each account gets a group of one,
        # and the client a claim that names the account to that group.
        groups = lib.mapAttrs' (person: uid: lib.nameValuePair (uidGroup uid) {members = [person];}) accounts;
        systems.oauth2.nextcloud = {
          displayName = "Nextcloud";
          imageFile = fpLib.selfhstIcon pkgs "nextcloud" "sha256-8ZNJz9BP3ZZpALby+JYRWNzUpl/VTMMgP2ZtzIWSckA=";
          originUrl = "https://${host}/apps/user_oidc/code";
          originLanding = "https://${host}";
          basicSecretFile = config.age.secrets.kanidm-nextcloud.path;
          scopeMaps.homelab-users = ["openid" "email" "profile"];
          claimMaps = {
            # Not the `groups` scope: Kanidm then overwrites this claim with group UUIDs and SPNs.
            groups.valuesByGroup = {
              homelab-users = ["nextcloud"];
              homelab-admins = ["admin"];
            };
            # One value, so the claim is a string and not a list.
            nextcloud_uid = {
              joinType = "ssv";
              valuesByGroup = lib.mapAttrs' (_: uid: lib.nameValuePair (uidGroup uid) [uid]) accounts;
            };
          };
        };
      };

      # user_oidc keeps its provider in the database; occ writes it, the client secret from a file.
      systemd.services.nextcloud-user-oidc = let
        nc = config.services.nextcloud;
        # occ's PHP, with the extensions the module adds (Redis for the cache); nc.phpPackage has none.
        php = config.services.phpfpm.pools.nextcloud.phpPackage;
      in {
        description = "Point Nextcloud's user_oidc at Kanidm";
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
        # unique-uid off: the account is the claim's value as it stands, not a hash of it,
        # so it matches the existing one. Only the two groups Kanidm names are synced.
        script = ''
          ${php}/bin/php occ user_oidc:provider ${lib.escapeShellArg provider} \
            --clientid=nextcloud \
            --clientsecret-file="$CREDENTIALS_DIRECTORY/secret" \
            --discoveryuri=${issuer}/.well-known/openid-configuration \
            --scope='openid email profile' \
            --unique-uid=0 \
            --mapping-uid=nextcloud_uid \
            --group-provisioning=1 \
            --mapping-groups=groups \
            --group-whitelist-regex='^(admin|nextcloud)$'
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
