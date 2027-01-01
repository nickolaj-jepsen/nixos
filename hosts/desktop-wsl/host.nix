{
  shared = {
    fireproof.trusted = true;

    fireproof.dev.enable = true;
    # Unused here, and half the closure: rustc + llvm, a Chromium, mdfried, etc.
    fireproof.dev.profile = "lean";
    fireproof.work.enable = true;
    fireproof.wsl.enable = true;
    fireproof.claude-code.usage-report.enable = true;
    fireproof.herdr-core.enable = true; # the Windows Herdr app runs its terminals in here
    fireproof.herdr-core.windowsHome = "/mnt/c/Users/nicko";

    # The Windows-side Tailscale client already covers this machine; a second
    # tailscaled inside WSL would enrol the same host twice.
    fireproof.tailscale.enable = false;
  };
}
