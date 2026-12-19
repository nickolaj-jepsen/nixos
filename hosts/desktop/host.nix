{
  shared = {
    fireproof.hostname = "desktop";
    fireproof.trusted = true;

    fireproof.desktop.enable = true;
    # Passphrase-only LUKS (no TPM slot), so the boot prompt already needs a human.
    fireproof.desktop.autologin.enable = true;
    fireproof.desktop.boot-splash.enable = true;
    fireproof.desktop.bambu-studio.enable = true;
    fireproof.desktop.jellyfin-media-player.enable = true;
    fireproof.desktop.mullvad.enable = true;
    fireproof.desktop.vodka.enable = true;
    fireproof.dev.enable = true;
    fireproof.dev.clickhouse.enable = false; # query ao's ClickHouse over SSH; no local client needed on desktop
    fireproof.dev.llm.enable = true; # RTX 5070 Ti (16 GiB): relies on the vramGiB default
    fireproof.work.enable = true;
    fireproof.scripts.tunnel-home.enable = true;
    fireproof.hardware.nvidia.enable = true;
    fireproof.claude-code.work.enable = true;
  };

  homeManager = {lib, ...}: {
    programs.ssh.settings."bastion.ao" = {
      ProxyJump = lib.mkForce null;
    };
  };
}
