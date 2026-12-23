# `drift`: how this machine differs from what the repo declares; `just drift` runs it.
# nix-env, config-reset, brew and the macOS tools come from the caller's PATH.
{
  stdenvNoCC,
  python3,
}:
stdenvNoCC.mkDerivation {
  name = "drift";
  src = ./.;
  buildInputs = [python3];
  nativeCheckInputs = [python3.pkgs.pytest];
  doCheck = true;
  checkPhase = ''
    runHook preCheck
    python3 -m pytest -q tests
    runHook postCheck
  '';
  installPhase = ''
    runHook preInstall
    { echo "#!${python3.interpreter}"; cat drift.py; } > drift
    install -Dm755 -t "$out/bin" drift
    runHook postInstall
  '';
  meta.mainProgram = "drift";
}
