# A small graphical session for the image, built from the desktop's own leaves. It starts only
# when `desktop` is typed, so broken graphics never block a repair from the text console.
{
  config,
  lib,
  pkgs,
  inputs,
  ...
}: let
  inherit (inputs.self) modules;
  inherit (config.fireproof) username;

  # gparted's own script goes through pkexec, which drops the Wayland socket from the
  # environment, and there is no XWayland to fall back to. Its menu entry names that script
  # by store path.
  gparted = pkgs.symlinkJoin {
    inherit (pkgs.gparted) name;
    paths = [pkgs.gparted];
    postBuild = ''
      rm $out/bin/gparted $out/share/applications/gparted.desktop
      cat > $out/bin/gparted <<'EOF'
      #!${pkgs.runtimeShell}
      exec sudo --preserve-env=WAYLAND_DISPLAY,XDG_RUNTIME_DIR GTK_THEME=Adwaita:dark ${pkgs.gparted}/bin/gparted "$@"
      EOF
      chmod +x $out/bin/gparted
      substitute ${pkgs.gparted}/share/applications/gparted.desktop $out/share/applications/gparted.desktop \
        --replace-fail ${pkgs.gparted}/bin/gparted gparted
    '';
  };
in {
  imports = [
    modules.nixos.fonts
    modules.nixos.firefox-settings
    modules.nixos.umbriel
    modules.nixos.luciole
  ];

  fireproof.desktop.enable = true;

  # CJK, unifont and freefont, for a stick that has to stay small.
  fonts.enableDefaultPackages = lib.mkForce false;
  # The minimal installer turns it off, and every app falls back to DejaVu.
  fonts.fontconfig.enable = true;
  programs.dconf.enable = true;

  environment.systemPackages = [
    (pkgs.writeShellScriptBin "desktop" ''
      if [ "$(id -u)" -eq 0 ]; then
        echo "Run it as '${username}', not as root." >&2
        exit 1
      fi
      if [ "''${1:-}" = "--software" ]; then
        export LIBGL_ALWAYS_SOFTWARE=1
        export GALLIUM_DRIVER=llvmpipe
      fi
      exec start-umbriel
    '')
    gparted
    pkgs.gnome-disk-utility
  ];
  services.udisks2.enable = true;
  # Trash and network shares for Luciole, which bring Samba along.
  services.gvfs.enable = lib.mkForce false;
  # 350 MB of voices.
  services.speechd.enable = lib.mkForce false;

  home-manager.users.${username} = {
    imports = with modules.homeManager; [
      clipboard
      gtk
      kitty
      firefox-search
      firefox-settings
      umbriel-settings
      # umbriel-settings' terminal bind runs it.
      niri-dynamic-workspaces
      noctalia
      noctalia-bar
      noctalia-theme
      noctalia-workspaces
    ];
    fireproof.desktop.enable = true;
    programs.noctalia.settings = {
      # A long repair shouldn't lock. The live user's password is empty: any text unlocks.
      idle.behavior.lock.enabled = lib.mkForce false;
      weather.enabled = lib.mkForce false;
    };
    # Every boot is a first run.
    programs.firefox.profiles.default = {
      extensions.packages = with pkgs.firefox-addons; [
        bitwarden
        ublock-origin
        kagi-search
      ];
      settings = {
        "browser.startup.homepage" = lib.mkForce "about:blank";
        "browser.aboutwelcome.enabled" = false;
        # Otherwise each extension waits to be approved by hand.
        "extensions.autoDisableScopes" = 0;
      };
    };
  };
}
