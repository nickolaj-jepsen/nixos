{
  shared = {
    fireproof.trusted = true;

    fireproof.desktop.enable = true;
    fireproof.dev.enable = true;
    fireproof.dev.llm.enable = true; # RTX 5070 Ti (16 GiB): relies on the vramGiB default
    fireproof.work.enable = true;
    fireproof.scripts.tunnel-home.enable = true;
    fireproof.hardware.nvidia.enable = true;
    fireproof.claude-code.work.enable = true;
  };

  nixos = {
    # Passphrase-only LUKS (no TPM slot), so the boot prompt already needs a human.
    fireproof.desktop.autologin.enable = true;
    fireproof.desktop.boot-splash.enable = true;
    services.mullvad-vpn = {
      enable = true;
      gui.enable = true;
    };
  };

  homeManager = {pkgs, ...}: {
    home.packages = [
      pkgs.unstable.bambu-studio
      pkgs.jellyfin-media-player
      pkgs.vodka
    ];
  };
}
