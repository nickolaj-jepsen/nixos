# `age-secrets`: writes, rekeys and rotates the repository's age files and enrols
# host identities; `just secret <verb>` (../secret.just) runs it. The
# output also carries the age and age-plugin-yubikey it uses, for the dev shell.
{
  lib,
  symlinkJoin,
  python3Packages,
  unstable,
}: let
  inherit ((builtins.fromTOML (builtins.readFile ./pyproject.toml))) project;
  # A hybrid YubiKey identity needs age-plugin-yubikey >= 0.6.0 and an age that speaks its stanza (>= 1.4.0).
  tools = [unstable.age unstable.age-plugin-yubikey];
  cli = python3Packages.buildPythonApplication {
    pname = "age-secrets";
    inherit (project) version;
    pyproject = true;
    src = ./.;

    build-system = [python3Packages.setuptools];
    nativeCheckInputs = [python3Packages.pytestCheckHook];
    # The fixtures of the VM test: the tests check this tool's fingerprint against the
    # manifest that ../_lib.nix accepts there.
    env.AGE_SECRETS_FIXTURES = "${../_test}";

    # PYTHONPATH wins over the module this wrapper was built with, and a dev shell entered
    # before a change to this tool still exports the old build's.
    makeWrapperArgs = ["--prefix" "PATH" ":" (lib.makeBinPath tools) "--unset" "PYTHONPATH"];

    meta = {
      inherit (project) description;
      mainProgram = "age-secrets";
    };
  };
in
  symlinkJoin {
    name = "age-secrets";
    paths = [cli] ++ tools;
    meta.mainProgram = "age-secrets";
  }
