# The system half: root decrypts into /run/secrets during activation, with
# /etc/age/system.identity. See default.nix for the whole picture.
{lib, ...}: let
  secrets = import ./_lib.nix {inherit lib;};
in {
  flake.modules.nixos.secrets = {
    config,
    pkgs,
    ...
  }: let
    cfg = config.age;
    inherit (config.fireproof) hostname username;
    run = secrets.run pkgs "${hostname}/system" cfg;
    restarted = lib.unique (lib.concatMap (secret: secret.restartServices) (lib.attrValues cfg.secrets));
    unknown = lib.filter (name: !(config.systemd.services.${name}.serviceConfig ? ExecStart)) restarted;
    # The user half's identity. It sits in /etc so an installer can place it before the home exists.
    userIdentity = "/etc/age/user.identity";
  in {
    options.age = secrets.options {
      identity = "/etc/age/system.identity";
      dir = "/run/secrets";
      recipient = secrets.recipientFile hostname "system";
      perSecret = secret: {
        owner = lib.mkOption {
          type = lib.types.str;
          default = "0";
        };
        group = lib.mkOption {
          type = lib.types.str;
          default = config.users.users.${secret.owner}.group or "0";
        };
        restartServices = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [];
          example = ["navidrome"];
          description = "Services a switch restarts when the file changed (a rekey counts): the plaintext path stays the same, so nothing else would.";
        };
      };
    };

    config = {
      assertions = [
        {
          # Both create users from a unit, long after the activation scripts below have run.
          assertion = !(config.systemd.sysusers.enable || config.services.userborn.enable);
          message = "age secrets are decrypted from activation scripts, ordered around the `users` script; sysusers and userborn replace it.";
        }
        {
          # The trigger below would otherwise conjure an empty unit out of a typo.
          assertion = unknown == [];
          message = "age.secrets.<name>.restartServices names no service of this host: ${lib.concatStringsSep ", " unknown}";
        }
      ];

      home-manager.sharedModules = [{age.identity = lib.mkDefault userIdentity;}];

      systemd.services = lib.mkMerge (lib.mapAttrsToList (_: secret:
        lib.genAttrs secret.restartServices (_: {restartTriggers = ["${secret.file}"];}))
      cfg.secrets);

      system.activationScripts = {
        ageSecretsInstall = {
          deps = ["specialfs"];
          text = run "install";
        };
        # hashedPasswordFile is read while the users are created.
        users.deps = ["ageSecretsInstall"];
        # The script to depend on for a decrypted, correctly owned secret.
        ageSecrets = {
          deps = ["ageSecretsInstall" "users" "groups"];
          text = ''
            ${run "chown"}
            if [ -e ${userIdentity} ]; then chown ${username} ${userIdentity}; fi
          '';
        };
      };
    };
  };

  # nix-darwin has no system half: when agenix went, its only secret was the SSH key.
  # Declared so a leaf shared with nixos fails here instead of on a missing option.
  flake.modules.darwin.secrets = {config, ...}: {
    options.age.secrets = lib.mkOption {
      default = {};
      type = lib.types.attrsOf lib.types.anything;
    };
    config.assertions = [
      {
        assertion = config.age.secrets == {};
        message = "System secrets are not wired up on darwin: declare ${lib.concatStringsSep ", " (lib.attrNames config.age.secrets)} in a home-manager half.";
      }
    ];
  };
}
