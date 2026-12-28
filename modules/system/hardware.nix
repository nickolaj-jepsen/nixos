{
  flake.modules.nixos.hardware = {
    config,
    lib,
    ...
  }: let
    inherit (config.fireproof.hardware) physical;
  in {
    config = lib.mkMerge [
      {
        # No firmware to load or flash under WSL; linux-firmware alone is ~800 MB of closure.
        services.fwupd.enable = physical;
        hardware.enableRedistributableFirmware = physical;

        # Periodic TRIM for SSDs (weekly). Harmless without an SSD. systemd skips it on WSL, which mounts its VHD with discard.
        services.fstrim.enable = true;
      }
      (lib.mkIf physical {
        # fwupd orders itself Before=display-manager, so the hourly timer's catch-up run at boot
        # held the greeter behind network-online + fwupd startup (~5 s).
        systemd.timers.fwupd-refresh.timerConfig.Persistent = false;

        # wall alone reaches no one on a Wayland desktop, so warnings also go out as desktop
        # notifications (systembus-notify is inert without a graphical session). The homelab has
        # Postfix, which turns on mail to root.
        services.smartd = {
          enable = true;
          autodetect = true;
          notifications.systembus-notify.enable = true;
          # -s schedule: Short self-test daily @02:00, Long self-test Sundays @03:00.
          defaults.monitored = "-a -o on -S on -s (S/../.././02|L/../../7/03)";
        };

        # All hosts are Intel, so no CPU-vendor gating is needed.
        services.thermald.enable = true;

        # Removable-media automount; WSL only sees usbip devices (the YubiKey), never storage.
        services.devmon.enable = true;
        # Nobody waits on it; yields to the apps under load (modules/system/responsiveness.nix).
        systemd.user.services.devmon.serviceConfig.Slice = "background.slice";
        services.udisks2.enable = true;
      })
    ];
  };
}
