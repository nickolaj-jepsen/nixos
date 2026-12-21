# Pi Roam's server (https://pi.dev/roam), from upstream's own build. It is not on
# npm and needs a newer Node and esbuild than nixpkgs has, so this is the layout
# its installer (https://pi.dev/roam/install.sh) makes: one build folder holding
# the JavaScript, the Node and esbuild it was tested with, and pi-env's daemons.
# ./manifest.json is the stable channel's; it names every piece by
# file and checksum, so no hashes live here.
{
  lib,
  stdenv,
  fetchurl,
  patchelf,
  runtimeShell,
}: let
  manifest = lib.importJSON ./manifest.json;
  systems = {
    x86_64-linux = "linux-x64";
    aarch64-linux = "linux-arm64";
  };
  fetch = piece:
    fetchurl {
      url = "https://dl.earendil.com/pi-roam/stable/files/${piece.file}";
      inherit (piece) sha256;
    };
  # The server puts its daemon on each SSH host a session works on, so it carries
  # one for every kind of host in the fleet, not only its own.
  daemons = lib.filterAttrs (system: _: lib.hasPrefix "linux-" system || lib.hasPrefix "darwin-" system) manifest.pieces.piEnv;
in
  stdenv.mkDerivation {
    pname = "pi-roam";
    version = manifest.build;

    dontUnpack = true;
    # Nothing in the 37k files of node_modules needs fixing up.
    dontStrip = true;
    dontPatchELF = true;
    dontPatchShebangs = true;

    nativeBuildInputs = [patchelf];

    installPhase = ''
      runHook preInstall
      build=$out/libexec/pi-roam
      mkdir -p $build/node $build/pi-env $out/bin
      tar -xzf ${fetch manifest.pieces.pi-roam} -C $build
      tar -xzf ${fetch manifest.pieces.node.${systems.${stdenv.hostPlatform.system}}} -C $build/node
      ${lib.concatMapStrings (piece: "tar -xzf ${fetch piece} -C $build/pi-env\n") (lib.attrValues daemons)}
      # nodejs.org's binary; libatomic comes from gcc here, not from the Debian copy beside it.
      rm -r $build/node/lib
      patchelf \
        --set-interpreter "$(cat $NIX_CC/nix-support/dynamic-linker)" \
        --set-rpath ${lib.makeLibraryPath [stdenv.cc.cc.lib]} \
        $build/node/bin/node
      # Upstream's launcher finds the build through ~/.local/bin's link; this one is the build's.
      rm -r $build/bin
      cat > $out/bin/pi-roam <<EOF
      #!${runtimeShell}
      exec $build/node/bin/node $build/node_modules/@earendil-works/pi-roam/dist/pi-roam.js "\$@"
      EOF
      chmod +x $out/bin/pi-roam
      runHook postInstall
    '';

    doInstallCheck = true;
    installCheckPhase = ''
      runHook preInstallCheck
      test "$($out/libexec/pi-roam/node/bin/node --version)" = ${manifest.node}
      $out/libexec/pi-roam/node_modules/@esbuild/${systems.${stdenv.hostPlatform.system}}/bin/esbuild --version
      runHook postInstallCheck
    '';

    meta = {
      description = "Pi Roam: a Pi server reached from a browser";
      homepage = "https://pi.dev/roam";
      license = lib.licenses.mit;
      sourceProvenance = [lib.sourceTypes.binaryNativeCode lib.sourceTypes.binaryBytecode];
      platforms = lib.attrNames systems;
      mainProgram = "pi-roam";
    };
  }
