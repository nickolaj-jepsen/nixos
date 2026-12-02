{fpLib, ...}: {
  flake.modules.homeManager.noctalia-bar = {
    config,
    lib,
    pkgs,
    ...
  }: let
    inherit (config.fireproof) monitors;
    primaryX = (fpLib.primaryMonitor monitors).position.x or 0;

    # Secondary monitors keep only the workspace switcher, on the edge facing the primary.
    secondaryOverride = m: let
      leftOfPrimary = m.position.x <= primaryX;
    in {
      match = m.name;
      start = lib.optional (!leftOfPrimary) "workspaces";
      center = [];
      end = lib.optional leftOfPrimary "workspaces";
    };
  in {
    config = lib.mkIf (config.fireproof.desktop.enable && pkgs.stdenv.isLinux) {
      programs.noctalia.settings = {
        bar.main = {
          start =
            ["launcher" "clock" "workspaces"]
            # Hides itself outside an umbriel session.
            ++ lib.optional config.fireproof.desktop.umbriel.enable "umbriel-layout"
            ++ ["dynamic-workspaces" "taskbar"];
          center = ["active_window"];
          end =
            ["media" "recorder" "tray" "herdr" "obsidian" "cpu" "ram" "swap" "disk" "control-center"]
            ++ lib.optional config.fireproof.hardware.battery "battery"
            ++ ["notifications"];
          monitor =
            lib.listToAttrs (map (m: lib.nameValuePair m.name (secondaryOverride m))
              (fpLib.secondaryMonitors monitors));
        };

        widget = {
          clock.format = "{:%H:%M  %Y-%m-%d}";

          # niri-dynamic-workspaces' three verbs on one button.
          dynamic-workspaces = {
            type = "custom_button";
            glyph = "layout-dashboard";
            tooltip = "Dynamic workspaces";
            actions = {
              left = "exec niri-dynamic-workspaces switch";
              middle = "exec niri-dynamic-workspaces move-window";
              right = "exec niri-dynamic-workspaces delete";
            };
          };

          # Plugin widgets, enabled in plugins.nix.
          recorder.type = "noctalia/screen_recorder:recorder";
          herdr.type = "hy4ri/herdr:bar";
          obsidian.type = "davemhammer/obsidian:status";
          umbriel-layout = lib.mkIf config.fireproof.desktop.umbriel.enable {
            type = "noctalia/umbriel-companion:bar";
          };

          # The flat strip can't group by app; one workspace group with one tile per app can.
          taskbar = {
            only_active_workspace = true;
            group_by_workspace = true;
            workspace_group_content = "icons";
            group_single_icon_per_app = true;
            show_workspace_label = false;
            workspace_group_capsule = false;
          };

          active_window.display = "text_only";

          cpu = {
            type = "sysmon";
            stat = "cpu_usage";
            visualization = "graph";
          };
          # RAM and swap side by side: a zram near 100% is when the desktop starts to thrash.
          ram = {
            type = "sysmon";
            stat = "ram_pct";
          };
          swap = {
            type = "sysmon";
            stat = "swap_pct";
          };
          disk = {
            type = "sysmon";
            stat = "disk_free";
            path = "/";
            visualization = "none";
          };
        };
      };
    };
  };
}
