{
  flake.modules.homeManager.noctalia-scratchpad = {
    config,
    lib,
    pkgs,
    ...
  }: let
    # One button per scratchpad in umbriel/settings.nix. A new one there gets the plugin's
    # default glyph and its own name as the tooltip until it is given a look here.
    scratchpads = map (s: s.name) (config.programs.umbriel.settings.scratchpad or []);
    look = {
      zed = {
        glyph = "notes";
        label = "Scratch note";
      };
      sublime-merge = {
        glyph = "git-merge";
        label = "Sublime Merge";
      };
      proofread = {
        glyph = "git-pull-request";
        label = "Proofread";
      };
    };

    # A `path` plugin source: one directory per plugin.
    source = pkgs.runCommand "fireproof-noctalia-scratchpad" {} ''
      mkdir $out
      cp -r ${./plugin} $out/scratchpad
    '';
  in {
    config = lib.mkIf (config.fireproof.desktop.enable && pkgs.stdenv.hostPlatform.isLinux && scratchpads != []) {
      programs.noctalia.settings = {
        plugins = {
          source = [
            {
              # Its own source: ai-usage's "fireproof" one only exists where ai-usage is enabled.
              name = "fireproof-scratchpad";
              kind = "path";
              location = "${source}";
              enabled = true;
            }
          ];
          enabled = ["fireproof/scratchpad"];
        };

        # Grouped and placed on the bar in bar.nix, which finds them by this name.
        widget = lib.listToAttrs (map (name:
          lib.nameValuePair "scratchpad-${name}" ({
              type = "fireproof/scratchpad:button";
              scratchpad = name;
            }
            // look.${name} or {}))
        scratchpads);
      };
    };
  };
}
