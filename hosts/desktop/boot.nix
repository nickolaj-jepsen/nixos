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
    # stops at the IT8689E, so this is the out-of-tree fork. nixpkgs installs it over the in-tree
    # kernel/drivers/hwmon/it87.ko.xz, a buildEnv collision since modules got compressed;
    # updates/ keeps them apart and depmod ranks it first.
    boot.extraModulePackages = [
      (config.boot.kernelPackages.it87.overrideAttrs (old: {
        makeFlags = map (builtins.replaceStrings ["kernel/drivers/hwmon"] ["updates"]) old.makeFlags;
      }))
    ];
    boot.kernelModules = ["it87"];

    # The boot stub reads and hashes the whole initrd, so its size is loader time.
    # Tighter zstd cuts stub read/hash time while keeping decompression negligible.
    boot.initrd.compressorArgs = ["-19" "-T0"];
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

    # systemd-boot, with each generation a signed stub that checks the kernel's and initrd's hashes.
    boot.lanzaboote = {
      enable = true;
      # Enrolled with Microsoft's keys (the GPU's option ROM and Windows).
      pkiBundle = "/var/lib/sbctl";
      # The most systemd-pcrlock can predict.
      configurationLimit = 4;
      bootCounting.initialTries = 3;
      settings.reboot-for-bitlocker = true;
      # Every rebuild updates the policy in the TPM, so a LUKS slot bound to it keeps working.
      # 4 covers the loader and, through the stub's hashes, the kernel, initrd and command line.
      measuredBoot = {
        enable = true;
        pcrs = [0 4 7];
        # The Z390 AORUS ULTRA (AMI 5.13) emits no EV_EFI_ACTION record into PCR 4; keeping
        # 350-action-efi-application makes systemd-pcrlock drop PCR 4 from the policy.
        upstreamStaticMeasurements = lib.mkForce [
          "500-separator.pcrlock.d/300-0x00000000.pcrlock"
          "400-secureboot-separator.pcrlock.d/300-0x00000000.pcrlock"
        ];
      };
    };

    systemd.targets.boot-complete = {
      after = ["multi-user.target" "greetd.service"];
      requires = ["greetd.service"];
    };

    # Upstream pcrlock units declare Before=sysinit.target (which drop-ins cannot clear); trigger
    # them in a separate transaction after greetd so /boot and TPM writes stay off the boot path.
    systemd.services.systemd-pcrlock-make-policy.wantedBy = lib.mkForce [];
    systemd.targets.sysinit.wants = lib.mkForce [];
    systemd.services.pcrlock-refresh = let
      pcrs = config.boot.lanzaboote.measuredBoot.pcrs;
      pcr = n: lib.elem n pcrs;
      pcrlockUnits =
        lib.optionals (pcr 0 || pcr 2) ["systemd-pcrlock-firmware-code.service"]
        ++ lib.optionals (pcr 1 || pcr 3) ["systemd-pcrlock-firmware-config.service"]
        ++ lib.optionals (pcr 7) [
          "systemd-pcrlock-secureboot-policy.service"
          "systemd-pcrlock-secureboot-authority.service"
        ]
        ++ ["systemd-pcrlock-make-policy.service"];
    in {
      description = "Refresh TPM PCR policy after boot";
      wantedBy = ["multi-user.target"];
      after = ["greetd.service" "local-fs.target"];
      restartIfChanged = false;
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${config.systemd.package}/bin/systemctl start --no-block ${lib.concatStringsSep " " pcrlockUnits}";
      };
    };
  };
}
