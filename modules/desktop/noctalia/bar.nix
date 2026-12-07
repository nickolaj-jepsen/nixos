{fpLib, ...}: {
  flake.modules.homeManager.noctalia-bar = {
    config,
    lib,
    pkgs,
    ...
  }: let
    inherit (config.fireproof) monitors;
    c = config.fireproof.theme.colors;
    primaryX = (fpLib.primaryMonitor monitors).position.x or 0;

    # Secondary monitors keep only the workspace switcher, on the edge facing the primary.
    secondaryOverride = m: let
      leftOfPrimary = m.position.x <= primaryX;
    in {
      match = fpLib.outputName m;
      start = lib.optional (!leftOfPrimary) "workspaces";
      center = [];
      end = lib.optional leftOfPrimary "workspaces";
    };

    # Several widgets in one pill, as DMS drew its status icons.
    group = id: members: {
      inherit id members;
      radius = 7;
      padding = 8;
      widget_spacing = 10;
    };

    sysmon = stat: extra: {type = "sysmon";} // {inherit stat;} // extra;

    # One button per scratchpad in umbriel/settings.nix. A new one there gets the fallback look
    # until it is given its own here.
    scratchpads = map (s: s.name) (config.programs.umbriel.settings.scratchpad or []);
    scratchpadLook = {
      zed = {
        glyph = "notes";
        tooltip = "Scratch note";
      };
      sublime-merge = {
        glyph = "git-merge";
        tooltip = "Sublime Merge";
      };
    };
    scratchpadButton = name:
      lib.nameValuePair "scratchpad-${name}" ({
          type = "custom_button";
          glyph = "app-window";
          tooltip = name;
          # Shows or hides it; umbriel starts the app when the scratchpad is empty.
          actions.left = "exec umbriel msg scratchpad-toggle ${name}";
        }
        // scratchpadLook.${name} or {});
  in {
    config = lib.mkIf (config.fireproof.desktop.enable && pkgs.stdenv.hostPlatform.isLinux) {
      programs.noctalia.settings = {
        # DMS's bar: no background of its own, just separate surface_container pills 4 px apart and
        # 4 px from the screen edges, all with the same 7 px corners.
        bar.main = {
          thickness = 34;
          background_opacity = 0.0;
          shadow = false;
          compositor_blur = false;
          margin_ends = 0;
          margin_edge = 0;
          radius = 0;
          padding = 4;
          widget_spacing = 4;
          font_weight = 400;
          font_scale = 0.92;
          capsule = true;
          capsule_fill = "surface_container";
          capsule_radius = 7.0;
          capsule_padding = 8;
          capsule_thickness = 0.78;

          start =
            ["launcher" "clock" "workspaces" "umbriel-layout" "dynamic-workspaces"]
            ++ lib.optional (scratchpads != []) "group:scratchpads"
            ++ ["taskbar"];
          center = ["active_window"];
          end =
            ["media" "recorder" "tray"]
            ++ lib.optional config.fireproof.dev.ai-usage.enable "ai-usage"
            ++ ["group:stats" "group:status"]
            ++ lib.optional config.fireproof.hardware.battery "battery"
            ++ ["notifications"];
          capsule_group =
            [
              (group "stats" ["cpu" "ram" "disk"])
              # DMS's control center button: each icon opens its own control center tab.
              (group "status" ["network" "bluetooth" "volume"])
            ]
            ++ lib.optional (scratchpads != []) (group "scratchpads" (map (name: "scratchpad-${name}") scratchpads));

          monitor =
            lib.listToAttrs (map (m: lib.nameValuePair (fpLib.outputName m) (secondaryOverride m))
              (fpLib.secondaryMonitors monitors));
        };

        widget =
          lib.listToAttrs (map scratchpadButton scratchpads)
          // {
            # DMS's launcher button showed the OS logo.
            launcher = {
              custom_image = "${pkgs.nixos-icons}/share/icons/hicolor/scalable/apps/nix-snowflake-white.svg";
              custom_image_colorize = true;
            };

            clock.format = "{:%H:%M  ·  %Y-%m-%d}";

            # DMS's switcher: unlabeled pills, the active one wide in the accent, the others shorter
            # in the foreground at 30% (#5D5C59 on the pill), empty ones fainter still.
            workspaces = {
              show_labels = false;
              pill_scale = 0.9;
              inactive_pill_size = 1.4;
              occupied_color = "#${c.fg}4D";
              empty_color = "#${c.fg}26";
            };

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
            umbriel-layout.type = "noctalia/umbriel-companion:bar";

            # The flat strip can't group by app; one workspace group with one tile per app can.
            taskbar = {
              only_active_workspace = true;
              group_by_workspace = true;
              workspace_group_content = "icons";
              group_single_icon_per_app = true;
              show_workspace_label = false;
              # The pill comes from the workspace group, which goes with the last window; the
              # widget's own capsule would stay behind empty.
              capsule = false;
              hide_empty_workspaces = true;
              workspace_group_active_border_color = "surface_container";
              workspace_group_inactive_border_color = "surface_container";
            };

            active_window.display = "text_only";
            media.hide_when_no_media = true;

            # All three as the default gauge and a percentage.
            cpu = sysmon "cpu_usage" {};
            ram = sysmon "ram_pct" {};
            disk = sysmon "disk_used_pct" {path = "/";};

            # Icons only, the network one in the accent, as DMS's status pill drew them.
            network = {
              show_label = false;
              icon_color = "primary";
            };
            volume.show_label = false;
          };
      };
    };
  };
}
