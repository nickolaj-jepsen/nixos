{
  inputs,
  config,
  ...
}: let
  sshPublicKeys = config.flake.sshPublicKeys;
in {
  # The generic installer/recovery ISO: a live image for `just deploy-remote` (fleet SSH
  # keys by default; `sudo enable-ssh-password` for untrusted machines), for a hand-driven
  # nixos-install and for repairing any host in the fleet.
  # It is not a host, so it is built here rather than through the host resolver:
  #   just iso          # builds .#nixosConfigurations.bootstrap.config.system.build.isoImage
  #   just flash-iso    # builds and flashes to a removable USB stick
  #
  # Module list is deliberately slim: the upstream installation-cd, the package overlays
  # (for claude-code) and only the dendritic leaves the ISO actually benefits from —
  # `fireproof-options` (option decls), `nix` (its substituters, so an install pulls from
  # attic instead of compiling on the live USB), `yubikey` (pcscd for age-plugin-yubikey)
  # and `zram` (RAM headroom on a tmpfs-backed live system). `fireproof.username` feeds
  # `nix`'s trusted-users.
  config.flake.nixosConfigurations.bootstrap = inputs.nixpkgs.lib.nixosSystem {
    specialArgs = {inherit inputs;};
    modules = [
      {nixpkgs.hostPlatform = "x86_64-linux";}
      {
        fireproof.username = "nixos";
        fireproof.hostname = "nixos-recovery";
      }
      {
        users.users.root.openssh.authorizedKeys.keys = sshPublicKeys;
        users.users.nixos.openssh.authorizedKeys.keys = sshPublicKeys;
      }
      config.flake.nixosModules.overlays
      config.flake.modules.nixos.fireproof-options
      config.flake.modules.nixos.nix
      config.flake.modules.nixos.yubikey
      config.flake.modules.nixos.zram
      ./recovery.nix
      ./iso.nix
      ./shell.nix
      ./desktop.nix
    ];
  };

  config.perSystem = {
    pkgs,
    system,
    ...
  }:
    inputs.nixpkgs.lib.optionalAttrs (system == "x86_64-linux") {
      checks.bootstrap = import ./_test.nix {
        inherit pkgs inputs sshPublicKeys;
        inherit (config.flake) modules;
        overlays = config.flake.nixosModules.overlays;
      };
    };
}
