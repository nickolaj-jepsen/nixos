# `age-secrets`: writes, rekeys and rotates the files under secrets/ and enrols
# host identities; the justfile's secret-* and host-enrol recipes run it. The
# output also carries the age and age-plugin-yubikey it uses, for the dev shell.
{
  inputs,
  lib,
  stdenv,
  symlinkJoin,
  writers,
}: let
  # A hybrid YubiKey identity needs age-plugin-yubikey >= 0.6.0 and an age that speaks its stanza (>= 1.4.0).
  # Switch to `unstable` and delete the nixpkgs-age input once nixos-unstable has both.
  agePkgs = import inputs.nixpkgs-age {inherit (stdenv.hostPlatform) system;};
  tools = [agePkgs.age agePkgs.age-plugin-yubikey];
  cli =
    writers.writePython3Bin "age-secrets" {
      flakeIgnore = ["E501" "W503"];
      makeWrapperArgs = ["--prefix" "PATH" ":" (lib.makeBinPath tools)];
    }
    (builtins.readFile ./age_secrets.py);
in
  symlinkJoin {
    name = "age-secrets";
    paths = [cli] ++ tools;
    meta.mainProgram = "age-secrets";
  }
