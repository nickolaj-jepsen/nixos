{
  nixos = {
    # 512 MB ESP with NVIDIA early KMS + GSP firmware in initrd: old entries are only
    # pruned after the new one is written, so 3 kept + 1 new overflows.
    boot.loader.systemd-boot.configurationLimit = 2;
    # Tighter zstd keeps the initrd compact with the same decompression speed.
    boot.initrd.compressorArgs = ["-19" "-T0"];
  };
}
