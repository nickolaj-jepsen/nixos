# VODKA, an Xbox Series compatibility layer, run through umu and GE-Proton. Upstream ships a
# prebuilt launcher that calls /usr/bin tools by path, so it runs in the Steam FHS environment.
# Upstream lives at git.vodka.build; GitHub release downloads return 451.
{
  lib,
  fetchzip,
  makeDesktopItem,
  proton-ge-bin,
  runCommandLocal,
  steam,
  umu-launcher-unwrapped,
  writeShellScript,
}: let
  version = "0.9.1";

  release = fetchzip {
    url = "https://git.vodka.build/skuza/vodka/releases/download/v${version}/vodka-linux-x86_64.tar.gz";
    hash = "sha256-CM07qfZndpBK0jv9Vfy6cziCAbGWcAhZ3gVp+FL1w2k=";
  };

  # The launcher reads the GPU from /usr/bin/nvidia-smi, which must match the running driver.
  nvidia-smi = runCommandLocal "nvidia-smi-link" {} ''
    mkdir -p $out/bin
    ln -s /run/current-system/sw/bin/nvidia-smi $out/bin/nvidia-smi
  '';

  # The launcher installs the shader compiler and GPU runtimes beside itself and refuses
  # symlinked scripts, so it needs a writable copy. An update replaces only upstream's files.
  start = writeShellScript "vodka-start" ''
    set -euo pipefail
    app="''${XDG_DATA_HOME:-$HOME/.local/share}/vodka/app"
    if [[ "$(cat "$app/.nix-source" 2>/dev/null)" != "${release}" ]]; then
      mkdir -p "$app"
      rm -rf "$app/linux" "$app/shader-replace"
      cp -rT --reflink=auto --remove-destination --no-preserve=mode,ownership "${release}" "$app"
      chmod +x "$app/vodka-launcher"
      printf '%s\n' "${release}" > "$app/.nix-source"
    fi
    case "''${1:-}" in
      run | setup)
        script=$1
        shift
        exec bash "$app/linux/$script.sh" "$@"
        ;;
      *) exec "$app/vodka-launcher" "$@" ;;
    esac
  '';

  desktopItem = makeDesktopItem {
    name = "vodka";
    desktopName = "VODKA";
    comment = "Xbox Series compatibility layer";
    exec = "vodka";
    icon = "applications-games";
    categories = ["Game"];
  };
in
  steam.buildRuntimeEnv {
    pname = "vodka";
    inherit version;

    extraPkgs = pkgs: [
      umu-launcher-unwrapped
      nvidia-smi
      pkgs.cabextract
      pkgs.curl
      pkgs.vulkan-tools
      pkgs.xdg-utils
      pkgs.gtk3
      pkgs.webkitgtk_4_1
      pkgs.libsoup_3
      pkgs.glib-networking
    ];
    extraProfile = ''
      export PROTONPATH="''${PROTONPATH:-${proton-ge-bin.steamcompattool}}"
    '';

    executableName = "vodka";
    runScript = start;
    # umu and the game outlive the launcher.
    dieWithParent = false;

    extraInstallCommands = ''
      mkdir -p $out/share
      ln -s ${desktopItem}/share/applications $out/share/applications
    '';

    meta = {
      description = "Xbox Series compatibility layer and launcher";
      homepage = "https://git.vodka.build/skuza/vodka";
      sourceProvenance = [lib.sourceTypes.binaryNativeCode];
      mainProgram = "vodka";
      platforms = ["x86_64-linux"];
    };
  }
