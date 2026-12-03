{
  nixos = {
    config,
    lib,
    pkgs,
    ...
  }: let
    driver = config.boot.kernelPackages.nvidiaPackages.${config.hardware.nvidia.branch};
  in {
    boot.kernelPackages = pkgs.linuxPackages_latest;

    # Fans, voltages and board temps: the Z390 AORUS ULTRA's IT8688E + IT8795E. Mainline it87
    # stops at the IT8689E, so this is the out-of-tree fork, which outranks the in-tree module.
    boot.extraModulePackages = [config.boot.kernelPackages.it87];
    boot.kernelModules = ["it87"];

    # Limine reads and hashes the whole initrd under Secure Boot, so its size is loader time.
    # The RTX 5070 Ti (Blackwell) loads gsp_ga10x.bin; gsp_tu10x.bin is Turing's, ~15 MB packed.
    hardware.nvidia.package =
      driver
      // {
        firmware = pkgs.runCommand "nvidia-firmware-${driver.version}-ga10x" {} ''
          cp -r ${driver.firmware} $out
          chmod -R u+w $out
          rm $out/lib/firmware/nvidia/${driver.version}/gsp_tu10x.bin
        '';
      };

    # Only the i9-9900K's microcode (signature 0x906ec) instead of every Intel CPU's, which is
    # 15 MB of uncompressed initrd. A different CPU boots on its BIOS microcode until this changes.
    hardware.cpu.intel.microcodePackage = pkgs.runCommand "microcode-intel-906ec" {} ''
      mkdir $out
      ${lib.getExe pkgs.iucode-tool} -tr -s 0x906ec --write-earlyfw=$out/intel-ucode.img \
        ${pkgs.microcode-intel}/intel-ucode.img
    '';

    # On trial against systemd-boot + lanzaboote; the go/no-go criteria are in the
    # nvme-migration plan in this repo's agent notes.
    boot.loader.systemd-boot.enable = false;
    boot.loader.limine = {
      enable = true;
      # Kernels and initrds are shared between generations on the 2 GiB ESP; an initrd with
      # NVIDIA's early KMS is ~150 MB.
      maxGenerations = 5;
      # Keys in /var/lib/sbctl, enrolled with Microsoft's (the GPU's option ROM and Windows).
      secureBoot.enable = true;
      # The ESP is shared with Windows, so its boot manager is a plain chainload; the
      # firmware verifies it under Secure Boot.
      extraEntries = ''
        /Windows 11
          protocol: efi
          path: boot():/EFI/Microsoft/Boot/bootmgfw.efi
      '';
    };
  };
}
