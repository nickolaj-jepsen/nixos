{
  flake.modules.homeManager.noctalia = {
    config,
    lib,
    pkgs,
    ...
  }: {
    # Settings changed in the GUI land in ~/.local/state/noctalia/settings.toml, which holds only
    # what differs from this config and outranks it: a key set there ignores later changes here.
    config = lib.mkIf (config.fireproof.desktop.enable && pkgs.stdenv.hostPlatform.isLinux) {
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
            # Alt+Tab in recent-use order, not layout order.
            window_switcher.mru = true;
          };

          # Feeds weather and night light's sunrise/sunset schedule.
          location = {
            latitude = 56.1496278;
            longitude = 10.2134046;
          };
          weather.enabled = true;
          nightlight.enabled = true;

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

      # The shell belongs beside umbriel: app.slice is oomd's kill pool.
      systemd.user.services.noctalia.Service.Slice = "session.slice";
    };
  };
}
