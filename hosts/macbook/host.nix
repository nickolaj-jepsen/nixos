# First deploy: `just secret enrol macbook` on the Mac, then `just secret rekey`.
# Until darwin-rebuild is on PATH:
# `nix run nix-darwin/nix-darwin-26.11#darwin-rebuild -- switch --flake .#macbook`.
# Review homebrew.onActivation.cleanup first. Enable Remote Login with
# `sudo systemsetup -setremotelogin on`; Nix only manages sshd's config.
# Colima uses --vz-rosetta: install Rosetta 2 once with `softwareupdate --install-rosetta`.
{
  class = "darwin";

  shared = {
    fireproof.trusted = true;
    fireproof.hardware.laptop = true;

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

  darwin = {
    system.stateVersion = 7;

    # Not ours to declare: the employer's MDM installs these, and Chrome its updater.
    fireproof.drift.ignore = {
      apps = ["Company Portal" "HP Secure Print" "Microsoft *" "OneDrive" "Recordly" "TeamViewerHost" "Trace"];
      loginItems = ["HP Secure Print" "OneDrive*" "com.google.*" "com.microsoft.*" "com.pharos.*" "com.teamviewer.*"];
    };
  };
  homeManager = {lib, ...}: let
    # bastion.ao's public IP doesn't answer SSH from here, so reach each box
    # straight over the work tailnet. The alias keeps the known_hosts entry of
    # the address the shared config uses (same host key).
    viaTailnet = device: alias: {
      HostName = lib.mkForce "${device}.tailb0b287.ts.net";
      HostKeyAlias = alias;
      ProxyJump = lib.mkForce null;
    };
  in {
    home.stateVersion = "24.11";
    # Real app copies Spotlight indexes (herdr-desktop); the default only from stateVersion 25.11.
    targets.darwin.copyApps.enable = true;
    targets.darwin.linkApps.enable = false;

    programs.ssh.settings = {
      "dev.ao" = viaTailnet "dev-01" "192.168.2.28";
      "flex.ao" = viaTailnet "flex-app-v01" "192.168.2.5";
      "staging.ao" = viaTailnet "staging-v01" "172.16.2.102";
      # The tailnet device named "bastion" is scw.ao, not bastion.ao.
      "scw.ao" = viaTailnet "bastion" "51.15.81.1";
      # ClickHouse only takes SSH from allowlisted IPs; scw.ao is one.
      "clickhouse.ao".ProxyJump = "scw.ao";
    };
  };
}
