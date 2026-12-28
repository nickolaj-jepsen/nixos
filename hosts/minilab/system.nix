{
  nixos = {
    lib,
    pkgs,
    ...
  }: {
    # 512 MB ESP at ~60 MB per generation: the default 10 overflows it.
    boot.loader.systemd-boot.configurationLimit = 5;

    # VA-API for the UHD 600; Mesa has no Intel backend, so video would decode on the Celeron.
    hardware.graphics.extraPackages = [pkgs.intel-media-driver];

    # eMMC only: smartmontools can't read it, so smartd exits 17 and fails every switch.
    services.smartd.enable = lib.mkForce false;
  };
}
