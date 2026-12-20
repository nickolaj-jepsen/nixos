{
  flake.modules.homeManager.noctalia-ai-usage = {
    config,
    lib,
    pkgs,
    ...
  }: let
    inherit (config.fireproof) desktop dev trusted;
    c = config.fireproof.theme.colors;

    # Simple Icons (CC0).
    simpleIcon = name: hash:
      pkgs.fetchurl {
        url = "https://cdn.jsdelivr.net/npm/simple-icons@16.33.0/icons/${name}.svg";
        inherit hash;
      };

    # A `path` plugin source: one directory per plugin. ui.image draws an SVG untinted, so the
    # logos are filled here in the palette's secondary text color, as DMS tinted them.
    source = pkgs.runCommand "fireproof-noctalia-plugins" {} ''
      mkdir $out
      cp -r ${./plugin} $out/ai-usage
      chmod -R u+w $out
      icons=$out/ai-usage/icons
      sed 's/<svg /<svg fill="#fff" /' ${simpleIcon "claude" "sha256-LW/aeesY3czKNbeZ7rPOzg36vCJSDOOxCr0lZo35+pM="} > $icons/claude.svg
      sed 's/<svg /<svg fill="#fff" /' ${simpleIcon "githubcopilot" "sha256-xyweABjoSzEoxaGsQ+wr4TWsbsTrnA6hjtdkFtI/KvM="} > $icons/copilot.svg
      sed 's/<svg /<svg fill="#fff" /' ${simpleIcon "googlegemini" "sha256-piKNiEYEBAHpQaOe0XRZeF6DJNu3uHDOhCM8mz6YY6A="} > $icons/gemini.svg
      sed -i 's/"#fff"/"#${c.fgAlt}"/g' $icons/*.svg
    '';
  in {
    config = lib.mkIf (desktop.enable && pkgs.stdenv.hostPlatform.isLinux && dev.enable && trusted) {
      programs.noctalia.settings = {
        plugins = {
          source = [
            {
              name = "fireproof";
              kind = "path";
              location = "${source}";
              enabled = true;
            }
          ];
          enabled = ["fireproof/ai-usage"];
        };

        plugin_settings."fireproof/ai-usage" = {
          # Store path, so the widget doesn't depend on the shell's PATH.
          command = lib.getExe pkgs.ai-usage;
          over_pace_color = "#${c.yellow}";
          # Provider ids from ai-usage's config; a host card overrides this to keep one off the bar.
          hidden_providers = lib.mkDefault [];
        };

        # Placed on the bar in bar.nix.
        widget.ai-usage.type = "fireproof/ai-usage:bar";
      };
    };
  };
}
