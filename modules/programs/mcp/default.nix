# MCP servers, incl. grafana wrappers that source their env from a secret.
# Home-manager half only: the secrets decrypt HM-side (see modules/base/secrets).
{
  flake.modules.homeManager.mcp = {
    config,
    lib,
    pkgs,
    ...
  }: let
    # One mcp-grafana per instance, env (GRAFANA_URL + token) sourced from its secret.
    grafanaMcpWrapper = name: secretPath:
      pkgs.writeShellScript "grafana-mcp-wrapper-${name}" ''
        set -euo pipefail
        set -a; . "${secretPath}"; set +a
        exec ${pkgs.mcp-grafana}/bin/mcp-grafana "$@"
      '';
  in {
    config = lib.mkIf config.fireproof.dev.mcp.enable (lib.mkMerge [
      {
        programs.mcp.enable = true;
      }
      (lib.mkIf config.fireproof.trusted {
        age.secrets.grafana-homelab-env = {
          file = ./grafana-homelab-env.age;
          description = "Homelab Grafana URL and service-account token";
          issuer = "Grafana Cloud";
          roll = "scriptable";
          mode = "0600";
        };

        programs.mcp.servers.grafana = {
          command = toString (grafanaMcpWrapper "homelab" config.age.secrets.grafana-homelab-env.path);
          # The server's default list plus `sql`; the flag has no way to only add one.
          args = [
            "--enabled-tools"
            "search,datasource,incident,prometheus,loki,alerting,dashboard,folder,oncall,asserts,pyroscope,navigation,tempo,annotations,rendering,snapshot,plugin,api,config,provisioning,docs,user,sql"
          ];
        };
      })
      # Work-owned servers go to the work profiles' own config rather than
      # programs.mcp.servers, which every agent reads. Also keeps the tokens off
      # hosts without a work profile.
      (lib.mkIf (config.fireproof.work.enable && config.fireproof.claude-code.work.enable) {
        age.secrets.grafana-mcp-env = {
          file = ./grafana-mcp-env.age;
          description = "Work Grafana URL and token";
          issuer = "work Grafana";
          flags = ["shared"];
          mode = "0600";
        };

        fireproof.agents.workMcpServers = {
          figma.url = "https://mcp.figma.com/mcp";
          linear.url = "https://mcp.linear.app/mcp";
          sentry.url = "https://mcp.sentry.dev/mcp";
          insight.url = "https://insight.mcp.aortl.net/mcp";
          metabase.url = "https://metabase.aortl.net/api/metabase-mcp";
          # Hosted GrowthBook MCP; auth is browser OAuth, so no API-key secret.
          growthbook.url = "https://mcp.growthbook.io/mcp";
          grafana-work.command = toString (grafanaMcpWrapper "work" config.age.secrets.grafana-mcp-env.path);
        };
      })
    ]);
  };
}
