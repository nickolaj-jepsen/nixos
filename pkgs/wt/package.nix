# `wt`: throwaway git worktrees under ~/worktrees/<repo>, landed into the default branch.
# First-party Python tool: the package carries its own CLI tests, and the runtime
# tools it shells out to are added to PATH by the wrapper.
{
  lib,
  python3Packages,
  makeWrapper,
  git,
  coreutils,
  cargo,
  # The fallback cargo, for cleaning up Rust worktrees' build directories; it brings rustc and LLVM.
  withCargo ? true,
}: let
  inherit ((builtins.fromTOML (builtins.readFile ./pyproject.toml))) project;
  runtime = [git coreutils];
in
  python3Packages.buildPythonApplication {
    pname = "wt";
    inherit (project) version;
    pyproject = true;
    src = ./.;

    build-system = [python3Packages.setuptools];
    # `wt clean`'s checklist picker.
    dependencies = [python3Packages.prompt-toolkit];
    nativeBuildInputs = [makeWrapper];
    nativeCheckInputs = [python3Packages.unittestCheckHook git coreutils cargo];
    unittestFlags = ["-s" "tests" "-p" "test_*.py"];

    # `unittestCheckHook` runs after install; pointing the suite at the installed command makes it
    # test the entry point and wrapper users get, not `python -m wt` from the sources.
    env.WT_BIN = "${placeholder "out"}/bin/wt";

    postFixup = ''
      # cargo comes last: a `cargo` earlier on PATH (the user's, a test's) wins; this one is the fallback.
      wrapProgram $out/bin/wt --prefix PATH : ${lib.makeBinPath runtime} ${lib.optionalString withCargo "--suffix PATH : ${lib.makeBinPath [cargo]}"}
    '';

    meta = {
      inherit (project) description;
      mainProgram = "wt";
      platforms = lib.platforms.unix;
      license = lib.licenses.mit;
    };
  }
