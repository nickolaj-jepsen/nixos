{
  pkgs,
  lib,
  inputs,
  ...
}: {
  # Upstream minimal installation ISO as the base.
  imports = [
    "${inputs.nixpkgs}/nixos/modules/installer/cd-dvd/installation-cd-minimal.nix"
  ];

  # Disable systemd-boot as we're using ISO bootloader
  boot.loader.systemd-boot.enable = lib.mkForce false;

  networking.networkmanager.enable = true;
  networking.wireless.enable = lib.mkForce false; # Conflicts with networkmanager

  # Match desktop's newer kernel for modern NIC/WiFi/GPU support.
  boot.kernelPackages = pkgs.linuxPackages_latest;
  # Upstream installation-cd enables ZFS, which breaks on linuxPackages_latest; no host uses ZFS.
  boot.supportedFilesystems.zfs = lib.mkForce false;

  isoImage.squashfsCompression = "zstd -Xcompression-level 6";
  isoImage.volumeID = lib.mkForce "NIXOS_RECOVERY";
}
