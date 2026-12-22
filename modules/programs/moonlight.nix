# Moonlight, the client for the desktop's Sunshine, on darwin: a Homebrew cask. No declarative
# HM half — pairing is local state.
{
  flake.modules.darwin.moonlight = {
    config,
    lib,
    ...
  }: {
    config = lib.mkIf config.fireproof.desktop.enable {
      homebrew.casks = ["moonlight"];
    };
  };
}
