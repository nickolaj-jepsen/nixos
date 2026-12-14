{fpLib, ...}: {
  # Kanidm, the identity provider behind every SSO login.
  flake.modules.nixos.sso-kanidm = {
    config,
    lib,
    pkgs,
    ...
  }: let
    rootDomain = config.fireproof.homelab.domain;
    # Passkeys are bound to `domain`: changing it later strands every one of them.
    idm = fpLib.kanidm rootDomain;
    idmDomain = idm.host;
    port = 8443;
    # Zitadel's instance name, kept when Kanidm replaced it.
    domainDisplayName = "Fireproof Auth";
    certDir = config.security.acme.certs.${idmDomain}.directory;

    # The values oauth2-proxy's allowed_groups checks, each with the Kanidm group that grants it.
    # The claim map below writes them into the `groups` claim.
    ssoGroups = {
      default = "homelab-users";
      arr = "homelab-arr";
      iot-admin = "homelab-iot-admin";
    };
    usedGroups = lib.unique (lib.concatMap (vhost:
      if vhost.allowed_groups == null
      then []
      else vhost.allowed_groups)
    (lib.attrValues config.services.oauth2-proxy.nginx.virtualHosts));
    unmapped = lib.subtractLists (lib.attrNames ssoGroups) usedGroups;
    # Apps map it to their own admin role, through a claim map of their client.
    adminGroup = "homelab-admins";

    fromEnv = config.fireproof.homelab.kanidm.clientSecretsFromEnv;
    fromEnvDir = "/run/kanidm-client-secrets";

    # The theme: kanidm-theme/override.css, behind the palette and font it reads.
    # Its own store path: a bare ./path would put the whole flake source in the closure.
    themeDir = builtins.path {
      path = ./kanidm-theme;
      name = "kanidm-theme";
    };
    inherit (config.fireproof.theme) colors font;
    themeFonts =
      pkgs.runCommand "kanidm-theme-fonts" {
        nativeBuildInputs = [(pkgs.python3.withPackages (p: [p.fonttools p.brotli]))];
      } ''
        mkdir $out
        # The Nerd Font files are about 3 MB each; Latin and arrows come to 20 KB.
        for weight in Regular Bold; do
          pyftsubset "${lib.replaceStrings ["Regular"] ["$weight"] font.regularFile}" \
            --unicodes='U+0000-00FF,U+0131,U+0152-0153,U+02C6,U+02DA,U+02DC,U+2000-206F,U+20AC,U+2122,U+2190-21FF,U+2212' \
            --layout-features='*' --flavor=woff2 --output-file="$out/$weight.woff2"
        done
      '';
    themeCss = pkgs.writeText "kanidm-override.css" ''
      ${lib.concatMapStrings (weight: ''
          @font-face {
            font-family: "${font.monoFamily}";
            src: url(/pkg/fireproof/${weight.file}.woff2) format("woff2");
            font-weight: ${toString weight.value};
            font-display: swap;
          }
        '') [
          {
            file = "Regular";
            value = 400;
          }
          {
            file = "Bold";
            value = 700;
          }
        ]}
      :root {
        --fp-font: "${font.monoFamily}";
      ${lib.concatStrings (lib.mapAttrsToList (name: hex: ''
          --fp-${name}: #${hex};
          --fp-${name}-rgb: ${fpLib.hexToRgb hex};
        '')
        colors)}}
      ${builtins.readFile "${themeDir}/override.css"}
    '';
    # Served in place of Kanidm's own files, which cache-busting keeps for a release.
    themeFile = file: {
      alias = file;
      extraConfig = "add_header Cache-Control no-cache;";
    };

    secret = name: description: {
      file = ./. + "/${name}.age";
      inherit description;
      issuer = "in-house";
      roll = "auto";
      generate = "{password}";
      owner = "kanidm";
      restartServices = ["kanidm"];
    };
  in {
    options.fireproof.homelab.kanidm.clientSecretsFromEnv = lib.mkOption {
      type = lib.types.attrsOf (lib.types.submodule {
        options = {
          secret = lib.mkOption {
            type = lib.types.str;
            description = "The age secret, an env file the app reads.";
          };
          variable = lib.mkOption {
            type = lib.types.str;
            description = "The variable in it that holds the client secret.";
          };
        };
      });
      default = {};
      description = ''
        Kanidm OAuth2 clients whose secret is one variable of the app's env file, so a
        single generated secret serves both ends: the client name, then where the value is.
      '';
    };

    config = lib.mkIf config.fireproof.homelab.enable {
      assertions = [
        {
          assertion = unmapped == [];
          message = "oauth2-proxy allowed_groups with no Kanidm group in sso/kanidm.nix ssoGroups: ${lib.concatStringsSep ", " unmapped}";
        }
      ];

      age.secrets =
        lib.mapAttrs secret {
          kanidm-admin = "Kanidm admin password; kanidm-domain-name logs in with it";
          kanidm-idm-admin = "Kanidm idm_admin password; provisioning logs in with it";
          kanidm-oauth2-proxy = "Client secret of oauth2-proxy's Kanidm OAuth2 client";
          kanidm-nextcloud = "Client secret of Nextcloud's Kanidm OAuth2 client; nextcloud-sociallogin copies it into Nextcloud";
        }
        # The env files of clientSecretsFromEnv, read by kanidm-client-secrets below.
        // lib.mapAttrs' (_: from: lib.nameValuePair from.secret {restartServices = ["kanidm"];}) fromEnv;

      fireproof.homelab.exposure.publicVhosts."${idmDomain}" = "Kanidm, the identity provider every SSO login lands on";
      services.nginx.virtualHosts."${idmDomain}" =
        lib.recursiveUpdate (fpLib.mkVirtualHost {
          inherit port;
          extraLocations =
            {
              "= /pkg/override.css" = themeFile themeCss;
              "^~ /pkg/fireproof/" = themeFile "${themeFonts}/";
              # Login page and navbar logos, then the favicons.
              "= /pkg/img/logo-square.svg" = themeFile "${themeDir}/logo.svg";
              "= /pkg/img/logo.svg" = themeFile "${themeDir}/logo.svg";
            }
            // lib.genAttrs (map (name: "= /pkg/img/${name}.png") ["favicon" "logo-180" "logo-192" "logo-256"])
            (_: themeFile "${themeDir}/icon.png");
        }) {
          # Kanidm serves TLS only; nginx does not verify the upstream certificate by default.
          locations."/".proxyPass = "https://127.0.0.1:${toString port}";
        };

      # Kanidm reads nginx's certificate for this name, through a group of its own
      # so it cannot read the other vhosts' keys.
      users.groups.idm-tls = {};
      users.users.nginx.extraGroups = ["idm-tls"];
      users.users.kanidm.extraGroups = ["idm-tls"];
      security.acme.certs.${idmDomain} = {
        group = "idm-tls";
        reloadServices = ["kanidm"];
      };
      # acme-<domain> puts a placeholder certificate in place until the real one arrives.
      systemd.services.kanidm = {
        wants = ["acme-${idmDomain}.service"];
        after = ["acme-${idmDomain}.service"];
      };

      # The domain's display name heads the login page and names the passkey in Bitwarden
      # (the WebAuthn relying party), so it must be set before one is enrolled. Neither
      # provisioning nor entry management may write it, and kanidmd reads it only at start.
      systemd.services.kanidm-domain-name = {
        description = "Set the Kanidm domain display name";
        wantedBy = ["kanidm.service"];
        after = ["kanidm.service"];
        partOf = ["kanidm.service"];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        path = [pkgs.curl pkgs.gawk pkgs.jq];
        script = let
          url = "https://localhost:${toString port}";
        in ''
          want=${lib.escapeShellArg domainDisplayName}
          cookies=$(mktemp)
          trap 'rm -f "$cookies"' EXIT
          auth() { curl -sSfk -c "$cookies" -b "$cookies" -H 'content-type: application/json' "$@" ${url}/v1/auth; }
          session=$(auth -D - -o /dev/null -d '{"step":{"init2":{"username":"admin","issue":"token"}}}' \
            | tr -d '\r' | awk 'tolower($1) == "x-kanidm-auth-session-id:" { print $2 }')
          auth -H "x-kanidm-auth-session-id: $session" -o /dev/null -d '{"step":{"begin":"password"}}'
          token=$(jq -n --rawfile pw ${config.age.secrets.kanidm-admin.path} '{step: {cred: {password: ($pw | rtrimstr("\n"))}}}' \
            | auth -H "x-kanidm-auth-session-id: $session" -d @- | jq -er .state.success)

          have=$(curl -sSfk -H "authorization: Bearer $token" ${url}/v1/domain | jq -r '.[0].attrs.domain_display_name[0] // empty')
          [ "$have" = "$want" ] && exit 0
          jq -n --arg name "$want" '[$name]' \
            | curl -sSfk -o /dev/null -X PUT -H "authorization: Bearer $token" -H 'content-type: application/json' -d @- \
              ${url}/v1/domain/_attr/domain_display_name
          echo "display name set to $want; restarting kanidm to load it"
          systemctl restart --no-block kanidm.service
        '';
      };

      # Kanidm wants the bare value in a file; the apps of clientSecretsFromEnv keep it in env files.
      systemd.services.kanidm-client-secrets = lib.mkIf (fromEnv != {}) {
        description = "Copy Kanidm client secrets out of the apps' env files";
        requiredBy = ["kanidm.service"];
        before = ["kanidm.service"];
        partOf = ["kanidm.service"];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          RuntimeDirectory = baseNameOf fromEnvDir;
        };
        script = lib.concatStrings (lib.mapAttrsToList (client: from: ''
            value=$(sed -n 's/^${from.variable}=//p' ${config.age.secrets.${from.secret}.path})
            [ -n "$value" ] || { echo "${from.secret} has no ${from.variable}" >&2; exit 1; }
            printf %s "$value" | install -m 0400 -o kanidm /dev/stdin ${fromEnvDir}/${client}
          '')
          fromEnv);
      };

      fireproof.homelab.dashboard.monitors.kanidm = {
        title = "Kanidm";
        url = "https://${idmDomain}";
        checkUrl = "https://${idmDomain}/status";
        icon = "sh:kanidm";
        group = "infra";
      };

      services.restic.backups.homelab.paths = [config.services.kanidm.server.settings.online_backup.path];

      services.kanidm = {
        # Upgrade one minor version at a time; nixpkgs drops old ones quickly.
        package = pkgs.kanidmWithSecretProvisioning_1_12;
        server.enable = true;
        server.settings = {
          domain = idmDomain;
          inherit (idm) origin;
          bindaddress = "127.0.0.1:${toString port}";
          tls_chain = "${certDir}/fullchain.pem";
          tls_key = "${certDir}/key.pem";
          http_client_address_info."x-forward-for" = ["127.0.0.1" "::1"];
          online_backup.versions = 7;
        };

        # Credentials are not provisioned: enrol a passkey (kept in Bitwarden) or a
        # password with TOTP through `kanidm person credential create-reset-token nickolaj`,
        # signed in as idm_admin. Account policy is not provisionable either: homelab-users
        # is set by hand to `kanidm group account-policy credential-type-minimum homelab-users mfa`.
        # Never `attested_passkey`: Bitwarden passkeys carry no attestation.
        provision = {
          enable = true;
          idmAdminPasswordFile = config.age.secrets.kanidm-idm-admin.path;
          adminPasswordFile = config.age.secrets.kanidm-admin.path;

          persons.nickolaj = {
            displayName = "Nickolaj Jepsen";
            mailAddresses = ["nickolaj1177@gmail.com"];
            groups = lib.attrValues ssoGroups ++ [adminGroup];
          };
          groups = lib.genAttrs (lib.attrValues ssoGroups ++ [adminGroup]) (_: {});
          # The apps declare their own clients, beside their other settings.
          systems.oauth2 =
            lib.mapAttrs (client: _: {basicSecretFile = "${fromEnvDir}/${client}";}) fromEnv
            // {
              oauth2-proxy = {
                displayName = "Homelab sites";
                originUrl = "https://oauth2-proxy.${rootDomain}/oauth2/callback";
                originLanding = "https://glance.${rootDomain}";
                basicSecretFile = config.age.secrets.kanidm-oauth2-proxy.path;
                preferShortUsername = true;
                # Without a scope map a group's members get no token at all.
                scopeMaps = lib.genAttrs (lib.attrValues ssoGroups) (_: ["openid" "email" "profile"]);
                # oauth2-proxy must not request the `groups` scope: Kanidm then overwrites
                # this claim with group UUIDs and SPNs.
                claimMaps.groups.valuesByGroup = lib.mapAttrs' (value: group: lib.nameValuePair group [value]) ssoGroups;
              };
            };
        };
      };
    };
  };
}
