{
  flake.modules.homeManager.tilt = {
    config,
    lib,
    pkgs,
    ...
  }: {
    config = lib.mkIf (config.fireproof.dev.enable && config.fireproof.dev.profile == "full") {
      home.packages = [
        pkgs.unstable.tilt
      ];
    };
  };
}
