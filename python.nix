# ty over every Python file in the repo, configured by ty.toml. The interpreter carries the
# third-party packages the scripts import, so ty resolves them. devshell.nix takes this
# check's inputs, which puts the same ty and python3 on PATH for `just lint` and editors.
{
  perSystem = {
    lib,
    pkgs,
    ...
  }: let
    python = pkgs.python3.withPackages (ps: [
      ps.fonttools
      ps.pillow
      ps.prompt-toolkit
      ps.pytest
      ps.pyyaml
    ]);
    src = lib.fileset.toSource {
      root = ./.;
      fileset = lib.fileset.unions [
        ./ty.toml
        (lib.fileset.fileFilter (file: file.hasExt "py") ./.)
      ];
    };
  in {
    checks.python-types = pkgs.runCommand "python-types" {nativeBuildInputs = [pkgs.ty python];} ''
      cd ${src}
      ty check --no-progress
      touch $out
    '';
  };
}
