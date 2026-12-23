# Sunshine streams this desktop and its games to Moonlight clients over Tailscale. It opens no
# ports: tailscale0 is a trusted interface, so clients add the host by its tailnet name.
{fpLib, ...}: {
  flake.modules.nixos.sunshine = {
    config,
    lib,
    pkgs,
    ...
  }: let
    monitor = (fpLib.primaryMonitor config.fireproof.monitors).name or null;
  in {
    config = lib.mkIf config.fireproof.desktop.sunshine.enable {
      services.sunshine = {
        enable = true;
        # Without CUDA, NVENC fails on Umbriel's capture and Sunshine silently encodes on the CPU.
        # Unmodified otherwise, so it substitutes from cache.nixos-cuda.org.
        package = pkgs.sunshine.override {cudaSupport = config.fireproof.hardware.nvidia.enable;};
        settings =
          {
            # Needs neither CAP_SYS_ADMIN (kms) nor a permission dialog on the desktop (portal).
            capture = "wlr";
            # Whoever opens the web UI first sets its password, so keep that to this machine.
            origin_web_ui_allowed = "pc";
          }
          // lib.optionalAttrs (monitor != null) {output_name = monitor;};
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

      # Virtual controllers need /dev/uhid, whose udev rule applies only once the module is loaded.
      # The package lists it in modules-load.d, which NixOS doesn't read from there.
      boot.kernelModules = ["uhid"];

      # The module turns on Avahi for discovery, which opens mDNS on the LAN and can't cross Tailscale.
      services.avahi.enable = false;
    };
  };
}
