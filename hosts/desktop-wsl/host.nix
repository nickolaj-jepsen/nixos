{
  shared = {
    fireproof.hostname = "desktop-wsl";
    fireproof.trusted = true;

    fireproof.dev.enable = true;
    fireproof.work.enable = true;
    fireproof.wsl.enable = true;
    fireproof.herdr-core.enable = true; # the Windows Herdr app runs its terminals in here
    fireproof.herdr-core.windowsHome = "/mnt/c/Users/nicko";
    fireproof.dev.clickhouse.enable = false; # 1.3 GB (drags in lld + llvm); query ao's ClickHouse over SSH
    # Unused here, and half the closure: rustc + llvm, a Chromium, two CLIs.
    fireproof.dev.rust.enable = false;
    fireproof.dev.pi.agent-browser.enable = false;
    fireproof.dev.codex.enable = false;
    fireproof.dev.copilot.enable = false;
    fireproof.dev.mdfried.enable = false;

    # The Windows-side Tailscale client already covers this machine; a second
    # tailscaled inside WSL would enrol the same host twice.
    fireproof.tailscale.enable = false;
  };

  homeManager = {lib, ...}: {
    programs.ssh.settings."bastion.ao" = {
      ProxyJump = lib.mkForce null;
    };
  };
}
