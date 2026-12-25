{
  flake.modules.nixos.networking = {config, ...}: {
    networking = {
      hostName = config.fireproof.hostname;
    };
    # Unknown bare and .local names otherwise wait 3.5 to 15 s for multicast replies, which the
    # firewall drops.
    services.resolved.settings.Resolve = {
      LLMNR = false;
      MulticastDNS = false;
    };
  };
}
