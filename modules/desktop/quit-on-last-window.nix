# Quit apps on darwin when their last window closes, which macOS has no setting for.
{
  flake.modules.darwin.quit-on-last-window = {
    config,
    lib,
    pkgs,
    ...
  }: let
    log = "/Users/${config.fireproof.username}/Library/Logs/quit-on-last-window.log";
    # Apps that do useful work without a window. Every other app in the Dock quits.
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
    config = lib.mkIf config.fireproof.desktop.enable {
      environment.systemPackages = [pkgs.quit-on-last-window]; # for --status

      launchd.user.agents.quit-on-last-window = {
        command = "${lib.getExe pkgs.quit-on-last-window} ${lib.escapeShellArgs keep}";
        serviceConfig = {
          RunAtLoad = true;
          # Not on failure: it exits when macOS lacks the call it needs, and `just switch` reports that.
          KeepAlive.Crashed = true;
          StandardOutPath = log;
          StandardErrorPath = log;
        };
      };
    };
  };
}
