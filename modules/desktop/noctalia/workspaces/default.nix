{fpLib, ...}: {
  flake.modules.homeManager.noctalia-workspaces = {
    config,
    lib,
    pkgs,
    ...
  }: let
    # A `path` plugin source: one directory per plugin.
    source = pkgs.runCommand "fireproof-noctalia-workspaces" {} ''
      mkdir $out
      cp -r ${./plugin} $out/workspaces
    '';
  in {
    config = lib.mkIf (config.fireproof.desktop.enable && pkgs.stdenv.hostPlatform.isLinux) {
      programs.noctalia.settings = {
        plugins = {
          source = [
            {
              name = "fireproof-workspaces";
              kind = "path";
              location = "${source}";
              enabled = true;
            }
          ];
          enabled = ["fireproof/workspaces"];
        };

        # Placed on the bar in bar.nix.
        widget = {
          static-workspaces.type = "fireproof/workspaces:pills";

          dynamic-workspaces = {
            type = "fireproof/workspaces:pills";
            dynamic = true;
            titles = lib.removePrefix "%t/" fpLib.ndwUmbrielInclude.path;
            # niri-dynamic-workspaces' three verbs, anywhere on the widget but a left click on a pill.
            actions = {
              left = "exec niri-dynamic-workspaces switch";
              middle = "exec niri-dynamic-workspaces move-window";
              right = "exec niri-dynamic-workspaces delete";
            };
          };
        };
      };
    };
  };
}
