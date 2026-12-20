{inputs, ...}: {
  flake.modules.nixos.boot = {
    config,
    lib,
    pkgs,
    ...
  }: let
    lanzaboote = config.boot.lanzaboote.enable;
  in {
    imports = [inputs.lanzaboote.nixosModules.lanzaboote];

    # WSL and pocketnix are booted by their host/hypervisor and have no bootloader of their own.
    config = lib.mkIf (!config.fireproof.wsl.enable && !config.fireproof.pocketnix.enable) {
      # lanzaboote installs systemd-boot itself, and reads the systemd-boot options below.
      boot.loader.systemd-boot.enable = lib.mkDefault (!lanzaboote);
      boot.loader.efi.canTouchEfiVariables = lib.mkDefault true;
      # The menu editor lets anyone at the keyboard add init=/bin/sh, a root shell on any
      # host whose disk unlocks without a password (TPM).
      boot.loader.systemd-boot.editor = false;

      environment.systemPackages = lib.optional lanzaboote pkgs.sbctl;
    };
  };
}
