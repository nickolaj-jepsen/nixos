{
  shared = {
    fireproof.trusted = true;

    # A headless agent machine: no desktop, to leave the eMMC room for agents' work.
    fireproof.dev.enable = true;
  };

  nixos = {
    fireproof.networkmanager.enable = true;
  };
}
