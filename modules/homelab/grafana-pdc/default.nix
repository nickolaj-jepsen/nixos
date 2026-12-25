# Lets Grafana Cloud query the metrics database (../facts) without an open port: the agent holds an
# ssh tunnel to Grafana, and Grafana's queries come out of it here.
#
# In Grafana the data source is PostgreSQL at 127.0.0.1:5432, database metrics, user grafana_reader,
# TLS off (the tunnel encrypts), with this network as its private data source connection.
{
  flake.modules.nixos.grafana-pdc = {
    config,
    lib,
    pkgs,
    ...
  }: let
    cfg = config.fireproof.homelab;
    target = "127.0.0.1:${toString config.services.postgresql.settings.port}";
    stateDir = "/var/lib/grafana-pdc-agent";
  in {
    config = lib.mkIf (cfg.enable && cfg.grafana-pdc.enable) {
      age.secrets.grafana-pdc-env = {
        file = ./grafana-pdc-env.age;
        description = "Grafana Cloud's private data source connect: GCLOUD_PDC_SIGNING_TOKEN (scope pdc-signing:write), GCLOUD_HOSTED_GRAFANA_ID and GCLOUD_PDC_CLUSTER";
        issuer = "Grafana Cloud";
        roll = "manual";
        restartServices = ["grafana-pdc-agent"];
      };

      fireproof.homelab.exposure.tunnels.grafana-pdc-agent = {
        inherit target;
        reason = "Grafana Cloud's dashboards query the metrics database, as a role that sees totals only";
      };

      systemd.services.grafana-pdc-agent = {
        description = "Grafana Cloud private data source connect";
        wantedBy = ["multi-user.target"];
        wants = ["network-online.target"];
        after = ["network-online.target"];
        serviceConfig = {
          # PermitRemoteOpen is what limits the tunnel: without it, the other end reaches every address
          # this host can. The agent's own Go client (-use-gossh) does not promise to honour it.
          ExecStart = lib.escapeShellArgs [
            (lib.getExe pkgs.grafana-pdc-agent)
            "-metrics-addr=127.0.0.1:9192"
            "-ssh-key-file=${stateDir}/key"
            "-ssh-flag=-o PermitRemoteOpen=${target}"
          ];
          EnvironmentFile = config.age.secrets.grafana-pdc-env.path;
          DynamicUser = true;
          StateDirectory = "grafana-pdc-agent";
          StateDirectoryMode = "0700";
          # ssh looks for ~/.ssh.
          Environment = ["HOME=${stateDir}"];
          Restart = "always";
          RestartSec = "30s";
          CapabilityBoundingSet = "";
          LockPersonality = true;
          MemoryMax = "256M";
          PrivateDevices = true;
          ProtectClock = true;
          ProtectControlGroups = true;
          ProtectHome = true;
          ProtectKernelLogs = true;
          ProtectKernelModules = true;
          ProtectKernelTunables = true;
          RestrictAddressFamilies = ["AF_INET" "AF_INET6" "AF_UNIX"];
          RestrictNamespaces = true;
          SystemCallArchitectures = "native";
        };
      };
    };
  };
}
