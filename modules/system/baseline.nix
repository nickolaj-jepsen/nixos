{inputs, ...}: {
  flake.modules.nixos.baseline = {
    config,
    lib,
    ...
  }: {
    # Declares disko.* for the hosts' disk-configuration.nix cards.
    imports = [
      inputs.disko.nixosModules.disko
      inputs.nix-index-database.nixosModules.nix-index
    ];

    programs.nix-index-database.comma.enable = true;
    programs.nix-ld.enable = true;
    time.timeZone = "Europe/Copenhagen";

    # Keep dumps for `coredumpctl debug` (umbriel/quickshell crashes) but cap disk use.
    systemd.coredump.settings.Coredump = {
      # A pocketnix guest's module caps it to what fits on a phone.
      MaxUse = lib.mkIf (!config.fireproof.pocketnix.enable) (lib.mkDefault "2G");
      KeepFree = lib.mkDefault "10G";
      # MaxUse skips the dump just written, so one huge core (llama-server's ~15G) evicts all the others.
      ProcessSizeMax = lib.mkDefault "1G";
      ExternalSizeMax = lib.mkDefault "1G";
    };

    # Ungated: the cap is about disk, and the WSL VHD never shrinks on its own.
    # mkDefault so a host wanting more history can raise SystemMaxUse with a plain assignment.
    services.journald.settings.Journal = {
      # A pocketnix guest's module caps it to what fits on a phone.
      SystemMaxUse = lib.mkIf (!config.fireproof.pocketnix.enable) (lib.mkDefault "2G");
      SystemMaxFileSize = lib.mkDefault "128M";
      MaxRetentionSec = lib.mkDefault "2week";
    };

    # After five mount events systemd holds back mounts for up to a second. The local mounts use
    # that up, and sysinit.target then waits for binfmt_misc.
    systemd.managerEnvironment.SYSTEMD_DEFAULT_MOUNT_RATE_LIMIT_BURST =
      lib.mkIf (config.boot.binfmt.emulatedSystems != []) (lib.mkDefault "30");
  };

  flake.modules.darwin.baseline = _: {
    imports = [inputs.nix-index-database.darwinModules.nix-index];
    programs.nix-index-database.comma.enable = true;
    time.timeZone = "Europe/Copenhagen";
  };
}
