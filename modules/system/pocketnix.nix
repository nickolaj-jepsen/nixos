# A pocketnix guest: the pocketnix module owns the AVF contract (Google's guest
# kernel, the disk image, first boot, the agent); this leaf wires the user,
# forwards and the terminal's look to the rest of the config.
{inputs, ...}: {
  flake.modules.nixos.pocketnix = {
    config,
    lib,
    ...
  }: let
    c = config.fireproof.theme.colors;
    inherit (config.fireproof.theme) font;
  in {
    imports = [inputs.pocketnix.nixosModules.default];

    config = lib.mkIf config.fireproof.pocketnix.enable {
      pocketnix.guest = {
        enable = true;
        user = config.fireproof.username;
        # Bound on the phone's 127.0.0.1: reach it with `adb forward tcp:2222 tcp:2222`.
        forwards.ssh = {
          guestPort = 22;
          hostPort = 2222;
        };
        gui = {
          inherit (config.fireproof.gui) enable;
          # Desktop layouts; phone density leaves them a column wide.
          appDefaults = lib.genAttrs ["firefox" "sublime_merge" "dev.proofread.Proofread"] (_: {size = "compact";});
        };
        terminal = {
          profiles = {
            shell = {};
            # Its server outlives the app's tabs, which die with the app process.
            zellij.command = "zellij attach --create main";
          };
          # The same palette as the desktop terminal's fireproof theme.
          theme.colors = lib.mapAttrs (_: v: "#${v}") ({
              background = c.bg;
              foreground = c.fg;
              cursor = c.fg;
            }
            // lib.listToAttrs (lib.imap0 (i: color: lib.nameValuePair "color${toString i}" color) config.fireproof.theme.ansi));
          theme.fontFamily = {
            inherit (font) package;
            family = font.monoFamily;
          };
        };
      };
    };
  };
}
