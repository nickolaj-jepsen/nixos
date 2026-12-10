{
  flake.modules.nixos.networkmanager = {
    config,
    lib,
    ...
  }: {
    # facter turns on DHCP for every detected NIC, which starts dhcpcd beside NetworkManager.
    config = lib.mkIf config.networking.networkmanager.enable {
      hardware.facter.detected.dhcp.enable = false;
    };
  };
}
