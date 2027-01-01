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

    # What provisioning has no option for; kanidm-settings applies it with the CLI.
    # Never `attested_passkey`: Bitwarden passkeys carry no attestation.
    accountPolicy.${ssoGroups.default}.credential-type-minimum = "mfa";
    # They administer Kanidm as themselves, after a re-auth: idm_admin is for recovery.
    admins = ["nickolaj"];
    # A public client cannot skip the consent prompt.
    confidentialClients = lib.attrNames (lib.filterAttrs (_: client: client.present && !client.public) config.services.kanidm.provision.systems.oauth2);

    fromEnv = config.fireproof.homelab.kanidm.clientSecretsFromEnv;
    fromEnvDir = "/run/kanidm-client-secrets";

    # The theme: kanidm-theme/override.css, behind the roles and font it reads.
    # Its own store path: a bare ./path would put the whole flake source in the closure.
    themeDir = builtins.path {
      path = ./kanidm-theme;
      name = "kanidm-theme";
    };
    inherit (config.fireproof.theme) colors roles font;
    # textOnAccent becomes --fp-text-on-accent, the name it has in the design system's own CSS.
    kebab = lib.replaceStrings lib.upperChars (map (c: "-${c}") lib.lowerChars);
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
          --fp-${kebab name}: #${hex};
          --fp-${kebab name}-rgb: ${fpLib.hexToRgb hex};
        '')
        (roles // {inherit (colors) black;}))}}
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
          kanidm-admin = "Kanidm admin password; kanidm-settings logs in with it";
          kanidm-idm-admin = "Kanidm idm_admin password; provisioning and kanidm-settings log in with it";
          kanidm-oauth2-proxy = "Client secret of oauth2-proxy's Kanidm OAuth2 client";
          kanidm-nextcloud = "Client secret of Nextcloud's Kanidm OAuth2 client; nextcloud-user-oidc copies it into Nextcloud";
          kanidm-audiobookshelf = "Client secret of Audiobookshelf's Kanidm OAuth2 client; Audiobookshelf's unit copies it into its database";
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

      # The settings provisioning has no option for, applied after each start. Entry
      # management is no way in: 1.12 drops a write to the domain or a built-in group
      # without an error.
      systemd.services.kanidm-settings = {
        description = "Apply the Kanidm settings provisioning cannot";
        wantedBy = ["kanidm.service"];
        # A switch starts this one first, and `after` alone does not wait for a start not yet queued.
        requires = ["kanidm.service"];
        after = ["kanidm.service"];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        path = [config.services.kanidm.package pkgs.gnugrep pkgs.gnused];
        environment = {
          KANIDM_URL = "https://localhost:${toString port}";
          # Loopback, and the certificate names ${idmDomain}: a placeholder until the first ACME run.
          KANIDM_SKIP_HOSTNAME_VERIFICATION = "true";
          KANIDM_ACCEPT_INVALID_CERTS = "true";
        };
        script = ''
          HOME=$(mktemp -d)
          trap 'rm -rf "$HOME"' EXIT
          export HOME KANIDM_TOKEN_CACHE_PATH="$HOME/tokens"
          # Each call warns four times that it does not verify the certificate.
          kanidm() { command kanidm "$@" 2> >(grep -v WARN >&2); }
          # Only these two accounts sign in with a bare password, read from the environment.
          login() { KANIDM_PASSWORD=$(< "$2") kanidm login -D "$1"; }
          login idm_admin ${config.age.secrets.kanidm-idm-admin.path}
          login admin ${config.age.secrets.kanidm-admin.path}

          ${lib.concatStrings (lib.mapAttrsToList (group: policy: ''
              kanidm group account-policy enable ${group} -D idm_admin
              ${lib.concatStrings (lib.mapAttrsToList (setting: value: ''
                  kanidm group account-policy ${setting} ${group} ${lib.escapeShellArg (toString value)} -D idm_admin
                '')
                policy)}
            '')
            accountPolicy)}
          # A sign-in lasts a week. Set on the group that holds every account: it always has an
          # expiry (a day), and the shortest among a user's groups wins. Not in accountPolicy,
          # because Kanidm refuses `enable` on a built-in group.
          kanidm group account-policy auth-expiry idm_all_accounts ${toString (7 * 24 * 3600)} -D idm_admin
          kanidm group add-members idm_admins ${lib.escapeShellArgs admins} -D idm_admin
          ${lib.concatMapStrings (client: ''
              kanidm system oauth2 disable-consent-prompt ${client} -D idm_admin
            '')
            confidentialClients}

          # The display name heads the login page and names the passkey in Bitwarden (the
          # WebAuthn relying party), so it must be set before one is enrolled. The page
          # follows a change at once; the relying party is built at start.
          want=${lib.escapeShellArg domainDisplayName}
          have=$(kanidm system domain show -D admin | sed -n 's/^domain_display_name: //p')
          if [ "$have" != "$want" ]; then
            kanidm system domain set-displayname "$want" -D admin
            echo "display name set to $want; restarting kanidm to load it"
            systemctl restart --no-block kanidm.service
          fi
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
        # Upgrade one minor version at a time; nixpkgs drops old ones quickly. Before each,
        # on the host: `sudo -u kanidm kanidmd domain upgrade-check -c /etc/kanidm/server.toml`.
        package = pkgs.kanidmWithSecretProvisioning_1_12;
        # Puts kanidm and kanidmd on the host's PATH, for administration and docs/kanidm-restore.md.
        client.enable = true;
        client.settings.uri = idm.origin;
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
        # signed in as idm_admin. Account policy is not provisionable either: see accountPolicy.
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
                imageFile = fpLib.selfhstIcon pkgs "glance" "sha256-7PHhF/46xXlpEBFvwfvaYaID9L2fBNmHGw2CuG1CkUs=";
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
