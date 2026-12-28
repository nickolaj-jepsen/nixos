{inputs, ...}: {
  flake.modules.darwin.homebrew = {
    config,
    lib,
    ...
  }: {
    imports = [inputs.nix-homebrew.darwinModules.nix-homebrew];

    # nix-homebrew owns the brew install + pinned taps; homebrew.* (below) the casks.
    nix-homebrew = {
      enable = true;
      # Only needed for an Intel-only brew/cask (Rosetta /usr/local prefix).
      enableRosetta = false;
      user = config.fireproof.username;
      mutableTaps = false;
      taps = {
        "homebrew/homebrew-core" = inputs.homebrew-core;
        "homebrew/homebrew-cask" = inputs.homebrew-cask;
      };
    };

    homebrew = {
      enable = true;
      taps = builtins.attrNames config.nix-homebrew.taps;
      # Zero-config Mac-only casks live here; configured apps declare their cask beside their HM leaf.
      casks =
        lib.optionals config.fireproof.desktop.enable [
          "google-chrome"
          "handy"
          "moonlight"
          "whatcable"
        ]
        ++ lib.optional (config.fireproof.desktop.enable && config.fireproof.work.enable) "linear";
      # Prune undeclared brew packages (without zapping data); review before first switch.
      onActivation.cleanup = "uninstall";
      # Move casks to the pinned tap's version; brew still skips self-updating ones.
      onActivation.upgrade = true;
    };
  };
}
