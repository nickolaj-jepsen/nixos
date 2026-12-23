# The 970 EVO Plus, partitioned by hand; Windows is on the SN7100, except for its boot files.
# hosts/_templates/disko/btrfs-luks.nix is the layout for a fresh disk.
{
  nixos = {
    config,
    lib,
    pkgs,
    ...
  }: let
    user = config.users.users.${config.fireproof.username};
    btrfs = subvol: extra: {
      device = "/dev/mapper/crypted";
      fsType = "btrfs";
      options = ["subvol=${subvol}" "compress=zstd:1" "noatime"] ++ extra;
    };
  in {
    # The 970 EVO Plus takes ~8 ms to wake from PS4 (entered after 100 ms idle), a stall on every
    # cold read; 5000 µs still allows PS3 (1.2 ms exit).
    boot.kernelParams = ["nvme_core.default_ps_max_latency_us=5000"];

    boot.initrd.luks.devices.crypted = {
      device = "/dev/disk/by-partuuid/3f97b831-56f0-4fd0-a83e-2df7b5e285a5";
      allowDiscards = true;
      bypassWorkqueues = true;
      # No YubiKey slot. Asks for the passphrase when no TPM slot is enrolled or its policy fails.
      crypttabExtraOpts = ["tpm2-device=auto"];
    };

    fileSystems = {
      "/" = btrfs "@" [];
      "/nix" = btrfs "@nix" [];
      "/home" = btrfs "@home" [];
      "/tmp" = btrfs "@tmp" [];
      "/var/lib/docker" = btrfs "@docker" [];
      # The btrfs top level, for managing subvolumes by hand.
      "/mnt/btrfs" = btrfs "/" ["noauto" "x-systemd.automount" "x-systemd.idle-timeout=10min"];
      # SanDisk 240 GB SSD (/dev/sdb1); holds the GTA VI install at /mnt/games.
      "/mnt/games" = {
        device = "/dev/disk/by-uuid/ef40fb03-d8d3-428d-8ee7-a7354dad1219";
        fsType = "ext4";
        options = ["noatime" "nofail"];
      };
      # Also holds Windows' boot files: systemd-boot only lists systems on its own ESP.
      "/boot" = {
        device = "/dev/disk/by-partuuid/811a3c22-daaf-47d8-9b19-94adf986df12";
        fsType = "vfat";
        options = ["umask=0077"];
      };
    };

    # Agents dump scratch into /tmp; the limit keeps them from filling /. The limit lives in the
    # filesystem (squota, enabled at mkfs); this keeps it at the configured value.
    #
    # cleanOnBoot deletes inside systemd-tmpfiles-setup, which holds sysinit.target (and so the
    # greeter) for as long as it takes: 17 s and 53 s were seen. Renaming is instant, so last
    # boot's contents are set aside before tmpfiles runs and deleted once the system is up.
    systemd.services.tmp-set-aside = {
      description = "Set last boot's /tmp aside";
      wantedBy = ["sysinit.target"];
      before = ["systemd-tmpfiles-setup.service"];
      unitConfig = {
        DefaultDependencies = false;
        RequiresMountsFor = "/tmp";
      };
      path = [pkgs.coreutils pkgs.findutils];
      serviceConfig.Type = "oneshot";
      script = ''
        # Only at boot: a switch starts this unit too, and /tmp is then in use.
        systemctl is-active --quiet systemd-tmpfiles-setup.service && exit 0
        mkdir -p /tmp/.reap
        find /tmp -mindepth 1 -maxdepth 1 ! -name .reap \
          -exec mv -t "$(mktemp -d -p /tmp/.reap)" {} +
      '';
    };
    systemd.services.tmp-reap = {
      description = "Delete last boot's /tmp";
      wantedBy = ["multi-user.target"];
      after = ["tmp-set-aside.service"];
      serviceConfig = {
        Type = "exec";
        ExecStart = "${pkgs.coreutils}/bin/rm -rf /tmp/.reap";
        Nice = 19;
        IOSchedulingClass = "idle";
      };
    };
    systemd.services.tmp-quota = {
      description = "Limit /tmp to 40G";
      wantedBy = ["multi-user.target"];
      unitConfig.RequiresMountsFor = "/tmp";
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${pkgs.btrfs-progs}/bin/btrfs qgroup limit 40G /tmp";
      };
    };

    # Nested subvolumes keep rebuildable data and churn apart from @home.
    systemd.tmpfiles.rules =
      ["d ${user.home}/.local/state/agents 0700 ${user.name} ${user.group} -"]
      ++ lib.mapAttrsToList (dir: mode: "v ${user.home}/${dir} ${mode} ${user.name} ${user.group} -") {
        ".cache" = "0755";
        "models" = "0755";
        ".local/share/Steam" = "0700";
        ".local/share/pnpm" = "0755";
        # Agent scratch is aged out by tmpfiles.
        ".local/state/agents/tmp" = "0700";
        "vms" = "0755";
      }
      # VM disk images are rewritten in place; copy-on-write fragments them.
      ++ ["h ${user.home}/vms - - - - +C"];
  };
}
