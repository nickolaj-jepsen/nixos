# `claude-usage`: token totals from this machine's Claude Code transcripts as CSV, for the homelab's
# metrics database. Run by modules/homelab/facts/claude-usage.nix.
{
  git,
  lib,
  makeWrapper,
  python3,
  stdenvNoCC,
}:
stdenvNoCC.mkDerivation {
  name = "claude-usage";
  src = ./.;
  buildInputs = [python3];
  nativeBuildInputs = [makeWrapper];
  dontBuild = true;
  doCheck = true;
  nativeCheckInputs = [git python3];
  checkPhase = "python3 -m unittest test_claude_usage";
  installPhase = ''
    install -Dm755 claude_usage.py $out/bin/claude-usage
    wrapProgram $out/bin/claude-usage --prefix PATH : ${lib.makeBinPath [git]}
  '';
  meta.mainProgram = "claude-usage";
}
