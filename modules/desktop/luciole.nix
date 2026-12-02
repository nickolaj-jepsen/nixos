{inputs, ...}: {
  flake.modules.nixos.luciole = {
    config,
    lib,
    pkgs,
    ...
  }: let
    system = pkgs.stdenv.hostPlatform.system;
    luciole = inputs.luciole.packages.${system}.default.override {
      # Luciole needs >= 1.49 for protocol XML; stable only has 1.48.
      inherit (inputs.nixpkgs-unstable.legacyPackages.${system}) wayland-protocols;
    };
  in {
    config = lib.mkIf config.fireproof.desktop.enable {
      # The portal registration also installs the application system-wide.
      xdg.portal.extraPortals = [luciole];
      # Trash and remote locations use the GVfs session services.
      services.gvfs.enable = true;
    };
  };
}
