{
  flake.modules.homeManager.noctalia-theme = {
    config,
    lib,
    pkgs,
    ...
  }: let
    palette = import ./_palette.nix config.fireproof.theme.colors;
  in {
    config = lib.mkIf (config.fireproof.desktop.enable && pkgs.stdenv.isLinux) {
      programs.noctalia = {
        # Dark only: without a light variant the shell uses this one for both modes.
        customPalettes.fireproof = {
          version = 2;
          dark = palette.shell // {inherit (palette) terminal;};
        };
        settings.theme = {
          mode = "dark";
          source = "custom";
          custom_palette = "fireproof";
          # Writes ~/.config/luciole/colors.toml from the same palette.
          templates.builtin_ids = ["luciole"];
        };
      };
    };
  };
}
