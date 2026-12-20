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
    # Every LUKS slot takes a passphrase or PIN, so the boot prompt already needs a human. Never
    # enroll a TPM slot without a PIN.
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
