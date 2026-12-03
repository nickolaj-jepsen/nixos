{
  flake.modules.homeManager.noctalia-theme = {
    config,
    lib,
    pkgs,
    ...
  }: let
    palette = import ./_palette.nix config.fireproof.theme.colors;
  in {
    config = lib.mkIf (config.fireproof.desktop.enable && pkgs.stdenv.hostPlatform.isLinux) {
      programs.noctalia = {
        # Dark only: without a light variant the shell uses this one for both modes.
        customPalettes.fireproof = {
          version = 2;
          dark = palette.shell // {inherit (palette) terminal;};
        };
        settings = {
          theme = {
            mode = "dark";
            source = "custom";
            custom_palette = "fireproof";
            # Writes ~/.config/luciole/colors.toml from the same palette.
            templates.builtin_ids = ["luciole"];
          };

          # The DMS look this replaced: 8 px corners, popouts that float beside the bar button,
          # lightly translucent, with no outline fighting the near-black palette.
          shell = {
            corner_radius_scale = 0.67;
            panel = {
              # glass let windows behind read through the panel; soft keeps it a tint.
              transparency_mode = "soft";
              borders = false;
              control_center_placement = "floating";
              control_center_position = "top_right";
              open_near_click_control_center = true;
              session_placement = "floating";
              session_position = "center";
            };
          };
          notification.border = false;
          osd.border = false;
        };
      };
    };
  };
}
