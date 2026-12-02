# First deploy: `just secret enrol macbook` on the Mac, then `just secret rekey`.
# Until darwin-rebuild is on PATH:
# `nix run nix-darwin/nix-darwin-26.11#darwin-rebuild -- switch --flake .#macbook`.
# Review homebrew.onActivation.cleanup first. Enable Remote Login with
# `sudo systemsetup -setremotelogin on`; Nix only manages sshd's config.
{
  class = "darwin";

  shared = {
    fireproof.trusted = true;

    # One toggle, like a Linux desktop: pulls in the full GUI roster plus the
    # Mac-only casks; the Linux-only DE is isLinux-gated out. Tailscale rides the
    # always-on tailscale leaf's darwin half. InputLeap is omitted — no Homebrew cask exists.
    fireproof.desktop.enable = true;
    fireproof.dev.enable = true;
    fireproof.work.enable = true;
    fireproof.claude-code.work.enable = true;

    # chromium: Linux-only here; the Mac browser-extra is google-chrome's cask.
    fireproof.desktop.chromium.enable = false;
  };

  darwin.system.stateVersion = 7;
  homeManager = {lib, ...}: {
    home.stateVersion = "24.11";
    # Real app copies Spotlight indexes (vscode); the default only from stateVersion 25.11.
    targets.darwin.copyApps.enable = true;
    targets.darwin.linkApps.enable = false;

    # bastion.ao's public IP doesn't answer SSH from here; reach dev-01 straight
    # over the work tailnet. The alias reuses the known_hosts entry (same host key).
    programs.ssh.settings."dev.ao" = {
      HostName = lib.mkForce "dev-01.tailb0b287.ts.net";
      HostKeyAlias = "192.168.2.28";
      ProxyJump = lib.mkForce null;
    };
  };
}
