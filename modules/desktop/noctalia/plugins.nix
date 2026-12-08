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
    config = lib.mkIf (desktop.enable && pkgs.stdenv.hostPlatform.isLinux) {
      programs.noctalia = {
        # Plugin dependencies the session PATH lacks; git, xdg-open and zeditor come from the
        # user profile. A wrapper, not a rebuild: home-manager's module has no extraPackages.
        package = pkgs.symlinkJoin {
          name = "${pkgs.noctalia.name}-wrapped";
          paths = [pkgs.noctalia];
          nativeBuildInputs = [pkgs.makeWrapper];
          postBuild = ''
            wrapProgram $out/bin/noctalia \
              --prefix PATH : ${lib.makeBinPath (with pkgs; [slurp nix-search-tv fzf sqlite])}
          '';
          inherit (pkgs.noctalia) meta;
        };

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
                # No bar widget: `noctalia msg plugin noctalia/screen_recorder:service all toggle`.
                "noctalia/screen_recorder"
                "knyrps/nix-search"
                "barrulus/umbriel-shaders"
              ]
              # zeditor only exists on dev hosts.
              ++ lib.optional dev.enable "cleboost/zed-provider";
          };
        };
      };
    };
  };
}
