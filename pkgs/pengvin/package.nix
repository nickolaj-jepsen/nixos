# PengVIn's unstable channel, read through Radicle's HTTPS mirror. The delegate namespace
# is intentional: the repository's default ref does not select its signed release branch.
{inputs}: let
  pkgs = import inputs.nixpkgs-unstable {system = "x86_64-linux";};
  inherit (pkgs) lib;

  # The launcher links AWS-LC. Upstream's flake doesn't provide it, and nixpkgs' Rust hooks
  # refuse the vendored copy. Taken from upstream's Nixpkgs, which builds the rest.
  upstream = inputs.pengvin.packages.x86_64-linux.default.overrideAttrs (old: {
    buildInputs = old.buildInputs ++ [inputs.pengvin.inputs.nixpkgs.legacyPackages.x86_64-linux.aws-lc];
  });
  rev = builtins.substring 0 12 inputs.pengvin.rev;
  version = "${upstream.version}-unstable-${rev}";

  runtimeTools = with pkgs; [
    kmod
    spirv-tools
    xdg-utils
    xz
  ];

  launcherDesktop = pkgs.makeDesktopItem {
    name = "pengvin";
    desktopName = "PengVIn Launcher";
    comment = "Set up and run the title";
    exec = "pengvin gui";
    icon = "pengvin";
    categories = ["Game"];
    startupWMClass = "pengvin";
  };

  titleDesktop = pkgs.makeDesktopItem {
    name = "pengvin-title";
    desktopName = "PengVIn Title";
    exec = "pengvin run";
    icon = "pengvin-title";
    noDisplay = true;
    startupWMClass = "pengvin-title";
  };
in
  pkgs.runCommand "pengvin-${version}" {
    inherit version;
    nativeBuildInputs = [pkgs.makeWrapper];
    meta =
      upstream.meta
      // {
        description = "Experimental Xbox Series compatibility layer with NVIDIA NVK preview support";
        homepage = "https://radicle.network/nodes/oak.radicle.garden/rad:z2K8fticzSEZb5PF9YDFk2GHY3V3b";
      };
    passthru = {inherit upstream;};
  } ''
    mkdir -p $out/bin $out/share/applications

    # NixOS's setuid wrappers and system tools are not in PengVIn's upstream wrapper PATH.
    makeWrapper ${upstream}/bin/pengvin $out/bin/pengvin \
      --prefix PATH : /run/wrappers/bin:/run/current-system/sw/bin \
      --suffix PATH : ${lib.makeBinPath runtimeTools}

    ln -s ${launcherDesktop}/share/applications/pengvin.desktop $out/share/applications/pengvin.desktop
    ln -s ${titleDesktop}/share/applications/pengvin-title.desktop $out/share/applications/pengvin-title.desktop

    install -Dm644 ${inputs.pengvin}/crates/pengvin-gui/assets/icon-256.png $out/share/icons/hicolor/256x256/apps/pengvin.png
    install -Dm644 ${inputs.pengvin}/crates/pengvin-gui/assets/icon-512.png $out/share/icons/hicolor/512x512/apps/pengvin.png
    install -Dm644 ${inputs.pengvin}/crates/pengvin-gui/assets/title-256.png $out/share/icons/hicolor/256x256/apps/pengvin-title.png
    install -Dm644 ${inputs.pengvin}/crates/pengvin-gui/assets/title-512.png $out/share/icons/hicolor/512x512/apps/pengvin-title.png
  ''
