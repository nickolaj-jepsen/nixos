{fpLib, ...}: {
  # Kanidm, the successor to Zitadel: both run until every client has moved over.
  flake.modules.nixos.sso-kanidm = {
    config,
    lib,
    pkgs,
    ...
  }: let
    rootDomain = config.fireproof.homelab.domain;
    # Passkeys are bound to `domain`: changing it later strands every one of them.
    idmDomain = "idm.${rootDomain}";
    port = 8443;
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
    config = lib.mkIf config.fireproof.homelab.enable {
      assertions = [
        {
          assertion = unmapped == [];
          message = "oauth2-proxy allowed_groups with no Kanidm group in sso/kanidm.nix ssoGroups: ${lib.concatStringsSep ", " unmapped}";
        }
      ];

      age.secrets = lib.mapAttrs secret {
        kanidm-idm-admin = "Kanidm idm_admin password; provisioning logs in with it";
        kanidm-oauth2-proxy = "Client secret of oauth2-proxy's Kanidm OAuth2 client";
      };

      fireproof.homelab.exposure.publicVhosts."${idmDomain}" = "Kanidm, the identity provider replacing Zitadel";
      services.nginx.virtualHosts."${idmDomain}" = lib.recursiveUpdate (fpLib.mkVirtualHost {inherit port;}) {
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
      systemd.services.kanidm = {
        # acme-<domain> puts a placeholder certificate in place until the real one arrives.
        wants = ["acme-${idmDomain}.service"];
        after = ["acme-${idmDomain}.service"];
        # nixpkgs' secret-provisioning patch grants idm_admin the client-secret write only
        # from the second start on (a new database returns before it runs), so the first
        # start's provisioning fails with a 403. The restart then provisions everything.
        serviceConfig = {
          Restart = "on-failure";
          RestartSec = "5s";
        };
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
          origin = "https://${idmDomain}";
          bindaddress = "127.0.0.1:${toString port}";
          tls_chain = "${certDir}/fullchain.pem";
          tls_key = "${certDir}/key.pem";
          http_client_address_info."x-forward-for" = ["127.0.0.1" "::1"];
          online_backup.versions = 7;
        };

        # Credentials are not provisioned: enrol a passkey (kept in Bitwarden) with
        # `kanidm person credential create-reset-token nickolaj`, signed in as idm_admin.
        # Account policy is not provisionable either: homelab-users is set by hand to
        # `kanidm group account-policy credential-type-minimum homelab-users passkey`.
        # Never `attested_passkey`: Bitwarden passkeys carry no attestation.
        provision = {
          enable = true;
          idmAdminPasswordFile = config.age.secrets.kanidm-idm-admin.path;

          persons.nickolaj = {
            displayName = "Nickolaj Jepsen";
            mailAddresses = ["nickolaj1177@gmail.com"];
            groups = lib.attrValues ssoGroups;
          };
          groups = lib.genAttrs (lib.attrValues ssoGroups) (_: {});

          systems.oauth2.oauth2-proxy = {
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
}
