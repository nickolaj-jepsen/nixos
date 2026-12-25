# The homelab's Grafana dashboards. They are edited in Grafana and kept here with
# `just dashboards pull`; no switch touches them.
{
  perSystem = {
    lib,
    pkgs,
    ...
  }: {
    packages.grafana-dashboards = pkgs.writeShellApplication {
      name = "grafana-dashboards";
      text = ''exec ${lib.getExe pkgs.python3} ${./dashboards.py} "$@"'';
    };
  };
}
