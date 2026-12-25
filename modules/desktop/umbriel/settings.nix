# The session's settings, outputs and binds, carried over from the former niri config. umbriel
# takes much of its design from niri, so the comments below still name niri where they differ.
{fpLib, ...}: {
  flake.modules.homeManager.umbriel-settings = {
    config,
    lib,
    pkgs,
    ...
  }: let
    c = config.fireproof.theme.colors;
    color = hex: "#${hex}FF";
    tomlFormat = pkgs.formats.toml {};
    primary = fpLib.primaryMonitorName config.fireproof.monitors;

    toml = tomlFormat.generate "umbriel-config.toml" config.programs.umbriel.settings;
    # Umbriel itself only warns about unknown keys and bad binds at runtime; fail the build instead.
    validated = pkgs.runCommand "umbriel-config.toml" {} ''
      cp ${toml} $out
      # An unset NDW_UMBRIEL_INCLUDE fails the include even though it is optional; the service sets it.
      : > workspaces.toml
      NDW_UMBRIEL_INCLUDE=$PWD/workspaces.toml ${lib.getExe' pkgs.umbriel "umbriel"} config validate -c $out
    '';

    scratchFile = "${config.xdg.dataHome}/scratch/scratch.md";
    smerge = lib.getExe' pkgs.unstable.sublime-merge "smerge";
    proofread = lib.getExe config.programs.proofread.package;
    revealing = {
      name,
      command,
      appId,
      scratchpad,
      when,
    }:
      pkgs.writeTextFile {
        name = "${name}-umbriel";
        executable = true;
        destination = "/bin/${name}";
        text =
          lib.replaceStrings
          ["@shell@" "@jq@" "@command@" "@appId@" "@scratchpad@" "@when@"]
          [pkgs.runtimeShell (lib.getExe pkgs.jq) command appId scratchpad when]
          (builtins.readFile ./scripts/reveal-scratchpad.sh);
      };
    openScratch = lib.getExe (pkgs.writeShellScriptBin "umbriel-scratch" (lib.replaceStrings
      ["@scratchDir@" "@scratchFile@"]
      [(lib.escapeShellArg (dirOf scratchFile)) (lib.escapeShellArg scratchFile)]
      (builtins.readFile ./scripts/open-scratch.sh)));

    workspaceKitty = lib.getExe (pkgs.writeShellApplication {
      name = "umbriel-workspace-kitty";
      runtimeInputs = [pkgs.umbriel pkgs.jq config.programs.kitty.package pkgs.coreutils config.programs.niri-dynamic-workspaces.package];
      text = builtins.readFile ./scripts/workspace-kitty.sh;
    });

    output = m:
      if !m.enable
      then {enabled = false;}
      else
        {
          position = [m.position.x m.position.y];
          inherit (m) scale;
          transform =
            if m.transform == null || m.transform == 0
            then "normal"
            else toString (m.transform * 90);
          focus_at_startup = fpLib.outputName m == primary;
        }
        # A portrait output (90° or 270°) gets side-by-side workspaces, which turns its strip vertical.
        // lib.optionalAttrs (fpLib.isPortrait m) {
          workspace_axis = "horizontal";
        }
        // lib.optionalAttrs (m.resolution.width != null && m.resolution.height != null) {
          mode =
            "${toString m.resolution.width}x${toString m.resolution.height}"
            + lib.optionalString (m.refreshRate != null) "@${toString m.refreshRate}";
        };

    staticWorkspaces = (import ../_workspaces.nix).static;
    workspaceBinds = lib.listToAttrs (lib.concatMap (w: [
        (lib.nameValuePair "Mod+${lib.toUpper w.key}" "workspace-switch ${w.id}")
        (lib.nameValuePair "Mod+Shift+${lib.toUpper w.key}" "column-move-to-workspace ${w.id}")
      ])
      staticWorkspaces);

    locked = action: {
      inherit action;
      allow_when_locked = true;
    };
    # Binds repeat while held.
    once = action: {
      inherit action;
      repeat = false;
    };
  in {
    # home-manager has no umbriel module; the system's programs.umbriel installs it.
    options.programs.umbriel.settings = lib.mkOption {
      inherit (tomlFormat) type;
      default = {};
      description = "Written to ~/.config/umbriel/config.toml, validated at build time.";
    };

    config = lib.mkIf (config.fireproof.desktop.enable && pkgs.stdenv.hostPlatform.isLinux) {
      programs.umbriel = {
        settings = {
          include.optional.files = ["$NDW_UMBRIEL_INCLUDE"];

          general = {
            show_cheatsheet = false;
            focus_on_activate = true;
          };

          environment.NIXOS_OZONE_WL = "1";

          output =
            lib.listToAttrs (map (m: lib.nameValuePair (fpLib.outputName m) (output m))
              (lib.filter (m: fpLib.outputName m != null) config.fireproof.monitors));

          # Named workspaces stay while empty; the rest are niri-style dynamic, stacked vertically.
          workspace = map (w: {name = w.id;} // lib.optionalAttrs (primary != "") {home_output = primary;}) staticWorkspaces;

          layout = {
            gap = 10;
            extent_presets = [0.33333 0.5 0.66667 1.0];
            scrolling = {
              center_focused = "never";
              center_underfull_strip = false;
            };
          };

          appearance = {
            border_width = 2;
            # The outer frame: content clips to r²/(r+border) = 8, niri's window radius.
            corner_radius = 10;
            prefer_no_csd = true;
            # Turned on for floating windows only, below. niri's spread 5 has no equivalent.
            shadow = {
              enabled = false;
              softness = 30;
              offset_x = 0;
              offset_y = 5;
            };
            tab_bar = {
              tab_gap = 6;
              gap = 6;
            };
          };

          colors = {
            background = color c.bg;
            text_primary = color c.fg;
            text_muted = color c.muted;
            accent_primary = color c.accent;
            accent_secondary = color c.cyan;
            warning = color c.orange;
            error = color c.red;
            border = {
              focused = color c.accent;
              unfocused = color c.ui;
            };
            insert_hint = "#${c.accent}80";
            shadow = "#100F0F99";
            backdrop = color c.bg;
            tab_bar = {
              background = color c.bgAlt;
              text = color c.fgAlt;
              active = color c.accent;
              active_text = color c.black;
              active_unfocused = color c.accentContainer;
              active_unfocused_text = color c.whiteAlt;
              urgent = color c.red;
              urgent_text = color c.black;
            };
            overview = {
              background_tint = "#${c.black}80";
              badge = color c.accent;
            };
          };

          overview.background_blur = true;
          # niri's default hot corner, without a delay. umbriel's zone is 8 px, niri's 1 px.
          hot_corners.top_left = {
            enabled = true;
            delay_ms = 0;
            action = "overview-toggle";
          };

          animation = {
            workspaces.curve = "spring:1,1562.5";
            windows_move.curve = "spring:1,1250";
            windows_resize.curve = "spring:1,1250";
            overview = {
              curve = "spring:1,1250";
              workspace_curve = "spring:1,1562.5";
            };
            windows_in = {
              curve = "easeoutquad";
              duration_ms = 120;
            };
            windows_out = {
              curve = "easeoutquad";
              duration_ms = 120;
            };
            # niri switches border colours instantly.
            border.enabled = false;
          };

          input = {
            # niri's clipboard disable-primary.
            middle_click_paste = false;
            keyboard = {
              layout = "eu";
              repeat_delay = 600;
              repeat_rate = 25;
              track_layout = "global";
            };
            mouse.accel_profile = "flat";
            touchpad = {
              tap = true;
              natural_scroll = true;
              disable_while_typing = false;
            };
            # niri's focus-follows-mouse max-scroll-amount 0%: hover never scrolls the strip, and
            # floating windows focus without raising.
            focus = {
              follows_mouse = "sloppy";
              follows_mouse_max_scroll = 0.0;
              hover_raises = false;
            };
            cursor = {
              theme = config.home.pointerCursor.name;
              inherit (config.home.pointerCursor) size;
              follows_focus = false;
            };
          };

          # The scratch note (Mod+N): umbriel's named scratchpads launch and float it natively.
          # Their default modal = true hides one on a click behind it, but not when the pointer
          # comes back from another output.
          scratchpad = lib.optionals config.fireproof.dev.enable [
            {
              name = "zed";
              spawn_when_empty = openScratch;
              hide_when_empty = true;
            }
            {
              name = "sublime-merge";
              # A normal launch restores Merge's saved session instead of forcing a blank window.
              spawn_when_empty = smerge;
              hide_when_empty = true;
            }
            {
              name = "proofread";
              spawn_when_empty = proofread;
              hide_when_empty = true;
            }
          ];

          window_rule =
            [
              {
                match.app_id = "^kitty$";
                blur = true;
                # A background command's completion bell shouldn't steal focus.
                focus_on_activate = false;
              }
              {
                match.is_floating = true;
                shadow = true;
              }
              {
                match.app_id = "^dev\\.zed\\.Zed$";
                match.title = "^(?:(?!—).)+\\.(md|markdown)$";
                default_scrolling_extent_px = 864;
              }
              {
                # Bitwarden's pop-out window, from Chromium and from Firefox; Linux has no desktop
                # app. The toolbar dropdown is a popup of the browser window and stays capturable.
                match.title = ["^Bitwarden\\b" "^Extension: \\(Bitwarden"];
                block_capture = true;
              }
              {
                match.app_id = ["^steam_app_" "^gamescope$" "^mpv$"];
                vrr = "always";
                # While focused and fullscreen with HDR metadata; the outputs stay SDR otherwise.
                # Untagged XWayland content is never detected.
                hdr = "auto";
              }
              {
                # Firefox's and Chromium's titles. Pinned implies floating; no size, so the video keeps its shape.
                match.title = "^Picture[- ]in[- ][Pp]icture$";
                default_pinned = true;
                default_focused = false;
                focus_on_activate = false;
                default_position = {
                  x = 20;
                  y = 20;
                  anchor = "bottom_right";
                };
              }
            ]
            ++ lib.optionals config.fireproof.dev.enable [
              {
                match.app_id = "^dev\\.zed\\.Zed$";
                match.title = "^scratch\\.md";
                default_scratchpad = "zed";
                default_floating_size_px.width = 864;
                default_floating_size.height = 0.6;
                default_focused = true;
              }
              {
                match.app_id = "^sublime_merge$";
                default_scratchpad = "sublime-merge";
                default_floating_size = {
                  width = 0.9;
                  height = 0.85;
                };
                default_focused = true;
              }
              {
                match.app_id = "^dev\\.proofread\\.Proofread$";
                default_scratchpad = "proofread";
                default_floating_size = {
                  width = 0.9;
                  height = 0.85;
                };
                default_focused = true;
              }
            ];

          # umbriel blurs no layer surface unless a rule asks. Noctalia's panels (its own and the
          # plugins'), notifications and OSD; not the bar, whose gaps between pills are empty.
          layer_rule = [
            {
              match.namespace = "^noctalia-(notification|panel|attached-panel|osd|window-switcher)$";
              blur = true;
              blur_optimized = false;
              # Near-clear pixels, such as a panel's shadow, stay unblurred.
              blur_ignore_alpha = 0.2;
            }
          ];

          # Any loaded config starts with no binds; Mod+drag move/resize stay built in.
          keybinds =
            {
              "XF86AudioRaiseVolume" = locked "spawn noctalia msg volume-up 3";
              "XF86AudioLowerVolume" = locked "spawn noctalia msg volume-down 3";
              "XF86AudioMute" = locked "spawn noctalia msg volume-mute";
              "XF86AudioMicMute" = locked "spawn noctalia msg mic-mute";
              "XF86MonBrightnessUp" = locked "spawn noctalia msg brightness-up";
              "XF86MonBrightnessDown" = locked "spawn noctalia msg brightness-down";
              "XF86AudioPlay" = locked "spawn noctalia msg media toggle";
              "XF86AudioPause" = locked "spawn noctalia msg media toggle";
              "XF86AudioNext" = locked "spawn noctalia msg media next";
              "XF86AudioPrev" = locked "spawn noctalia msg media previous";
              "XF86AudioStop" = locked "spawn noctalia msg media stop";

              "Mod+N" = lib.mkIf config.fireproof.dev.enable "scratchpad-toggle zed";
              "Mod+T" = lib.mkIf config.fireproof.dev.enable "scratchpad-toggle sublime-merge";
              "Mod+R" = lib.mkIf config.fireproof.dev.enable "scratchpad-toggle proofread";
              "Mod+Shift+N" = "spawn noctalia msg panel-toggle control-center notifications";
              "Mod+V" = "spawn noctalia msg panel-toggle clipboard";
              "Mod+Space" = "spawn noctalia msg panel-toggle launcher";
              "Mod+Semicolon" = "spawn noctalia msg panel-toggle launcher /emo";
              "Mod+P" = "spawn noctalia msg panel-toggle session";
              "Mod+B" = "spawn noctalia msg panel-toggle control-center";
              "Mod+Shift+Comma" = "spawn noctalia msg settings-toggle";
              "Mod+Shift+I" = "spawn noctalia msg caffeine-toggle";
              "Mod+Alt+L" = "spawn noctalia msg session lock";
              "Mod+Ctrl+N" = "spawn noctalia msg notification-dnd-toggle";
              "Mod+Shift+P" = "spawn noctalia msg color-pick";

              "Mod+Left" = "window-focus-or-output-left";
              "Mod+Down" = "window-focus-or-output-down";
              "Mod+Up" = "window-focus-or-output-up";
              "Mod+Right" = "window-focus-or-output-right";
              "Mod+H" = "window-focus-or-output-left";
              "Mod+J" = "window-focus-or-output-down";
              "Mod+K" = "window-focus-or-output-up";
              "Mod+L" = "window-focus-or-output-right";

              "Mod+Shift+Left" = "window-move-or-output-left";
              "Mod+Shift+Down" = "window-move-down";
              "Mod+Shift+Up" = "window-move-up";
              "Mod+Shift+Right" = "window-move-or-output-right";
              "Mod+Shift+H" = "window-move-or-output-left";
              "Mod+Shift+J" = "window-move-down";
              "Mod+Shift+K" = "window-move-up";
              "Mod+Shift+L" = "window-move-or-output-right";

              "Mod+Home" = "column-focus-first";
              "Mod+End" = "column-focus-last";
              "Mod+Shift+Home" = "column-move-to-first";
              "Mod+Shift+End" = "column-move-to-last";

              "Mod+Ctrl+Left" = "output-focus-left";
              "Mod+Ctrl+Down" = "output-focus-down";
              "Mod+Ctrl+Up" = "output-focus-up";
              "Mod+Ctrl+Right" = "output-focus-right";
              "Mod+Ctrl+H" = "output-focus-left";
              "Mod+Ctrl+J" = "output-focus-down";
              "Mod+Ctrl+K" = "output-focus-up";
              "Mod+Ctrl+L" = "output-focus-right";

              "Mod+F" = "window-toggle-maximize";
              "Mod+Shift+F" = "window-toggle-fullscreen";
              "Mod+M" = "column-toggle-tabbed";
              "Mod+A" = "overview-toggle";
              "Mod+S" = "window-toggle-floating";
              "Mod+C" = "window-cycle-primary-extent";

              "Mod+X" = "window-modify-primary-extent +0.05";
              "Mod+Shift+X" = "window-modify-primary-extent -0.05";
              # niri's expand-column-to-available-width has no equivalent; full width instead.
              "Mod+Ctrl+X" = "window-set-primary-extent 1.0";
              "Mod+Z" = "window-modify-secondary-extent +0.05";
              "Mod+Shift+Z" = "window-modify-secondary-extent -0.05";

              "Mod+Shift+WheelDown" = "workspace-next";
              "Mod+Shift+WheelUp" = "workspace-previous";
              "Mod+WheelDown" = "window-focus-right";
              "Mod+WheelUp" = "window-focus-left";
              "Mod+WheelRight" = "window-focus-right";
              "Mod+WheelLeft" = "window-focus-left";
              "Mod+Shift+WheelRight" = "column-move-right";
              "Mod+Shift+WheelLeft" = "column-move-left";

              "Mod+Comma" = "window-consume-or-expel-left";
              "Mod+Period" = "window-consume-or-expel-right";

              # umbriel has no screenshot actions. `screenshot` (modules/scripts/screenshot.bash)
              # opens Noctalia's annotation editor on a region. The others copy to the clipboard
              # only, like niri's built-in screenshots with screenshot-path null.
              "Print" = "spawn screenshot";
              "Mod+Print" = "spawn screenshot";
              "Ctrl+Print" = "spawn noctalia msg screenshot-fullscreen --no-annotate --copy-to-clipboard --no-save-to-file";
              "Alt+Print" = "spawn noctalia msg screenshot-window --no-annotate --copy-to-clipboard --no-save-to-file";

              "Mod+Slash" = "cheatsheet-toggle";

              "Mod+D" = "spawn niri-dynamic-workspaces";
              "Mod+Ctrl+D" = "spawn niri-dynamic-workspaces delete";
              "Mod+Shift+D" = "spawn niri-dynamic-workspaces move-window";

              "Mod+Return" = "spawn ${workspaceKitty}";
              "Mod+Shift+Return" = "spawn ${workspaceKitty} --in-column";
              # Once: held, these would go on to each window that focus moves to.
              "Mod+Backspace" = once "window-close";
              # SIGKILL to the client.
              "Mod+Shift+Backspace" = once "window-kill";

              # niri's built-ins: Mod+middle-drag pans, and Alt/Mod+Tab's recent-windows switcher
              # is Noctalia's. `hold` picks on releasing the modifier; a quick tap flips to the
              # last window.
              "Mod+MouseMiddle" = "layout-scroll-drag";
              "Alt+Tab" = "spawn noctalia msg window-switcher hold";
              "Alt+Shift+Tab" = "spawn noctalia msg window-switcher hold reverse";
              "Mod+Tab" = "spawn noctalia msg window-switcher hold";
              "Mod+Shift+Tab" = "spawn noctalia msg window-switcher hold reverse";
            }
            // workspaceBinds;
        };
      };

      # hiPrio, not ~/.local/bin: Herdr and login shells put the profile first on PATH,
      # and the plain commands leave a hidden scratchpad window hidden.
      home.packages = lib.optionals config.fireproof.dev.enable (map lib.hiPrio [
        (revealing {
          name = "smerge";
          command = smerge;
          appId = "sublime_merge";
          scratchpad = "sublime-merge";
          when = "$# == 1 && $1 != -* && -d $1";
        })
        (revealing {
          name = "proofread";
          command = proofread;
          appId = "dev.proofread.Proofread";
          scratchpad = "proofread";
          when = "$# -le 1 && \${1-} != -*";
        })
      ]);

      xdg.configFile."umbriel/config.toml".source = validated;
    };
  };
}
