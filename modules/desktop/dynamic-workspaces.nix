{
  inputs,
  fpLib,
  ...
}: {
  flake.modules.homeManager.niri-dynamic-workspaces = {
    config,
    lib,
    pkgs,
    ...
  }: let
    workspaces = import ./_workspaces.nix;
  in {
    imports = [
      inputs.niri-dynamic-workspaces.homeModules.default
    ];
    config = lib.mkIf (config.fireproof.desktop.enable && pkgs.stdenv.hostPlatform.isLinux) {
      programs.niri-dynamic-workspaces = {
        enable = true;
        # Pass package explicitly to avoid upstream's `pkgs.system` warning
        # (its default uses the deprecated alias). TODO: fix upstream and drop.
        package = inputs.niri-dynamic-workspaces.packages.${pkgs.stdenv.hostPlatform.system}.default;
        settings = {
          general.hide_empty_static = true;

          workspace =
            # Pinned to the fixed workspaces, under the keys umbriel/settings.nix binds them to.
            lib.listToAttrs (map (w: lib.nameValuePair w.key ({static = w.id;} // lib.optionalAttrs (w ? name) {inherit (w) name;}))
              workspaces.static)
            // lib.mapAttrs (_: w: {template = w.name;}) workspaces.projects
            # The scratchpads Mod+T and Mod+R toggle (umbriel/settings.nix).
            // lib.optionalAttrs config.fireproof.dev.enable {
              t = {
                scratchpad = "sublime-merge";
                name = "merge";
              };
              r = {
                scratchpad = "proofread";
                name = "review";
              };
            };

          template =
            {
              dev = {
                programs = [
                  "editor-open {{path}}"
                  "kitty --directory={{path}}"
                ];
                # Recorded so umbriel-workspace-kitty opens in the project.
                cwd = "{{path}}";
                variables = {
                  path = {
                    name = "Path from dev folder";
                    type = "dir";
                    dirs = ["/home/nickolaj/dev/" "/home/nickolaj/dev/devenv-tilt/projects/"];
                  };
                };
              };
              remote = {
                programs = [
                  "editor-open --remote {{host}}"
                  "kitty -- ssh -t {{host}}"
                ];
                variables = {
                  host = {
                    name = "SSH host";
                    type = "options";
                    options = ["dev.ao" "homelab" "minilab" "desktop" "scw.ao" "staging.ao" "bastion.ao"];
                  };
                };
              };
            }
            // lib.listToAttrs (lib.mapAttrsToList (_: w: lib.nameValuePair w.name w.template) workspaces.projects);
        };
      };

      # Part of the shell: beside umbriel in session.slice. Its programs are spawned through
      # umbriel, so they still land in app.slice scopes.
      systemd.user.services.niri-dynamic-workspaces = {
        Service.Slice = "session.slice";
        # umbriel exports UMBRIEL_SOCKET before graphical-session.target.
        Unit.ConditionEnvironment = lib.mkForce "UMBRIEL_SOCKET";
        # The include umbriel.service creates (modules/desktop/umbriel).
        Service.Environment = ["NDW_UMBRIEL_INCLUDE=${fpLib.ndwUmbrielInclude.path}"];
      };
    };
  };
}
