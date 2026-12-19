{
  flake.modules.homeManager.vodka = {
    config,
    lib,
    pkgs,
    ...
  }: {
    config = lib.mkIf (config.fireproof.desktop.enable && config.fireproof.desktop.vodka.enable && pkgs.stdenv.hostPlatform.isLinux) {
      home.packages = [pkgs.vodka];
    };
  };
}
