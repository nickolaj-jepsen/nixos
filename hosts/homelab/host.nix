{
  shared = {
    fireproof.trusted = true;

    fireproof.dev.enable = true;
    # headless: skip the heavy editor layer
    fireproof.neovim.full.enable = false;
    fireproof.herdr-core.enable = true; # reachable from Herdr as a machine
    fireproof.herdr-core.mobile.enable = true;
    fireproof.claude-code.usage-report.enable = true;
  };

  nixos = {
    fireproof.homelab.enable = true;
    fireproof.pocketnix.remote.enable = true;
    fireproof.networkd.enable = true;
  };
}
