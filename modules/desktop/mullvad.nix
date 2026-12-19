{
  flake.modules.nixos.mullvad = {
    config,
    lib,
    ...
  }: {
    config = lib.mkIf (config.fireproof.desktop.enable && config.fireproof.desktop.mullvad.enable) {
      services.mullvad-vpn = {
        enable = true;
        gui.enable = true;
      };
    };
  };
}
