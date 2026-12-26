{
  shared = {
    fireproof.trusted = true;

    # A headless agent machine: no desktop, to leave the eMMC room for agents' work.
    fireproof.dev.enable = true;
    fireproof.herdr-core.enable = true; # reachable from Herdr as a machine
    fireproof.herdr-core.mobile.enable = true;
  };

  nixos = {
    fireproof.networkmanager.enable = true;
    fireproof.pocketnix.remote.enable = true;
  };
}
