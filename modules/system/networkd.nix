# Opt-in for headless hosts: desktops get NetworkManager (system/networkmanager.nix).
{
  flake.modules.nixos.networkd = {
    config,
    lib,
    ...
  }: {
    config = lib.mkIf config.fireproof.networkd.enable {
      systemd.network.enable = true;
      networking.useNetworkd = true;
    };
  };
}
