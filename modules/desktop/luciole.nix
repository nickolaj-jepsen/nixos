{inputs, ...}: {
  flake.modules.nixos.luciole = {
    config,
    lib,
    pkgs,
    ...
  }: let
    luciole = inputs.luciole.packages.${pkgs.stdenv.hostPlatform.system}.default;
  in {
    config = lib.mkIf config.fireproof.desktop.enable {
      # The portal registration also installs the application system-wide.
      xdg.portal.extraPortals = [luciole];
      # Trash and remote locations use the GVfs session services.
      services.gvfs.enable = true;
    };
  };
}
