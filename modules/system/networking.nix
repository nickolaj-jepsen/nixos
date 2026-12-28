{
  flake.modules.nixos.networking = {
    config,
    lib,
    ...
  }: {
    config = lib.mkMerge [
      {
        networking.hostName = config.fireproof.hostname;
        # Unknown bare and .local names otherwise wait 3.5 to 15 s for multicast replies, which the
        # firewall drops.
        services.resolved.settings.Resolve = {
          LLMNR = false;
          MulticastDNS = false;
        };
      }
      # Opt-in: not for hosts on fireproof.networkmanager or whose networking is managed outside NixOS.
      (lib.mkIf config.fireproof.networkd.enable {
        systemd.network.enable = true;
        networking.useNetworkd = true;
      })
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
