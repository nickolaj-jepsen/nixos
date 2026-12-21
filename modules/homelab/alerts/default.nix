# The homelab's alert rules live in Grafana Cloud, which evaluates them even when the homelab is
# down. _rules.nix is their source and `just alerts` the way there; no switch touches them.
{
  perSystem = {
    lib,
    pkgs,
    ...
  }: {
    packages.grafana-alerts = pkgs.writeShellApplication {
      name = "grafana-alerts";
      runtimeEnv.ALERT_RULES = pkgs.writeText "alert-rules.json" (builtins.toJSON (import ./_render.nix {inherit lib;}));
      text = ''exec ${lib.getExe pkgs.python3} ${./alerts.py} "$@"'';
    };
  };
}
