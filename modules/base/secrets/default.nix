# Secrets are plain age files. Each sits beside the module that declares it, as
# <name>.age, and is encrypted to its readers:
#
#   master/<name>   masters/<name>.pub                 reads everything (YubiKey, backup key)
#   <host>/system   hosts/<host>/keys/age-system.pub   root on a NixOS host
#   <host>/user     hosts/<host>/keys/age-user.pub     home-manager on any host
#
# A host reads a file because it declares it: `age.secrets.<name>.file = ./<name>.age` in
# a nixos half for <host>/system, in a homeManager half for <host>/user. The private half
# of a host's key never leaves the host; `just secret enrol` creates it.
#
# The attribute name is the secret's name everywhere: `just secret edit <name>`.
#
#   nixos.nix          root decrypts into /run/secrets during activation
#   home-manager.nix   a user service decrypts into ~/.config/age/secrets at login, a link into the runtime dir
#   _install.sh        the script both run
#   _lib.nix           the options, and the build-time check that a host can read what it declares
#   _cli/              the tool (`.#age-secrets`): encrypts each file to whoever secretsPlan (below) says declares it
#   secret.just        `just secret <verb>`, its recipes
#   manifest.json      who each file is encrypted to now, by the file's sha256; the tool writes it
#   masters/           the masters' recipients, and the YubiKey's identity stub
#   _test/             a VM through the whole of it: `nix build .#checks.x86_64-linux.age-secrets`
{
  config,
  inputs,
  lib,
  ...
}: let
  secrets = import ./_lib.nix {inherit lib;};

  # What the plan says of one secret; every path in the plan is relative to the repository root.
  entry = name: secret: {
    inherit name;
    inherit (secret) description;
    file = secrets.relative secret.file;
    generate = secret.generate or null;
    issuer = secret.issuer or null;
    roll = secret.roll or null;
    flags = secret.flags or [];
  };

  # Secrets no host decrypts: a script reads them with a master. Declared like a host's, see _lib.nix.
  tools = {
    luks-password = {
      file = ./luks-password.age;
      description = "Disk passphrase scripts/deploy-remote.sh installs a host with";
      issuer = "in-house";
      roll = "scriptable";
    };
  };
in {
  # Everything _cli knows of this repository: where the keys and the manifest are, and
  # who declares what.
  flake.secretsPlan = {
    manifest = secrets.relative secrets.manifestFile;
    masters = secrets.relative secrets.mastersDir;
    # Sealed to throwaway identities, for the VM test.
    ignore = [(secrets.relative ./_test)];
    # `enrol` with no host means this machine.
    aliases = config.flake.hostAliases;
    tools = lib.mapAttrsToList entry tools;
    hosts =
      lib.mapAttrs (_: meta: let
        host = lib.getAttrFromPath (lib.splitString "." meta.config) config.flake;
        home =
          if meta.class == "home"
          then host
          else host.home-manager.users.${host.fireproof.username};
        reader = cfg: {
          inherit (cfg) identity;
          recipient = secrets.relative cfg.recipientFile;
          secrets = lib.mapAttrsToList entry cfg.secrets;
        };
      in {
        inherit (host.fireproof) username;
        readers = {user = reader home.age;} // lib.optionalAttrs (meta.class == "nixos") {system = reader host.age;};
      })
      config.flake.hostMeta;
  };

  perSystem = {
    pkgs,
    system,
    ...
  }: let
    # Here and not under pkgs/: no host installs it, and its tests read _test/.
    cli = pkgs.callPackage ./_cli/package.nix {};
  in {
    packages.age-secrets = cli;

    checks =
      {
        # The VM exercises the module halves, not the CLI package or its unit tests.
        age-secrets-cli = cli;
      }
      // lib.optionalAttrs (system == "x86_64-linux") {
        age-secrets = import ./_test {
          inherit pkgs inputs;
          inherit (config.flake) modules;
        };
      };
  };
}
