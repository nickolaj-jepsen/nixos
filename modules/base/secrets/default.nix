# Secrets are plain age files. Each secrets/**/*.age is encrypted to its readers:
#
#   master/<name>   secrets/masters/<name>.pub        reads everything (YubiKey, backup key)
#   <host>/system   secrets/hosts/<host>/system.pub   root on a NixOS host
#   <host>/user     secrets/hosts/<host>/user.pub     home-manager on any host
#
# A host reads a file because it declares it: `age.secrets.<name>.file = …` in a nixos
# half for <host>/system, in a homeManager half for <host>/user. The private half of a
# host's key never leaves the host; `just host-enrol` creates it.
#
#   nixos.nix          root decrypts into /run/secrets during activation
#   home-manager.nix   a user service decrypts into ~/.config/age/secrets at login, a link into the runtime dir
#   _install.sh        the script both run
#   _lib.nix           the options, and the build-time check that a host can read what it declares
#   pkgs/age-secrets   `just secret-*`: encrypts each file to whoever secretsPlan (below) says declares it
#   _test/             a VM through the whole of it: `nix build .#checks.x86_64-linux.age-secrets`
{
  config,
  inputs,
  lib,
  ...
}: let
  secrets = import ./_lib.nix {inherit lib;};
in {
  # Who declares what, for pkgs/age-secrets:
  # {<host> = {username; readers.<system|user> = {identity; secrets = [{file; generate;}];};};}
  flake.secretsPlan =
    lib.mapAttrs (_: meta: let
      host = lib.getAttrFromPath (lib.splitString "." meta.config) config.flake;
      home =
        if meta.class == "home"
        then host
        else host.home-manager.users.${host.fireproof.username};
      reader = cfg: {
        inherit (cfg) identity;
        secrets =
          lib.mapAttrsToList (_: secret: {
            file = secrets.relative secrets.secretsRoot secret.file;
            inherit (secret) generate;
          })
          cfg.secrets;
      };
    in {
      inherit (host.fireproof) username;
      readers = {user = reader home.age;} // lib.optionalAttrs (meta.class == "nixos") {system = reader host.age;};
    })
    config.flake.hostMeta;

  perSystem = {
    pkgs,
    system,
    ...
  }:
    lib.optionalAttrs (system == "x86_64-linux") {
      checks.age-secrets = import ./_test {
        inherit pkgs inputs;
        inherit (config.flake) modules;
      };
    };
}
