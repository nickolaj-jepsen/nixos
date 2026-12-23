# Sunshine streams this desktop and its games to Moonlight clients over Tailscale. It opens no
# ports: tailscale0 is a trusted interface, so clients add the host by its tailnet name.
{fpLib, ...}: {
  flake.modules.nixos.sunshine = {
    config,
    lib,
    pkgs,
    ...
  }: let
    streamOutput = lib.getExe (pkgs.writeShellApplication {
      name = "sunshine-stream-output";
      runtimeInputs = [pkgs.coreutils pkgs.iproute2 pkgs.jq pkgs.systemd pkgs.umbriel];
      runtimeEnv.PRIMARY = fpLib.primaryMonitorName config.fireproof.monitors;
      bashOptions = ["nounset" "pipefail"];
      text = builtins.readFile ./stream-output.sh;
    });
  in {
    config = lib.mkIf config.fireproof.desktop.sunshine.enable {
      services.sunshine = {
        enable = true;
        # Without CUDA, NVENC fails on Umbriel's capture and Sunshine silently encodes on the CPU.
        # Unmodified otherwise, so it substitutes from cache.nixos-cuda.org.
        package = pkgs.sunshine.override {cudaSupport = config.fireproof.hardware.nvidia.enable;};
        settings = {
          # Needs neither CAP_SYS_ADMIN (kms) nor a permission dialog on the desktop (portal).
          capture = "wlr";
          # Whoever opens the web UI first sets its password, so keep that to this machine.
          origin_web_ui_allowed = "pc";
          # Created for each stream by the command below. While no output has this name, Sunshine
          # silently captures the first monitor.
          output_name = "sunshine";
          global_prep_cmd = builtins.toJSON [
            {
              do = "${streamOutput} create";
              undo = "${streamOutput} remove";
            }
          ];
        };
        # Start apps with `umbriel msg spawn`: a direct child lives in Sunshine's cgroup and dies
        # when the service restarts.
        applications.apps =
          [
            {
              name = "Desktop";
              image-path = "desktop.png";
            }
          ]
          ++ lib.optional config.programs.steam.enable {
            name = "Steam Big Picture";
            image-path = "steam.png";
            detached = ["umbriel msg spawn steam steam://open/bigpicture"];
            prep-cmd = [
              {
                do = "";
                undo = "umbriel msg spawn steam steam://close/bigpicture";
              }
            ];
          };
      };

      # A crash skips the undo command.
      systemd.user.services.sunshine.serviceConfig.ExecStopPost = "${streamOutput} remove";

      systemd.user.services.sunshine-stream = {
        description = "Looks after the output of a Sunshine stream";
        # A switch that changes this also restarts Sunshine, which ends the stream it looks after.
        restartIfChanged = false;
        # Umbriel doesn't count gamepad input as activity, so the session would lock mid-game.
        serviceConfig.ExecStart = "${pkgs.systemd}/bin/systemd-inhibit --what=idle --who=Sunshine --why=Streaming ${streamOutput} watch";
      };

      home-manager.sharedModules = [
        {
          programs.umbriel.settings = {
            # Far from the monitors, or the pointer wanders onto one.
            output.sunshine.position = [20000 0];
            # Sunshine sends touch and pen relative to the streamed output.
            input.touch.map_to_output = "sunshine";
            input.tablet.map_to_output = "sunshine";
            # No default_output = "sunshine" rules: even without that output they change where windows
            # open and whether they take focus. `create` puts the pointer on the stream instead.
            window_rule = [
              {
                match = {
                  app_id = "^steam$";
                  title = "[Bb]ig [Pp]icture";
                  output = "^sunshine$";
                };
                default_fullscreen = true;
              }
            ];
          };
        }
      ];

      # Virtual controllers need /dev/uhid, whose udev rule applies only once the module is loaded.
      # The package lists it in modules-load.d, which NixOS doesn't read from there.
      boot.kernelModules = ["uhid"];

      # The module turns on Avahi for discovery, which opens mDNS on the LAN and can't cross Tailscale.
      services.avahi.enable = false;
    };
  };
}
