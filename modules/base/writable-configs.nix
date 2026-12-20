# App configs Nix generates but the app may write to. Activation (every switch,
# and every login where home-manager runs as a user service) applies each entry
# according to its mode:
#   reset    - overwrite with Nix's version, archiving the app's diff under $XDG_STATE_HOME/config-reset
#   merge    - JSON deep-merge (live * nix), rewritten only when changed
#   defaults - JSON deep-merge (nix * live), seeding missing keys while preserving live values
{
  flake.modules.homeManager.writable-configs = {
    config,
    lib,
    pkgs,
    ...
  }: let
    cfg = config.fireproof.writableConfigs;
    manifest = pkgs.writeText "writable-configs.json" (builtins.toJSON (lib.mapAttrsToList (name: c: {
        inherit name;
        inherit (c) mode prune permissions;
        path =
          if c.file != null
          then "${config.home.homeDirectory}/${config.home.file.${c.file}.target}"
          else if lib.hasPrefix "/" c.path
          then c.path
          else "${config.home.homeDirectory}/${c.path}";
        source =
          if c.file != null
          then "${config.home.file.${c.file}.source}"
          else "${c.source}";
      })
      cfg));
    config-reset = pkgs.writeShellApplication {
      name = "config-reset";
      runtimeInputs = with pkgs; [coreutils diffutils findutils jq];
      runtimeEnv = {
        MANIFEST = manifest;
        STATE = "${config.xdg.stateHome}/config-reset";
      };
      text = builtins.readFile ./config-reset.bash;
    };
  in {
    options.fireproof.writableConfigs = lib.mkOption {
      type = lib.types.attrsOf (lib.types.submodule {
        options = {
          file = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            example = lib.literalExpression ''"''${config.xdg.configHome}/zed/settings.json"'';
            description = ''
              The `home.file` entry to take over, by its attribute name (an
              `xdg.configFile` entry is `"''${config.xdg.configHome}/<name>"`). It is
              installed as a plain file instead of a store symlink.
            '';
          };
          path = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            description = "Target path (absolute, or relative to home.homeDirectory) when `file` is not set.";
          };
          source = lib.mkOption {
            type = lib.types.nullOr lib.types.path;
            default = null;
            description = "Nix store source file when `file` is not set.";
          };
          mode = lib.mkOption {
            type = lib.types.enum ["reset" "merge" "defaults"];
            default = "reset";
            description = "reset overwrites and saves diffs; merge deep-merges Nix over live JSON; defaults seeds missing keys.";
          };
          prune = lib.mkOption {
            type = lib.types.str;
            default = ".";
            description = "jq filter applied to the live JSON object before merging (used by merge/defaults modes).";
          };
          permissions = lib.mkOption {
            type = lib.types.str;
            default = "644";
            description = "Octal file permissions applied to the managed file.";
          };
        };
      });
      default = {};
      description = "Generated configs the app may write to, managed on activation; the attribute name names its history.";
    };

    config = lib.mkIf (cfg != {}) {
      assertions =
        lib.mapAttrsToList (name: c: {
          assertion = c.file != null || (c.path != null && c.source != null);
          message = "fireproof.writableConfigs.${name}: set either `file` or both `path` and `source`.";
        })
        cfg;
      home.file = lib.mapAttrs' (_: c: lib.nameValuePair c.file {enable = lib.mkForce false;}) (lib.filterAttrs (_: c: c.file != null) cfg);
      home.packages = [config-reset];
      # After linkGeneration, which removes the store symlink a previous generation left there.
      home.activation.configReset = lib.hm.dag.entryAfter ["linkGeneration"] ''
        run ${lib.getExe config-reset}
      '';
    };
  };
}
