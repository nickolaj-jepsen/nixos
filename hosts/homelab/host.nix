{
  shared = {
    fireproof.hostname = "homelab";
    fireproof.trusted = true;

    fireproof.dev.enable = true;
    # headless: skip the heavy editor layer and the second agent
    fireproof.neovim.full.enable = false;
    fireproof.dev.copilot.enable = false;
    fireproof.herdr-core.enable = true; # reachable from Herdr as a machine
    fireproof.homelab.enable = true;
    fireproof.homelab.phoenix.enable = true;
    fireproof.homelab.tangled.enable = true;
    fireproof.homelab.pds.enable = true;
    fireproof.networkd.enable = true;
  };
}
