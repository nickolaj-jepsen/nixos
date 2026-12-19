# nix daemon settings shared by nixos + nix-darwin hosts.
{
  inputs,
  lib,
  ...
}: let
  # Binary caches + their keys, shared by the nixos `nix.settings` path and the
  # darwin path (which writes them into Determinate's /etc/nix/nix.custom.conf).
  mkCaches = config: let
    # Only pkgs/llama-cpp-cuda is served from there.
    cuda = config.fireproof.dev.llm.enable;
  in {
    substituters =
      [
        "https://attic.${config.fireproof.homelab.domain}/nixos"
        "https://nix-community.cachix.org"
        "https://agents.cachix.org"
        # Determinate Nix itself: nix.package on NixOS.
        "https://install.determinate.systems"
      ]
      ++ lib.optional cuda "https://cache.nixos-cuda.org";

    trusted-public-keys =
      [
        "nixos:yGPW0JSJw+piW/f/7XwmwMdnzz2mUEA8b4Zcco80wkI="
        "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs="
        "agents.cachix.org-1:k9+CaEjlEzDvRfdzFNIBtDxvBjgq0tmNYTrH/CHMlvU="
        "cache.flakehub.com-3:hJuILl5sVK4iKm86JzgdXW12Y2Hwd5G07qKtHTOcDCM="
      ]
      ++ lib.optional cuda "cache.nixos-cuda.org:74DUi4Ye579gUqzH4ziL9IyiJBlDpMRn9MBN8oNan9M=";
  };

  tuning = {
    download-buffer-size = 524288000;
    max-substitution-jobs = 32;

    # Global, so Determinate on darwin reads it too; default 5 spams warnings when attic is down.
    download-attempts = 3;
    # The default 15 s per connection is what every build waits out while attic is down.
    connect-timeout = 5;
  };

  mkSettings = config:
    mkCaches config
    // tuning
    // {
      # Free store mid-build before ENOSPC, independent of gc.nix age-based GC.
      # NixOS-only: on darwin Determinate's collector already owns free space.
      min-free = 3221225472;
      max-free = 8589934592;

      # Trusted = passwordless root-equivalent, so the one deploy user, not all of @wheel.
      trusted-users = [
        "root"
        config.fireproof.username
      ];
      # Puts daemon CVEs out of reach of service users; root is always allowed.
      allowed-users = ["@wheel"];

      experimental-features = ["nix-command" "flakes"];
      warn-dirty = false;
    };
in {
  flake.modules.nixos.nix = {
    config,
    pkgs,
    ...
  }: let
    report = config.hardware.facter.report;
    threads = lib.foldl' (n: cpu: n + cpu.siblings) 0 (report.hardware.cpu or []);
    ramBytes = lib.pipe (report.hardware.memory or []) [
      (lib.concatMap (m: m.resources or []))
      (lib.filter (r: r.type == "phys_mem"))
      (lib.foldl' (n: r: n + r.range) 0)
    ];
    cores = lib.min 4 threads;
  in {
    nixpkgs.config.allowUnfree = true;
    # The NixOS manual is ~5% of the eval's thunks (~1 s per rebuild).
    documentation.nixos.enable = lib.mkDefault false;
    # Without determinate-nixd; that daemon would take over GC from gc.nix.
    nix.package = inputs.determinate-nix.packages.${pkgs.stdenv.hostPlatform.system}.default;
    # Defaults run threads² compilers; keep max-jobs × cores ≈ threads.
    nix.settings =
      mkSettings config
      // {
        # 0 = every core. The bare package defaults to 1; only the installer's config raises it.
        eval-cores = 0;
      }
      // lib.optionalAttrs (threads > 0) {
        inherit cores;
        max-jobs = lib.max 1 (threads / cores);
      };
    # `<nixpkgs>` resolves through the pinned registry instead of a stale channel.
    nix.channel.enable = false;
    # Leftovers from before channels were disabled make every nix command warn; activation runs tmpfiles --remove.
    systemd.tmpfiles.rules = let
      home = config.users.users.${config.fireproof.username}.home;
    in [
      "R /root/.nix-defexpr/channels* - - - - -"
      "R /nix/var/nix/profiles/per-user/root/channels* - - - - -"
      "R ${home}/.nix-defexpr/channels* - - - - -"
      "R ${home}/.local/state/nix/profiles/channels* - - - - -"
    ];

    # `batch` rather than `idle` so a pegged CPU can't starve a rebuild; best-effort IO because BFQ enforces `idle` strictly.
    nix.daemonCPUSchedPolicy = "batch";
    nix.daemonIOSchedClass = "best-effort";
    nix.daemonIOSchedPriority = 7;

    # Weights only compete between siblings; a top-level slice is what makes builds yield to user.slice.
    # A dash in a slice name nests it (nix-build.slice sat inside nix.slice), so the weights go on nix.slice.
    systemd.slices.nix.sliceConfig = {
      CPUWeight = 20;
      IOWeight = 20;
      MemoryHigh = "75%";
    };
    systemd.services.nix-daemon.serviceConfig.Slice = "nix.slice";

    # Nix ≥2.30 builds here, not /tmp; zram absorbs overflow.
    # size is only a cap: each agents-* plugin unpacks the shared ~5G pnpm store, so max-jobs of them overran 50% (ENOSPC).
    fileSystems."/nix/var/nix/builds" = lib.mkIf (ramBytes >= 32 * 1024 * 1024 * 1024) {
      device = "none";
      fsType = "tmpfs";
      options = ["mode=0755" "size=100%"];
    };
  };

  # The user registry outranks the system one, so pin it too or `nixpkgs#x` drifts from the host.
  flake.modules.homeManager.nix = {
    nix.registry.nixpkgs.flake = inputs.nixpkgs;
  };

  # The Mac runs Determinate Nix, which owns the daemon + /etc/nix/nix.conf, so
  # nix-darwin stands down (`nix.enable = false`) and `nix.settings` is inert.
  # Determinate's nix.conf `!include`s nix.custom.conf, so the shared caches/keys
  # go there instead. Writing them as a system file means the daemon honors them
  # for everyone — the work user is not in Determinate's default trusted-users
  # ([root]), so plain user-supplied substituters would otherwise be ignored.
  flake.modules.darwin.nix = {config, ...}: let
    caches = mkCaches config;
    conf =
      {
        extra-substituters = caches.substituters;
        extra-trusted-substituters = caches.substituters;
        extra-trusted-public-keys = caches.trusted-public-keys;
        extra-trusted-users = [config.fireproof.username];
      }
      // tuning;
  in {
    nixpkgs.config.allowUnfree = true;
    nix.enable = false;
    # toString joins lists with spaces, matching nix.conf's list syntax.
    environment.etc."nix/nix.custom.conf".text =
      lib.concatStrings (lib.mapAttrsToList (k: v: "${k} = ${toString v}\n") conf);
  };
}
