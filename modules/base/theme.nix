# The colors of the fireproof-design input; emitted to all classes so HM can read them without an osConfig bridge.
{inputs, ...}: let
  design = inputs.fireproof-design.lib.theme.dark;
  ansi = with design.colors; [
    black
    redAlt
    greenAlt
    yellowAlt
    blueAlt
    magentaAlt
    cyanAlt
    fg
    muted
    red
    green
    yellow
    blue
    magenta
    cyan
    whiteAlt
  ];

  themeModule = {
    lib,
    pkgs,
    ...
  }: {
    options.fireproof.theme = lib.mkOption {
      type = lib.types.attrsOf lib.types.anything;
      readOnly = true;
      default = {
        inherit (design) colors roles syntax;
        inherit ansi;
        font = rec {
          package = pkgs.openmono-nerd;
          family = "OpenMono Nerd";
          # OpenMono Nerd already gives icons and text the same cell width.
          monoFamily = family;
          regularFile = "${package}/share/fonts/truetype/OpenMonoNerd-Regular.ttf";
        };
      };
      description = "Read-only Fireproof design palette, roles, syntax colors, ANSI palette, and font metadata.";
    };
  };
in {
  flake.modules.nixos.theme = themeModule;
  flake.modules.homeManager.theme = themeModule;
  flake.modules.darwin.theme = themeModule;
}
