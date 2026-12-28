{inputs, ...}: {
  flake.modules.nixos.core = {pkgs, ...}: {
    imports = [inputs.nix-index-database.nixosModules.nix-index];
    programs.nix-index-database.comma.enable = true;

    environment.enableAllTerminfo = true;

    # Fundamental system utilities that should stay system-level
    environment.systemPackages = with pkgs; [
      file
      findutils
      which
      gnugrep
      gawk
      gnused
      lshw
    ];
  };
  flake.modules.darwin.core = _: {
    imports = [inputs.nix-index-database.darwinModules.nix-index];
    programs.nix-index-database.comma.enable = true;
  };
  flake.modules.homeManager.core = {
    config,
    lib,
    pkgs,
    ...
  }: {
    programs = {
      fzf.enable = true;
      fd.enable = true;
      zoxide.enable = true;
      tmux.enable = true;
      ripgrep.enable = true;
      jq.enable = true;
      htop.enable = true;
      man.enable = true;
      # Interactive process monitor with a GPU panel (htop has none). On
      # NVIDIA hosts nvidia.nix swaps in the NVML-linked build.
      btop.enable = true;
      # Example-first `tldr` pages; keep the cache fresh automatically.
      tealdeer = {
        enable = true;
        settings.updates.auto_update = true;
      };
    };

    home.packages =
      (with pkgs; [
        man-pages
        man-pages-posix
        curl
        wget
        whois
        rsync
        tree
        zip
        unzip
        gzip
        xz
        dust
        unstable.just
      ])
      # `just try` sandboxes one program under an overlay of $HOME; bubblewrap is Linux-only.
      ++ lib.optionals pkgs.stdenv.hostPlatform.isLinux [pkgs.bubblewrap]
      ++ lib.optionals config.fireproof.dev.enable [
        pkgs.unstable.natscli
        pkgs.postgresql
      ]
      ++ lib.optionals (config.fireproof.dev.enable && config.fireproof.dev.profile == "full") [
        pkgs.unstable.tilt
      ]
      ++ lib.optionals config.fireproof.dev.clickhouse.enable [
        # Stable: unstable's clickhouse often lags on Hydra, and a source build blows CI's 2h timeout.
        pkgs.clickhouse
        pkgs.unstable.envsubst
      ];
  };
}
