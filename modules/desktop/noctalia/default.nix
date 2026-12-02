{inputs, ...}: {
  flake.modules.nixos.noctalia = {
    config,
    lib,
    ...
  }: {
    config = lib.mkIf config.fireproof.desktop.enable {
      # Noctalia's own agent ([shell].polkit_agent) answers the prompts.
      systemd.user.services.niri-flake-polkit.enable = false;
    };
  };

  flake.modules.homeManager.noctalia = {
    config,
    lib,
    pkgs,
    ...
  }: {
    imports = [inputs.noctalia.homeModules.default];

    # Settings changed in the GUI land in ~/.local/state/noctalia/settings.toml, which holds only
    # what differs from this config and outranks it: a key set there ignores later changes here.
    config = lib.mkIf (config.fireproof.desktop.enable && pkgs.stdenv.isLinux) {
      programs.noctalia = {
        enable = true;
        systemd.enable = true;
        settings = {
          shell = {
            font_family = "Inter Variable";
            polkit_agent = true;
            # Apps run as app-<desktop-id>@<uuid>.service, outliving a shell restart on switch.
            launch_apps_as_systemd_services = true;
            # Its palette and wallpaper picks would land in the state file and outrank this config.
            setup_wizard_enabled = false;
          };

          # Feeds weather and night light's sunrise/sunset schedule.
          location = {
            latitude = 56.1496278;
            longitude = 10.2134046;
          };
          weather.enabled = true;

          control_center.calendar.show_week_numbers = true;

          idle.behavior =
            {
              lock = {
                timeout = 600;
                action = "lock";
                enabled = true;
              };
              screen-off = {
                timeout = 1800;
                action = "screen_off";
                enabled = true;
              };
            }
            // lib.optionalAttrs config.fireproof.hardware.battery {
              suspend = {
                timeout = 1800;
                action = "lock_and_suspend";
                enabled = true;
              };
            };
        };
      };

      # The shell belongs beside niri: app.slice is oomd's kill pool.
      systemd.user.services.noctalia.Service.Slice = "session.slice";

      # Noctalia asks niri to blur its panels, but niri's default xray blur shows only the
      # near-black wallpaper; blur the windows behind them instead. The bar is left out: its gaps
      # are empty. niri-flake can't express background-effect, and its niri-stable validator
      # predates it.
      xdg.configFile.niri-config.source = lib.mkForce (
        pkgs.runCommand "niri-config.kdl" {
          config =
            config.programs.niri.finalConfig
            + ''

              layer-rule {
                  match namespace="^noctalia-(notification|panel|attached-panel|osd|window-switcher)$"
                  background-effect {
                      blur true
                      xray false
                  }
              }
            '';
          passAsFile = ["config"];
          buildInputs = [pkgs.niri-unstable];
        } ''
          niri validate -c $configPath
          cp $configPath $out
        ''
      );
    };
  };
}
