{inputs, ...}: {
  flake.modules.nixos.noctalia-plugins = {
    config,
    lib,
    ...
  }: {
    config = lib.mkIf config.fireproof.desktop.enable {
      # screen_recorder's focused-window and region sources capture through gsr-kms-server,
      # which needs the capability wrapper; the default portal source works without it.
      programs.gpu-screen-recorder.enable = true;
    };
  };

  flake.modules.homeManager.noctalia-plugins = {
    config,
    lib,
    pkgs,
    ...
  }: let
    inherit (config.fireproof) dev desktop;
  in {
    config = lib.mkIf (desktop.enable && pkgs.stdenv.isLinux) {
      programs.noctalia = {
        # Plugin dependencies the session PATH lacks; obsidian, git, xdg-open, zeditor and
        # Herdr's hc/herdr-app come from the user profile.
        extraPackages = with pkgs; [slurp nix-search-tv fzf sqlite];

        settings = {
          plugins = {
            # Replaces the default git sources: plugin versions follow flake.lock, not the store.
            source = [
              {
                name = "official";
                kind = "path";
                location = "${inputs.noctalia-plugins}";
                enabled = true;
              }
              {
                name = "community";
                kind = "path";
                location = "${inputs.noctalia-community-plugins}";
                enabled = true;
              }
            ];
            enabled =
              [
                "noctalia/screen_recorder"
                # With no `herdr` binary it runs on herdr-core's `hc` and opens panes in herdr-app.
                "hy4ri/herdr"
                "knyrps/nix-search"
                "davemhammer/obsidian"
              ]
              ++ lib.optionals desktop.umbriel.enable [
                "noctalia/umbriel-companion"
                "barrulus/umbriel-shaders"
              ]
              # zeditor only exists on dev hosts.
              ++ lib.optional dev.enable "cleboost/zed-provider";
          };

          plugin_settings."davemhammer/obsidian" = {
            vault_path = "~/${config.programs.obsidian.vaults.notes.target}";
            vault_name = baseNameOf config.programs.obsidian.vaults.notes.target;
          };
        };
      };
    };
  };
}
