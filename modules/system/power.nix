{
  flake.modules.nixos.power = {
    config,
    lib,
    ...
  }: {
    # Noctalia's Power page reads both: profiles, and on a desktop the wireless peripherals' batteries.
    config = lib.mkIf (config.fireproof.desktop.enable || config.fireproof.hardware.battery) {
      services.upower.enable = true;
      services.power-profiles-daemon.enable = true;
    };
  };
}
