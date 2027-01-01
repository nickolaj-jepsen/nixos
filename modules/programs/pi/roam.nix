# Pi Roam (https://pi.dev/roam): one Pi server per person, used from a browser. Its
# agents are not sandboxed: a session runs commands as this user. The server runs on
# minilab (isolated from homelab's root/secrets), listening on all interfaces behind
# minilab's firewall so only tailscale0 reaches it; homelab forwards 127.0.0.1:8799
# over Tailscale and puts nginx + oauth2-proxy + Kanidm in front.
{
  fpLib,
  inputs,
  ...
}: let
  port = 8799;
in {
  flake.modules.homeManager.pi-roam = {
    config,
    lib,
    pkgs,
    ...
  }: let
    roamCfg = config.fireproof.dev.pi.roam;
    domain = "roam.${config.fireproof.homelab.domain}";
    hostArgs = lib.optionalString roamCfg.remoteProxy " --host 0.0.0.0 --public-host ${domain}";
    mcpServers = lib.mapAttrs (_: lib.filterAttrs (_: v: v != null && v != {} && v != [])) config.programs.mcp.servers;
    # The CLI's providers that carry a key; the others sign in on Roam's page. Not
    # command-code: only one of its models is declared, the rest come from a CLI extension.
    cliProviders = (builtins.fromJSON config.home.file.".pi/agent/models.json".text).providers;
    providers = lib.filterAttrs (name: provider: lib.hasPrefix "!" (provider.apiKey or "") && name != "command-code") cliProviders;
  in {
    config = lib.mkIf roamCfg.enable {
      home.packages = [pkgs.pi-roam];

      systemd.user.services.pi-roam = {
        Unit.Description = "Pi Roam server";
        Service = {
          # Through a login shell: the agents' commands inherit the server's environment,
          # and a user unit's own has no profile on its PATH.
          ExecStart = "${lib.getExe pkgs.bash} -lc 'exec ${lib.getExe pkgs.pi-roam} server --port ${toString port}${hostArgs}'";
          # 75 is Restart on its Plugins page. `pi-roam stop` exits 0 and stays down.
          Restart = "on-failure";
          RestartForceExitStatus = 75;
          RestartSec = 5;
        };
        Install.WantedBy = ["default.target"];
      };

      # Roam's agents read these, not ~/.pi/agent, on the machine a session works on.
      xdg.configFile."pi/AGENTS.md".text = builtins.readFile ../agent-context.md;
      xdg.configFile."pi/skills".source = pkgs.linkFarm "agent-skills" config.fireproof.agents.skills;
      xdg.configFile."pi/mcp.json" = lib.mkIf (mcpServers != {}) {
        text = builtins.toJSON {inherit mcpServers;};
      };

      # The server's own file, read live. A key is a command, run for each request.
      xdg.configFile."pi/server/default/models.json" = lib.mkIf config.fireproof.dev.pi.enable {
        text = builtins.toJSON {inherit providers;};
      };
    };
  };

  flake.modules.nixos.pi-roam = {
    config,
    lib,
    pkgs,
    ...
  }: let
    cfg = config.fireproof.homelab;
    roamCfg = config.fireproof.dev.pi.roam;
    domain = "roam.${cfg.domain}";
    inherit (config.fireproof) username;
    user = config.users.users.${username};
    # Roam's roles, each with the Kanidm group that grants it. Whoever is in one also needs
    # homelab-users, for the gate. From participant up they can have the agents run commands
    # as `username`, who has passwordless sudo on the Pi Roam host (minilab, not homelab).
    roleGroups = lib.genAttrs ["owner" "editor" "participant" "viewer"] (role: "homelab-roam-${role}");
    # The plugin's own route, after its provider's name.
    callback = "https://${domain}/_pi-roam/sign-in/kanidm/";
    # Its build runs the plugin's tests in this very Roam, so an update that breaks sign-in
    # fails here and not on the server.
    plugins = inputs.agents.lib.roamFor {
      inherit pkgs;
      inherit (pkgs) pi-roam;
      plugins = ["oidc"];
    };
    upstream = cfg.roam.upstream;
    remoteUpstream = upstream != null && upstream != "127.0.0.1";
    backupDir = "/var/backup/pi-roam";
  in {
    config = lib.mkMerge [
      (lib.mkIf roamCfg.enable (lib.mkMerge [
        {
          assertions = [
            {
              assertion = !roamCfg.remoteProxy || (config.fireproof.tailscale.autoLogin && config.networking.firewall.enable);
              message = "fireproof.dev.pi.roam.remoteProxy binds 0.0.0.0 and relies on the firewall staying enabled with tailscale0 as the private path.";
            }
          ];
          # The server is a user unit, and has to run with nobody signed in.
          users.users.${username}.linger = true;
          # Needed on the remote host when homelab pulls backups over ssh.
          environment.systemPackages = [pkgs.rsync];
        }
        (lib.mkIf (roamCfg.remoteProxy || cfg.enable) {
          home-manager.users.${username} = {
            xdg.configFile."pi/server/default/plugins/agents".source = plugins;
            # Read live. `pi-roam config check` says whether the provider is offered.
            xdg.configFile."pi/server/default/fireproof.oidc.json".text = builtins.toJSON {
              providers.kanidm = {
                title = "Fireproof Auth";
                issuer = (fpLib.kanidm cfg.domain).issuer "roam";
                clientId = "roam";
                redirectUri = callback;
                owner = {
                  claim = "preferred_username";
                  value = username;
                };
                people = {
                  claim = "groups";
                  roles = lib.mapAttrs (_: group: [group]) roleGroups;
                };
                autoRedirect = true;
              };
            };
            # Plugins are read at the start only.
            systemd.user.services.pi-roam.Unit.X-Restart-Triggers = ["${plugins}"];
          };
        })
      ]))
      (lib.mkIf (cfg.enable && upstream != null) (lib.mkMerge [
        {
          services.nginx.virtualHosts."${domain}" = fpLib.mkVirtualHost {
            inherit port;
            websockets = true;
          };
          # Kept in front of Roam's own Kanidm sign-in: the owner's is checked once and then lasts
          # until it goes unused for 400 days, and the others' for a week, so only the gate notices
          # sooner that a Kanidm account lost access.
          services.oauth2-proxy.nginx.virtualHosts."${domain}".allowed_groups = ["default"];

          # Public: Roam's agents run as the user that would hold a secret, so it would keep nothing
          # from them. The plugin uses PKCE.
          services.kanidm.provision.systems.oauth2.roam = {
            public = true;
            displayName = "Pi Roam";
            originUrl = callback;
            originLanding = "https://${domain}";
            # The plugin compares preferred_username: "nickolaj", not "nickolaj@idm.…".
            preferShortUsername = true;
            scopeMaps = lib.genAttrs (["homelab-admins"] ++ lib.attrValues roleGroups) (_: ["openid" "profile"]);
            # Not the `groups` scope: Kanidm then overwrites this claim with group UUIDs and SPNs.
            claimMaps.groups.valuesByGroup = lib.genAttrs (lib.attrValues roleGroups) (group: [group]);
          };
          # Empty until a person in sso/kanidm.nix names one.
          services.kanidm.provision.groups = lib.genAttrs (lib.attrValues roleGroups) (_: {});

          fireproof.homelab.dashboard.monitors.pi-roam = {
            title = "Pi Roam";
            url = "https://${domain}";
            checkUrl = "http://127.0.0.1:${toString port}";
            icon = "mdi:pi";
            group = "infra";
          };
        }
        (lib.mkIf (!remoteUpstream) {
          # Sessions, sign-ins and the key vault with its keys, which sit beside each Pi's folder.
          services.restic.backups.homelab.paths = ["${user.home}/.local/share/pi/pis"];
        })
        (lib.mkIf remoteUpstream {
          # Forward loopback to the tailnet peer so nginx/Glance keep talking to 127.0.0.1
          # even with MagicDNS off, without spawning `tailscale nc` on every request.
          systemd.services.pi-roam-proxy = {
            description = "Forward Pi Roam over Tailscale to ${upstream}";
            wantedBy = ["multi-user.target"];
            after = ["tailscaled.service" "network-online.target"];
            wants = ["tailscaled.service" "network-online.target"];
            serviceConfig = {
              User = username;
              Group = user.group;
              ExecStart = lib.getExe (pkgs.writeShellApplication {
                name = "pi-roam-proxy";
                runtimeInputs = [config.services.tailscale.package pkgs.socat pkgs.coreutils];
                text = ''
                  ip=""
                  for _ in $(seq 30); do
                    if ip=$(tailscale ip -1 -4 ${lib.escapeShellArg upstream} 2>/dev/null) && [ -n "$ip" ]; then
                      break
                    fi
                    sleep 2
                  done
                  [ -n "$ip" ] || { echo "could not resolve tailnet peer ${upstream}" >&2; exit 1; }
                  exec socat \
                    "TCP-LISTEN:${toString port},bind=127.0.0.1,reuseaddr,fork" \
                    "TCP:$ip:${toString port},keepalive,keepidle=60,keepintvl=10,keepcnt=6"
                '';
              });
              Restart = "always";
              RestartSec = "10s";
              ProtectSystem = "strict";
              ProtectHome = true;
              PrivateTmp = true;
              PrivateDevices = true;
              NoNewPrivileges = true;
              CapabilityBoundingSet = "";
              MemoryMax = "128M";
            };
          };

          # Pull Pi Roam's state from the remote host before restic snapshots it.
          systemd.tmpfiles.rules = ["d ${backupDir} 0700 ${username} ${user.group} -"];
          systemd.services.pi-roam-backup = {
            description = "Sync Pi Roam state from ${upstream} before backup";
            after = ["tailscaled.service" "network-online.target"];
            wants = ["tailscaled.service" "network-online.target"];
            serviceConfig = {
              Type = "oneshot";
              User = username;
              Group = user.group;
              UMask = "0077";
              TimeoutStartSec = "10min";
              ExecStart = lib.getExe (pkgs.writeShellApplication {
                name = "pi-roam-backup";
                runtimeInputs = [pkgs.rsync pkgs.openssh config.services.tailscale.package];
                text = ''
                  exec rsync -az --delete \
                    -e "ssh -o BatchMode=yes -o ConnectTimeout=20 -o ClearAllForwardings=yes -o ControlPath=none" \
                    ${lib.escapeShellArg "${upstream}:.local/share/pi/pis/"} \
                    ${lib.escapeShellArg "${backupDir}/"}
                '';
              });
            };
          };
          systemd.services.restic-backups-homelab = {
            wants = ["pi-roam-backup.service"];
            after = ["pi-roam-backup.service"];
          };
          services.restic.backups.homelab.paths = [backupDir];
        })
      ]))
    ];
  };
}
