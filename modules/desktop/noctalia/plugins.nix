{inputs, ...}: {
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
              --prefix PATH : ${lib.makeBinPath (with pkgs; [nix-search-tv fzf sqlite])}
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
              ["knyrps/nix-search"]
              # zeditor only exists on dev hosts.
              ++ lib.optional dev.enable "cleboost/zed-provider";
          };
        };
      };
    };
  };
}
