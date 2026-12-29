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
    fireproof.claude-code.usage-report.enable = true;
  };

  nixos = {
    # Every LUKS slot takes a passphrase or PIN, so the boot prompt already needs a human. Never
    # enroll a TPM slot without a PIN.
    fireproof.desktop.autologin.enable = true;
    fireproof.desktop.sunshine.enable = true;
    services.sunshine.applications.apps = [
      {
        name = "PengVIn";
        detached = ["umbriel msg spawn pengvin gui"];
      }
    ];
    services.mullvad-vpn = {
      enable = true;
      gui.enable = true;
    };
  };

  homeManager = {pkgs, ...}: {
    home.packages = [
      # The 3D viewport stays blank on NVIDIA's GL, so render through Mesa's zink.
      # Same variables as nixpkgs' withNvidiaGLWorkaround, which misses the binary cache.
      # https://github.com/NixOS/nixpkgs/issues/498311
      (pkgs.symlinkJoin {
        name = "${pkgs.unstable.bambu-studio.name}-zink";
        paths = [pkgs.unstable.bambu-studio];
        nativeBuildInputs = [pkgs.makeWrapper];
        postBuild = ''
          wrapProgram $out/bin/bambu-studio \
            --set __GLX_VENDOR_LIBRARY_NAME mesa \
            --set __EGL_VENDOR_LIBRARY_FILENAMES /run/opengl-driver/share/glvnd/egl_vendor.d/50_mesa.json \
            --set MESA_LOADER_DRIVER_OVERRIDE zink \
            --set GALLIUM_DRIVER zink
        '';
      })
      # Discord refuses to start once it is too old, and nixpkgs disables its updater.
      pkgs.unstable.discord
      pkgs.jellyfin-media-player
      pkgs.pengvin
    ];
  };
}
