# `ai-usage [--json]`: quota windows for the AI agent subscriptions listed in
# ~/.config/ai-usage/config.json (written by modules/programs/ai-usage/default.nix).
{
  stdenvNoCC,
  python3,
}:
stdenvNoCC.mkDerivation {
  name = "ai-usage";
  src = ./.;
  buildInputs = [python3];
  dontBuild = true;
  doCheck = true;
  nativeCheckInputs = [python3];
  checkPhase = "python3 -m unittest test_ai_usage";
  installPhase = "install -Dm755 ai_usage.py $out/bin/ai-usage";
  meta.mainProgram = "ai-usage";
}
