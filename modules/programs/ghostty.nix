{fpLib, ...}: {
  flake.modules.darwin.ghostty = {
    config,
    lib,
    ...
  }: {
    config = lib.mkIf config.fireproof.desktop.enable {
      homebrew.casks = ["ghostty"];
    };
  };

  flake.modules.homeManager.ghostty = {
    config,
    lib,
    pkgs,
    ...
  }: let
    c = config.fireproof.theme.colors;
  in {
    config = lib.mkIf config.fireproof.desktop.enable {
      programs.ghostty = {
        enable = true;
        package = fpLib.mkDarwinGuiPackage pkgs pkgs.unstable.ghostty;
        enableFishIntegration = config.programs.fish.enable;
        settings = {
          # umbriel draws its own decorations; macOS wants the native titlebar.
          window-decoration = pkgs.stdenv.hostPlatform.isDarwin;
          theme = "fireproof";
          # Retina displays make 11pt look tiny; bump it on macOS.
          font-size =
            if pkgs.stdenv.hostPlatform.isDarwin
            then 14
            else 11;
          font-family = config.fireproof.theme.font.family;
          font-feature = ["-calt" "-liga" "-clig"];
          # The single-instance handoff intermittently yields shell-less transparent windows.
          gtk-single-instance = false;
          # Linux counts idle io_uring event waits as I/O pressure.
          async-backend = lib.mkIf pkgs.stdenv.hostPlatform.isLinux "epoll";
          window-inherit-font-size = false;
          shell-integration-features = true;
          # Keyboard-first QoL: hide the pointer while typing.
          mouse-hide-while-typing = true;
          copy-on-select = false;
          # Karabiner leaves terminal Ctrl alone (Ctrl+C = SIGINT), so bind the Linux clipboard habit here.
          keybind = [
            "ctrl+shift+c=copy_to_clipboard"
            "ctrl+shift+v=paste_from_clipboard"
            "ctrl+enter=unbind"
          ];
          # Drop the desktop notification fired on every clipboard copy.
          app-notifications = "no-clipboard-copy";
          notify-on-command-finish = "unfocused";
          notify-on-command-finish-action = "bell";
          notify-on-command-finish-after = "30s";
          # umbriel clips windows to 8px rounded corners; pad the cell grid so
          # glyphs don't touch the clipped edge, and extend the bg into the pad.
          window-padding-balance = true;
          window-padding-color = "extend";
          background-opacity = 0.9;
          background-blur = true;
          scrollback-limit = 104857600; # 100 MiB
        };
        themes = {
          fireproof = {
            background = c.bg;
            cursor-color = c.fg;
            foreground = c.fg;
            palette = lib.imap0 (i: color: "${toString i}=#${color}") config.fireproof.theme.ansi;
            selection-background = c.uiAlt;
            selection-foreground = c.fg;
          };
        };
      };
    };
  };
}
