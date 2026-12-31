{
  nixos = {
    config,
    pkgs,
    lib,
    ...
  }: {
    boot = {
      # Use grub as bootloader as it works better with mdadm
      loader.grub.enable = true;
      loader.systemd-boot.enable = lib.mkForce false;

      # Keep the AHCI driver in the initrd so the system still boots after
      # switching the BIOS SATA mode from IDE (ata_piix) to AHCI. Device paths
      # are by-id, so they stay stable across the switch.
      initrd.availableKernelModules = ["ahci"];

      # Ensure NVIDIA kernel modules are loaded at boot for headless GPU transcoding
      kernelModules = ["nvidia" "nvidia_modeset" "nvidia_uvm" "nvidia_drm"];

      # Drops every mdadm event just to silence its MAILADDR/PROGRAM warning, so
      # Grafana's node_md_* metrics are the only RAID signal.
      swraid.mdadmConf = ''
        PROGRAM ${pkgs.coreutils}/bin/true
      '';
    };

    # For looking into app databases, disks and certificates by hand.
    environment.systemPackages = with pkgs; [
      sqlite
      smartmontools
      openssl
    ];

    # It runs for weeks between reboots, so the 7-day clean-up would drop the system that last booted,
    # the one to fall back to when a new kernel fails. A longer window overflows the 500 MB /boot,
    # which holds 8 kernel and initrd pairs. nh goes by the link's own date, so renew that.
    systemd.services.nh-clean.preStart = ''
      for link in /nix/var/nix/profiles/system-*-link; do
        if [ "$link" -ef /run/booted-system ]; then touch -h "$link"; fi
      done
    '';

    # Containers here are all declarative, so an unused image is a leftover from a removed or upgraded service.
    virtualisation.docker.autoPrune = {
      enable = true;
      flags = ["--all"];
    };
    # Its images live on btrfs beside a stale overlay2 tree, and dockerd refuses to choose between the two.
    virtualisation.docker.storageDriver = "btrfs";

    # Enable OpenGL and NVIDIA VAAPI for hardware-accelerated transcoding
    hardware.graphics = {
      enable = true;
      extraPackages = with pkgs; [
        nvidia-vaapi-driver
      ];
    };

    services.xserver.videoDrivers = ["nvidia"];

    hardware.nvidia = {
      open = false;
      modesetting.enable = true;
      nvidiaPersistenced = true;
      # GTX 970 (Maxwell) is only supported by the 580.xx legacy branch;
      # the default current driver drops Maxwell and ignores the GPU.
      package = config.boot.kernelPackages.nvidiaPackages.legacy_580;
    };
  };
}
