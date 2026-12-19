{inputs, ...}: {
  flake.modules.nixos.wsl = {
    config,
    lib,
    ...
  }: {
    imports = [inputs.nixos-wsl.nixosModules.default];
    config = lib.mkIf config.fireproof.wsl.enable {
      wsl = {
        enable = true;
        defaultUser = config.fireproof.username;
        startMenuLaunchers = true;
        interop.includePath = false;
        usbip.enable = true;
      };

      # The VHD grows on every write and never shrinks; keep /tmp churn in RAM.
      boot.tmp.useTmpfs = true;

      # wsl.usbip.enable ships the tooling but never loads the driver. Not boot.kernelModules:
      # NixOS-WSL turns boot.kernel.enable off, and with it the file that option writes.
      environment.etc."modules-load.d/wsl.conf".text = "vhci-hcd\n";
    };
  };

  flake.modules.homeManager.wsl = {
    config,
    lib,
    pkgs,
    ...
  }: {
    config = lib.mkIf config.fireproof.wsl.enable {
      # gh, the agents and other CLIs look for xdg-open to show a login page or a report.
      home.packages = [
        (pkgs.writeShellApplication {
          name = "xdg-open";
          runtimeInputs = [pkgs.coreutils];
          text = builtins.readFile ./wsl-xdg-open.bash;
        })
      ];
    };
  };
}
