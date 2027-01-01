{
  shared = {
    fireproof.trusted = true;

    # A headless agent machine: no desktop, to leave the eMMC room for agents' work.
    fireproof.dev.enable = true;
    fireproof.herdr-core.enable = true; # reachable from Herdr as a machine
    fireproof.herdr-core.mobile.enable = true;
    # Runs here rather than on homelab so unsandboxed agent sessions are off the box with Kanidm/PDS/B2.
    fireproof.dev.pi.roam.enable = true;
    fireproof.dev.pi.roam.remoteProxy = true;
    fireproof.claude-code.usage-report.enable = true;
  };

  nixos = {
    fireproof.networkmanager.enable = true;
    fireproof.pocketnix.remote.enable = true;
  };
}
