{
  flake.modules.nixos.networkmanager = {
    config,
    lib,
    ...
  }: {
    config = lib.mkMerge [
      # Noctalia's Network page has no networkd backend.
      (lib.mkIf config.fireproof.desktop.enable {
        networking.networkmanager.enable = true;
        users.users.${config.fireproof.username}.extraGroups = ["networkmanager"];
      })
      # facter turns on DHCP for every detected NIC, which starts dhcpcd beside NetworkManager.
      (lib.mkIf config.networking.networkmanager.enable {
        hardware.facter.detected.dhcp.enable = false;
      })
    ];
  };
}
