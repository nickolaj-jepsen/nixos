{
  description = "NixOS configuration";

  outputs = {flake-parts, ...} @ inputs:
    flake-parts.lib.mkFlake {inherit inputs;} {
      imports = [
        inputs.flake-parts.flakeModules.modules
        ./formatter.nix
        ./devshell.nix
        ./python.nix
        ./home-check.nix
        ./lib/flake-module.nix
        ./hosts
        ./installer
        ./pkgs
        # Every file under ./modules is a self-gating dendritic leaf.
        (inputs.import-tree ./modules)
      ];
      systems = [
        "x86_64-linux"
        "aarch64-darwin"
      ];
    };

  inputs = {
    # nixos-* only advances once Hydra has built + tested it; release-* is the raw dev branch.
    nixpkgs.url = "github:nixos/nixpkgs/nixos-26.11";
    nixpkgs-unstable.url = "github:nixos/nixpkgs/nixos-unstable";
    # Drop once nixos-unstable has Home Assistant 2026.12.2 (orjson security fix).
    nixpkgs-hass.url = "github:nixos/nixpkgs/nixos-unstable-small";
    # Remove with homelab/_orjson.nix when stable and unstable both carry NixOS/nixpkgs#600461.
    nixpkgs-orjson.url = "github:nixos/nixpkgs/5ac721e69599234f46dc7a9e89de6c60b1554e3c";
    # Only for pkgs/llama-cpp-cuda; the update bot holds it back until cache.nixos-cuda.org has that build.
    nixpkgs-cuda.url = "github:nixos/nixpkgs/nixos-unstable";

    # Determinate Nix on the NixOS hosts, for its parallel evaluator (eval-cores): a host eval
    # takes ~8s instead of ~17s. FlakeHub's `*` is the latest release, which install.determinate.systems
    # serves; no nixpkgs follows, or that cache misses and Nix builds from source.
    determinate-nix.url = "https://flakehub.com/f/DeterminateSystems/nix-src/*";

    nix-index-database.url = "github:nix-community/nix-index-database";
    nix-index-database.inputs.nixpkgs.follows = "nixpkgs";

    home-manager.url = "github:nix-community/home-manager/release-26.11";
    home-manager.inputs.nixpkgs.follows = "nixpkgs";

    # nix-darwin-26.11 must match the nixpkgs 26.11 release (enableNixpkgsReleaseCheck).
    nix-darwin.url = "github:nix-darwin/nix-darwin/nix-darwin-26.11";
    nix-darwin.inputs.nixpkgs.follows = "nixpkgs";

    # nix-homebrew manages the brew install + taps (pinned as inputs since
    # mutableTaps = false); casks live in nix-darwin's own homebrew.* module.
    nix-homebrew.url = "github:zhaofengli/nix-homebrew";
    homebrew-core = {
      url = "github:homebrew/homebrew-core";
      flake = false;
    };
    homebrew-cask = {
      url = "github:homebrew/homebrew-cask";
      flake = false;
    };

    # Plain git: gitlab: resolves the branch through GitLab's API, which sits behind a Cloudflare challenge since 2026-10-11.
    firefox-addons.url = "git+https://gitlab.com/rycee/nur-expressions.git?shallow=1&dir=pkgs/firefox-addons";
    firefox-addons.inputs.nixpkgs.follows = "nixpkgs";

    nixos-wsl.url = "github:nix-community/NixOS-WSL/main";
    nixos-wsl.inputs.nixpkgs.follows = "nixpkgs";

    # phone-vm's guest contract (kernel, image, agent, GUI).
    # No nixpkgs follows: its own nixpkgs builds the agent and compositor, so they come from its cache.
    pocketnix.url = "github:nickolaj-jepsen/pocketnix";

    disko.url = "github:nix-community/disko";
    disko.inputs.nixpkgs.follows = "nixpkgs";

    treefmt-nix.url = "github:numtide/treefmt-nix";
    treefmt-nix.inputs.nixpkgs.follows = "nixpkgs";

    flake-parts.url = "github:hercules-ci/flake-parts";
    flake-parts.inputs.nixpkgs-lib.follows = "nixpkgs";

    # Recursively imports every `.nix` file under a directory (skipping any
    # `_`-prefixed path), so module/host trees are auto-imported
    # instead of maintained as hand-written `imports = [ … ]` lists.
    import-tree.url = "github:vic/import-tree";

    # Only for modules/base/secrets/_cli: age 1.4.0 and age-plugin-yubikey 0.6.0, which a hybrid
    # post-quantum YubiKey identity needs. Delete once nixos-unstable carries both.
    nixpkgs-age.url = "github:nixos/nixpkgs/498cf0643363357c9eeb59c5b3ebb6d73a3721c4";

    nix-vscode-extensions.url = "github:nix-community/nix-vscode-extensions";
    nix-vscode-extensions.inputs.nixpkgs.follows = "nixpkgs";

    # Daily-refreshed Obsidian community plugins as pkgs.obsidianPlugins.<id>.
    obsidian-extensions.url = "github:karaolidis/nix-obsidian-extensions";
    obsidian-extensions.inputs.nixpkgs.follows = "nixpkgs";
    obsidian-extensions.inputs.treefmt-nix.follows = "treefmt-nix";

    nvf.url = "github:NotAShelf/nvf";
    nvf.inputs.nixpkgs.follows = "nixpkgs";

    # Umbriel, Noctalia and noctalia-greeter come from nixpkgs (and Noctalia's module from home-manager).
    luciole.url = "github:noctalia-dev/luciole";
    luciole.inputs.nixpkgs.follows = "nixpkgs";

    # Plugin sources, read in place as Noctalia `path` plugin sources; the lock pins their versions.
    noctalia-plugins = {
      url = "github:noctalia-dev/official-plugins";
      flake = false;
    };
    noctalia-community-plugins = {
      url = "github:noctalia-dev/community-plugins";
      flake = false;
    };
    walldye.url = "github:nickolaj-jepsen/walldye";
    walldye.inputs.nixpkgs.follows = "nixpkgs";

    # The umbriel-improvements branch adds the Umbriel backend.
    niri-dynamic-workspaces.url = "github:nickolaj-jepsen/niri-dynamic-workspaces/umbriel-improvements";
    niri-dynamic-workspaces.inputs.nixpkgs.follows = "nixpkgs";
    niri-dynamic-workspaces.inputs.flake-parts.follows = "flake-parts";
    niri-dynamic-workspaces.inputs.home-manager.follows = "home-manager";
    # Only its own checks use niri-flake.
    niri-dynamic-workspaces.inputs.niri-flake.follows = "";
    # Only its e2e dev shell uses umbriel.
    niri-dynamic-workspaces.inputs.umbriel.follows = "";

    fnug.url = "github:nickolaj-jepsen/fnug";
    fnug.inputs.nixpkgs.follows = "nixpkgs";
    fnug.inputs.flake-parts.follows = "flake-parts";

    # Plugins and skills for Claude Code and pi (overlay, lib.plugins, lib.skills). The
    # claude-code and pi-coding-agent they run against stay pinned in ./pkgs.
    agents.url = "github:nickolaj-jepsen/agents";
    # Keep agents' build toolchain pinned: following ours changes plugin store paths and misses Cachix.
    agents.inputs.flake-parts.follows = "flake-parts";
    agents.inputs.treefmt-nix.follows = "treefmt-nix";

    # Tangled (git forge on AT Protocol): the homelab's knot and spindle modules.
    tangled.url = "git+https://tangled.org/did:plc:j5hmlfdrwkvtxm7cjmu7j2is";

    # Tranquil PDS: the homelab's AT Protocol PDS. Upstream, not nixpkgs: nixpkgs lags a
    # release behind, and 0.10.0 closed an SSRF.
    tranquil.url = "git+https://tangled.org/tranquil.farm/tranquil-pds";
  };
}
