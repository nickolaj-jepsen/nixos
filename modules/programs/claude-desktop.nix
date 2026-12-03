{
  flake.modules.darwin.claude-desktop = {
    config,
    lib,
    ...
  }: {
    config = lib.mkIf config.fireproof.desktop.enable {
      homebrew.casks = ["claude"];
    };
  };

  flake.modules.homeManager.claude-desktop = {
    config,
    lib,
    pkgs,
    ...
  }: {
    config = lib.mkIf (config.fireproof.desktop.enable && pkgs.stdenv.hostPlatform.isLinux) {
      home.packages = [pkgs.claude-desktop];
      # Self-registered at launch; declared so the managed mimeapps.list keeps it.
      xdg.mimeApps.defaultApplications."x-scheme-handler/claude" = "com.anthropic.Claude.desktop";
    };
  };
}
