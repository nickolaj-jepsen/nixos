{
  flake.modules.nixos.networkmanager = {
    config,
    lib,
    ...
  }: {
    config = lib.mkMerge [
      (lib.mkIf config.fireproof.networkmanager.enable {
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
