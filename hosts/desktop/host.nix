{
  shared = {
    fireproof.hostname = "desktop";
    fireproof.trusted = true;

    fireproof.desktop.enable = true;
    # The greeter picks between niri and umbriel, so no silent sign-in.
    fireproof.desktop.alwaysGreeter.enable = true;
    fireproof.desktop.boot-splash.enable = true;
    fireproof.desktop.umbriel.enable = true;
    fireproof.desktop.bambu-studio.enable = true;
    fireproof.desktop.jellyfin-media-player.enable = true;
    fireproof.desktop.mullvad.enable = true;
    fireproof.dev.enable = true;
    # Same LAN, so no jump through homelab.
    fireproof.dev.agent-hub.remotes.minilab.ProxyJump = "none";
    fireproof.dev.agent-hub.viewers = ["laptop"];
    fireproof.dev.clickhouse.enable = false; # query ao's ClickHouse over SSH; no local client needed on desktop
    fireproof.dev.llm.enable = true; # RTX 5070 Ti (16 GiB): relies on the vramGiB default
    fireproof.work.enable = true;
    fireproof.scripts.tunnel-home.enable = true;
    fireproof.hardware.nvidia.enable = true;
    fireproof.claude-code.work.enable = true;
    fireproof.networkd.enable = true;
  };

  homeManager = {lib, ...}: {
    programs.ssh.settings."bastion.ao" = {
      ProxyJump = lib.mkForce null;
    };
  };
}
