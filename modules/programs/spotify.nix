# Spotify GUI + spotify-player TUI. On darwin the GUI is a Homebrew cask; the
# Linux desktop gets the nixpkgs GUI plus the spotify-player TUI (credentials secret
# decrypted HM-side to a fixed cache path — see modules/base/secrets).
{
  flake.modules.darwin.spotify = {
    config,
    lib,
    ...
  }: {
    config = lib.mkIf config.fireproof.desktop.enable {
      homebrew.casks = ["spotify"];
    };
  };

  flake.modules.homeManager.spotify = {
    config,
    lib,
    pkgs,
    ...
  }: {
    config = lib.mkIf (config.fireproof.desktop.enable && pkgs.stdenv.hostPlatform.isLinux) {
      home.packages = [pkgs.spotify];

      age.secrets.spotify-player = {
        file = ../../secrets/spotify-player.age;
        description = "Cached Spotify credentials";
        issuer = "Spotify";
        roll = "manual";
        path = "${config.home.homeDirectory}/.cache/spotify-player/credentials.json";
        mode = "0600";
      };

      programs.spotify-player.enable = true;
    };
  };
}
