# Hammerspoon on darwin, only to quit apps when their last window closes. macOS
# has no setting for it. Accessibility must be granted by hand: Nix cannot.
# Off: ../quit-on-last-window.nix does this without Hammerspoon or the grant.
{
  flake.modules.darwin.hammerspoon = {
    config,
    lib,
    ...
  }: {
    options.fireproof.desktop.hammerspoon.enable = lib.mkEnableOption "Hammerspoon, to quit apps when their last window closes";

    config = lib.mkIf config.fireproof.desktop.hammerspoon.enable {
      homebrew.casks = ["hammerspoon"];
      fireproof.desktop.autostart = ["Hammerspoon"];
      system.defaults.CustomUserPreferences."org.hammerspoon.Hammerspoon" = {
        MJConfigFile = "~/.config/hammerspoon/init.lua";
        MJShowDockIconKey = false;
        SUEnableAutomaticChecks = false; # the pinned cask tap moves the version
      };
    };
  };

  flake.modules.homeManager.hammerspoon = {
    config,
    lib,
    pkgs,
    ...
  }: let
    # Apps that do useful work without a window. Everything else in the Dock quits.
    keep = [
      "com.apple.finder"
      "com.bitwarden.desktop"
      "com.microsoft.Outlook"
      "com.microsoft.teams2"
      "com.mitchellh.ghostty"
      "com.pais.handy"
      "com.spotify.client"
      "com.tinyspeck.slackmacgap"
      "dev.herdr.app"
      "io.tailscale.ipn.macsys"
    ];
  in {
    options.fireproof.desktop.hammerspoon.enable = lib.mkEnableOption "Hammerspoon's configuration";

    config = lib.mkIf (config.fireproof.desktop.hammerspoon.enable && pkgs.stdenv.hostPlatform.isDarwin) {
      xdg.configFile."hammerspoon/init.lua".text = ''
        local keep = ${lib.generators.toLua {} (lib.genAttrs keep (_: true))}

        ${builtins.readFile ./quit-on-last-window.lua}
      '';
    };
  };
}
