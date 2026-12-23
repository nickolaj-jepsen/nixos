{
  inputs,
  config,
  ...
}: let
  inherit (inputs.nixpkgs) lib;

  validClasses = ["nixos" "home" "darwin"];
  cardKeys = ["class" "aliases" "shared" "nixos" "homeManager" "darwin"];

  collect = dir: let
    names =
      lib.filter
      (n: lib.hasSuffix ".nix" n && !(lib.hasPrefix "_" n))
      (lib.attrNames (lib.filterAttrs (_: t: t == "regular") (builtins.readDir dir)));
    load = n: let
      path = dir + "/${n}";
      card = import path;
      stray = lib.subtractLists cardKeys (lib.attrNames card);
    in
      if !(builtins.isAttrs card)
      then throw "${toString path}: host files must be cards (an attrset over {${lib.concatStringsSep ", " cardKeys}}), not a module — wrap the body in a `nixos = { … };` bucket"
      else if stray != []
      then throw "${toString path}: unknown host-card key(s) [${lib.concatStringsSep " " stray}] — allowed {${lib.concatStringsSep ", " cardKeys}}; put NixOS config under `nixos`"
      else card;
    cards = map load names;
    # class is read pre-eval (before the module system runs), so it routes the whole host.
    class = let
      vals = lib.unique (map (c: c.class) (lib.filter (c: c ? class) cards));
    in
      if vals == []
      then "nixos"
      else if lib.length vals > 1
      then throw "${toString dir}: conflicting `class` values across cards: ${lib.concatStringsSep ", " vals}"
      else if !(lib.elem (lib.head vals) validClasses)
      then throw "${toString dir}: unknown host class \"${lib.head vals}\" — known: ${lib.concatStringsSep ", " validClasses}"
      else lib.head vals;
  in {
    inherit class;
    aliases = lib.concatLists (lib.catAttrs "aliases" cards);
    shared = lib.catAttrs "shared" cards;
    nixos = lib.catAttrs "nixos" cards;
    homeManager = lib.catAttrs "homeManager" cards;
    darwin = lib.catAttrs "darwin" cards;
  };

  homeLeaves = builtins.attrValues config.flake.modules.homeManager;

  # `shared` sets fireproof.* in BOTH evals (the no-bridge fact flow); HM user read from resulting config.fireproof.username.
  embeddedHome = modules: {config, ...}: {
    home-manager = {
      useUserPackages = true;
      useGlobalPkgs = true;
      sharedModules = homeLeaves ++ modules;
      users.${config.fireproof.username} = {};
    };
  };

  mkNixos = {
    shared ? [],
    nixosModules ? [],
    homeManagerModules ? [],
  }:
    inputs.nixpkgs.lib.nixosSystem {
      modules =
        [
          {nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux";}
          inputs.home-manager.nixosModules.home-manager
          inputs.self.nixosModules.overlays
          (embeddedHome (homeManagerModules ++ shared))
        ]
        ++ shared
        ++ builtins.attrValues config.flake.modules.nixos
        ++ nixosModules;
    };

  # darwinSystem takes no `system` arg — platform is set via nixpkgs.hostPlatform.
  mkDarwin = {
    shared ? [],
    homeManagerModules ? [],
    darwinModules ? [],
  }:
    inputs.nix-darwin.lib.darwinSystem {
      modules =
        [
          {nixpkgs.hostPlatform = lib.mkDefault "aarch64-darwin";}
          inputs.home-manager.darwinModules.home-manager
          inputs.self.darwinModules.overlays
          (embeddedHome (homeManagerModules ++ shared))
          ({config, ...}: let
            inherit (config.fireproof) username hostname;
          in {
            # primaryUser + the user's home are required by homebrew + embedded HM activation.
            users.users.${username}.home = "/Users/${username}";
            system.primaryUser = username;
            # nix-darwin defaults hostName to null.
            networking.hostName = lib.mkDefault hostname;
            networking.computerName = lib.mkDefault hostname;
          })
        ]
        ++ shared
        ++ builtins.attrValues config.flake.modules.darwin
        ++ darwinModules;
    };

  # Standalone home-manager (osConfig = null): builds its own pkgs + identity.
  mkHome = {modules ? []}:
    inputs.home-manager.lib.homeManagerConfiguration {
      pkgs = import inputs.nixpkgs {
        system = "x86_64-linux";
        config.allowUnfree = true;
        overlays = config.flake.lib.overlays;
      };
      modules =
        homeLeaves
        ++ [
          ({config, ...}: {
            home.username = lib.mkDefault config.fireproof.username;
            home.homeDirectory = lib.mkDefault "/home/${config.fireproof.username}";
          })
        ]
        ++ modules;
    };

  # Read from the raw cards, so another host never evaluates flake.homelabModules or fetches their inputs.
  isHomelab = c: lib.any (card: card.fireproof.homelab.enable or false) c.nixos;

  buildHost = dir: c:
    assert lib.assertMsg (c.darwin == []) "${toString dir}: a nixos-class host has no darwin eval — move `darwin` config to `nixos`/`homeManager`/`shared`";
      mkNixos {
        shared = [{fireproof.hostname = lib.mkDefault (baseNameOf dir);}] ++ c.shared;
        nixosModules =
          c.nixos
          ++ (
            if isHomelab c
            then lib.attrValues config.flake.homelabModules
            else [
              ({config, ...}: {
                assertions = [
                  {
                    assertion = !config.fireproof.homelab.enable;
                    message = "Set fireproof.homelab.enable in a plain attrset `nixos` card: hosts/default.nix reads it there to add flake.homelabModules.";
                  }
                ];
              })
            ]
          )
          ++ lib.optional (builtins.pathExists (dir + "/facter.json")) {
            hardware.facter.reportPath = dir + "/facter.json";
          };
        homeManagerModules = c.homeManager;
      };

  # home-class host: no NixOS or darwin eval, so those buckets have nowhere to apply (loud error).
  buildHome = dir: c:
    assert lib.assertMsg (c.nixos == []) "${toString dir}: a home-class host has no NixOS eval — move `nixos` config to `homeManager`/`shared`";
    assert lib.assertMsg (c.darwin == []) "${toString dir}: a home-class host has no darwin eval — move `darwin` config to `homeManager`/`shared`";
      mkHome {
        modules = [{fireproof.hostname = lib.mkDefault (baseNameOf dir);}] ++ c.shared ++ c.homeManager;
      };

  # darwin-class host: nix-darwin eval only, so a `nixos` bucket has nowhere to apply (loud error).
  buildDarwin = dir: c:
    assert lib.assertMsg (c.nixos == []) "${toString dir}: a darwin-class host has no NixOS eval — move `nixos` config to `darwin`/`homeManager`/`shared`";
      mkDarwin {
        shared = [{fireproof.hostname = lib.mkDefault (baseNameOf dir);}] ++ c.shared;
        homeManagerModules = c.homeManager;
        darwinModules = c.darwin;
      };

  # A host is any hosts/<name>/ dir containing a host.nix card; _templates/ (no card) excluded for free.
  hostDir = name: ./. + "/${name}";
  isHost = name: type: type == "directory" && builtins.pathExists (hostDir name + "/host.nix");
  discovered = lib.attrNames (lib.filterAttrs isHost (builtins.readDir ./.));
  collected = lib.genAttrs discovered (name: collect (hostDir name));

  hostClassOf = name: collected.${name}.class;
  nixosHosts = lib.filter (n: hostClassOf n == "nixos") discovered;
  homeHosts = lib.filter (n: hostClassOf n == "home") discovered;
  darwinHosts = lib.filter (n: hostClassOf n == "darwin") discovered;

  # Machine hostnames (`hostname -s`) that name a host other than its dir, so a bare `just build` finds it.
  hostAliases = let
    pairs = lib.concatMap (name: map (alias: {inherit alias name;}) collected.${name}.aliases) discovered;
    check = acc: p:
      if lib.elem p.alias discovered
      then throw "hosts/${p.name}: alias \"${p.alias}\" is already a host name"
      else if acc ? ${p.alias}
      then throw "hosts/${p.name}: alias \"${p.alias}\" is already claimed by hosts/${acc.${p.alias}}"
      else acc // {${p.alias} = p.name;};
  in
    lib.foldl' check {} pairs;

  # Everything `just` needs to build/switch/diff a host, so the class names live
  # here only: a new class lands in this table and the justfile needs no edit.
  hostMeta = name: let
    class = hostClassOf name;
  in {
    inherit class;
    tool =
      {
        nixos = "nixos-rebuild";
        darwin = "darwin-rebuild";
        home = "nix --experimental-features 'nix-command flakes' run .#home-manager --";
      }
      .${
        class
      };
    # The home class activates as the user; the other two are system-wide.
    root = class != "home";
    activation =
      {
        nixos = "nixosConfigurations.${name}.config.system.build.toplevel";
        darwin = "darwinConfigurations.${name}.system";
        home = "homeConfigurations.${name}.activationPackage";
      }
      .${
        class
      };
    # The evaluated module config, for `just eval`.
    config =
      {
        nixos = "nixosConfigurations.${name}.config";
        darwin = "darwinConfigurations.${name}.config";
        home = "homeConfigurations.${name}.config";
      }
      .${
        class
      };
  };

  # Directory names select host keys and secret recipients; a card must not rename them independently.
  checkHostname = dir: configuration: let
    actual = configuration.config.fireproof.hostname;
    expected = baseNameOf dir;
  in
    assert lib.assertMsg (actual == expected) "${toString dir}: fireproof.hostname is \"${actual}\", expected \"${expected}\""; configuration;
in {
  # NixOS leaves that import a module from a flake input only the homelab uses. `imports` can't
  # depend on config, so as flake.modules.nixos leaves they would make every host fetch that input.
  options.flake.homelabModules = lib.mkOption {
    type = lib.types.lazyAttrsOf lib.types.deferredModule;
    default = {};
  };

  config.flake.hostMeta = lib.genAttrs discovered hostMeta;
  config.flake.hostAliases = hostAliases;
  # Both for `just`, so a recipe resolves this machine's host and its facts in one `nix eval`.
  config.flake.justHosts = {
    hosts = config.flake.hostMeta;
    aliases = hostAliases;
  };
  # From the raw cards: every host's authorized_keys needs this list, so no single host's eval can supply it.
  config.flake.trustedHosts = lib.filter (name: lib.any (shared: shared.fireproof.trusted or false) collected.${name}.shared) discovered;
  # Exported so checks.disko-templates can hold the templates to the same card shape.
  config.flake.hostCardKeys = cardKeys;

  # The pinned home-manager CLI (the rev homeConfigurations build with), so a
  # home-class `just switch` can never mix versions.
  config.perSystem = {system, ...}: {
    apps.home-manager = {
      type = "app";
      program = "${inputs.home-manager.packages.${system}.home-manager}/bin/home-manager";
    };
  };

  config.flake.nixosConfigurations =
    lib.genAttrs nixosHosts (name: checkHostname (hostDir name) (buildHost (hostDir name) collected.${name}));

  config.flake.homeConfigurations =
    lib.genAttrs homeHosts (name: checkHostname (hostDir name) (buildHome (hostDir name) collected.${name}));

  config.flake.darwinConfigurations =
    lib.genAttrs darwinHosts (name: checkHostname (hostDir name) (buildDarwin (hostDir name) collected.${name}));
}
