# Pi Roam (https://pi.dev/roam): one Pi server per person, used from a browser. Its
# agents are not sandboxed: a session runs commands as this user. The server listens
# on loopback only, and refuses any Host but localhost until that name is added in
# its Settings, under Public address. That list is in its store, not in a file, so
# the first sign-in goes through an SSH forward of the port, with the owner link
# `pi-roam` prints. After it, the fireproof.oidc plugin signs the owner in with Kanidm.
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
    mcpServers = lib.mapAttrs (_: lib.filterAttrs (_: v: v != null && v != {} && v != [])) config.programs.mcp.servers;
    # The CLI's providers that carry a key; the others sign in on Roam's page. Not
    # command-code: its models come from a CLI extension, and Roam refuses an entry with none.
    cliProviders = (builtins.fromJSON config.home.file.".pi/agent/models.json".text).providers;
    providers = lib.filterAttrs (name: provider: lib.hasPrefix "!" (provider.apiKey or "") && name != "command-code") cliProviders;
  in {
    config = lib.mkIf config.fireproof.dev.pi.roam.enable {
      home.packages = [pkgs.pi-roam];

      systemd.user.services.pi-roam = {
        Unit.Description = "Pi Roam server";
        Service = {
          # Through a login shell: the agents' commands inherit the server's environment,
          # and a user unit's own has no profile on its PATH.
          ExecStart = "${lib.getExe pkgs.bash} -lc 'exec ${lib.getExe pkgs.pi-roam} server --port ${toString port}'";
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
    domain = "roam.${cfg.domain}";
    inherit (config.fireproof) username;
    user = config.users.users.${username};
    # Roam's roles, each with the Kanidm group that grants it. Whoever is in one also needs
    # homelab-users, for the gate. From participant up they can have the agents run commands
    # as `username`, who has passwordless sudo here: that is root.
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
  in {
    config = lib.mkIf config.fireproof.dev.pi.roam.enable (lib.mkMerge [
      {
        # The server is a user unit, and has to run with nobody signed in.
        users.users.${username}.linger = true;
      }
      (lib.mkIf cfg.enable {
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

        # Sessions, sign-ins and the key vault with its keys, which sit beside each Pi's folder.
        services.restic.backups.homelab.paths = ["${user.home}/.local/share/pi/pis"];

        fireproof.homelab.dashboard.monitors.pi-roam = {
          title = "Pi Roam";
          url = "https://${domain}";
          checkUrl = "http://127.0.0.1:${toString port}";
          icon = "mdi:pi";
          group = "infra";
        };
      })
    ]);
  };
}
