{
  shared = {
    fireproof.trusted = true;

    fireproof.dev.enable = true;
    # headless: skip the heavy editor layer
    fireproof.neovim.full.enable = false;
    fireproof.herdr-core.enable = true; # reachable from Herdr as a machine
    fireproof.herdr-core.mobile.enable = true;
    fireproof.dev.pi.roam.enable = true;
  };

  nixos = {
    fireproof.homelab.enable = true;
    fireproof.pocketnix.remote.enable = true;
    fireproof.homelab.phoenix.enable = true;
    fireproof.homelab.tangled.enable = true;
    fireproof.homelab.pds.enable = true;
    fireproof.homelab.grafana-pdc.enable = true;
    fireproof.networkd.enable = true;
  };
}
