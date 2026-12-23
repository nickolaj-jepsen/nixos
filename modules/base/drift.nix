# What `just drift` (pkgs/drift) compares this machine with. Evaluated on demand and
# part of no build, so the commit is not recorded either: CI skips a host whose build
# is unchanged, and a commit in every build would change them all.
let
  manifest = lib: value: {
    options.fireproof.drift.manifest = lib.mkOption {
      type = lib.types.attrsOf lib.types.anything;
      readOnly = true;
      internal = true;
      description = "What `just drift` expects to find on this host.";
    };
    config.fireproof.drift.manifest = value;
  };
in {
  flake.modules.nixos.drift = {
    config,
    lib,
    ...
  }:
    manifest lib {
      class = "nixos";
      system = config.system.build.toplevel.outPath;
    };

  flake.modules.homeManager.drift = {
    config,
    lib,
    ...
  }:
    manifest lib {
      class = "home";
      system = config.home.activationPackage.outPath;
    };

  flake.modules.darwin.drift = {
    config,
    lib,
    ...
  }: let
    ignore = what:
      lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [];
        description = "${what} that `just drift` leaves out, as shell-style patterns.";
      };
  in {
    imports = [
      (manifest lib {
        class = "darwin";
        system = config.system.build.toplevel.outPath;
        settings = config.system.activationScripts.defaults.text + config.system.activationScripts.userDefaults.text;
        inherit (config.fireproof.desktop) autostart;
        casks = map (cask: cask.name) config.homebrew.casks;
        inherit (config.fireproof.drift) ignore;
      })
    ];
    options.fireproof.drift.ignore = {
      apps = ignore "Apps in /Applications, by name,";
      loginItems = ignore "Login items, by name, and launch agents, by label,";
    };
  };
}
