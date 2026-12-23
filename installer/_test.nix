{
  pkgs,
  inputs,
  modules,
  overlays,
  sshPublicKeys,
}:
pkgs.testers.runNixOSTest {
  name = "bootstrap";
  node.specialArgs = {inherit inputs;};
  # modules.nixos.nix sets nixpkgs.config.allowUnfree and overlays adds pkgs.unstable.
  node.pkgsReadOnly = false;

  nodes.machine = {
    imports = [
      overlays
      modules.nixos.fireproof-options
      modules.nixos.nix
      modules.nixos.yubikey
      modules.nixos.zram
      ./recovery.nix
      ./shell.nix
      ./desktop.nix
    ];

    fireproof = {
      username = "nixos";
      hostname = "nixos-recovery";
    };

    # installation-cd-minimal.nix supplies these on the real ISO.
    users.users.nixos = {
      isNormalUser = true;
      extraGroups = ["wheel"];
    };
    security.sudo.wheelNeedsPassword = false;

    users.users.root.openssh.authorizedKeys.keys = sshPublicKeys;
    users.users.nixos.openssh.authorizedKeys.keys = sshPublicKeys;

    virtualisation.memorySize = 2048;
    system.stateVersion = "26.11";
  };

  testScript = ''
    machine.wait_for_unit("multi-user.target")

    with subtest("hostname, offline docs, services and zram"):
        assert machine.succeed("hostname").strip() == "nixos-recovery"
        machine.succeed("test -f /etc/recovery/docs/homelab-rebuild.md")
        machine.wait_for_unit("avahi-daemon.service")
        machine.wait_for_unit("tailscaled.service")
        machine.succeed("systemctl is-active pcscd.socket || systemctl is-active pcscd.service")
        assert "zram0" in machine.succeed("swapon --show")

    with subtest("SSH hardening and fleet keys"):
        machine.wait_for_unit("sshd.service")
        sshd_cfg = machine.succeed("sshd -T").lower()
        assert "passwordauthentication no" in sshd_cfg, sshd_cfg
        assert "kbdinteractiveauthentication no" in sshd_cfg, sshd_cfg
        assert "permitrootlogin prohibit-password" in sshd_cfg, sshd_cfg
        root_keys = machine.succeed("cat /etc/ssh/authorized_keys.d/root")
        user_keys = machine.succeed("cat /etc/ssh/authorized_keys.d/nixos")
        assert "ssh-ed25519" in root_keys
        assert "ssh-ed25519" in user_keys

    with subtest("enable-ssh-password enables runtime password SSH"):
        machine.succeed("printf 'recovery-test-pass\\n' | enable-ssh-password")
        sshd_cfg = machine.succeed("sshd -T").lower()
        assert "passwordauthentication yes" in sshd_cfg, sshd_cfg
        assert "kbdinteractiveauthentication yes" in sshd_cfg, sshd_cfg
        assert "permitrootlogin yes" in sshd_cfg, sshd_cfg

    with subtest("rescue-mount and rescue-umount on loopback disko LUKS+btrfs"):
        machine.succeed("""
          set -euo pipefail
          truncate -s 256M /tmp/disk.img
          loop=$(losetup -fP --show /tmp/disk.img)
          echo "$loop" > /tmp/loopdev
          sgdisk -Z "$loop"
          sgdisk -n 1:0:+64M -t 1:EF00 -c 1:disk-main-ESP "$loop"
          sgdisk -n 2:0:0 -t 2:8300 -c 2:disk-main-luks "$loop"
          partprobe "$loop"
          udevadm settle
          mkfs.vfat -F32 /dev/disk/by-partlabel/disk-main-ESP
          printf 'testpass' | cryptsetup luksFormat --type luks2 --batch-mode /dev/disk/by-partlabel/disk-main-luks -
          printf 'testpass' | cryptsetup open /dev/disk/by-partlabel/disk-main-luks crypted -
          mkfs.btrfs -f /dev/mapper/crypted
          mkdir -p /mnt
          mount /dev/mapper/crypted /mnt
          btrfs subvolume create /mnt/@
          btrfs subvolume create /mnt/@nix
          btrfs subvolume create /mnt/@home
          echo root-ok > /mnt/@/sentinel
          echo nix-ok > /mnt/@nix/sentinel
          echo home-ok > /mnt/@home/sentinel
          umount /mnt
          mount /dev/disk/by-partlabel/disk-main-ESP /mnt
          echo boot-ok > /mnt/sentinel
          umount /mnt
          cryptsetup close crypted
          udevadm settle
        """)
        machine.succeed("printf 'testpass\\n' | rescue-mount")
        assert machine.succeed("cat /mnt/sentinel").strip() == "root-ok"
        assert machine.succeed("cat /mnt/nix/sentinel").strip() == "nix-ok"
        assert machine.succeed("cat /mnt/home/sentinel").strip() == "home-ok"
        assert machine.succeed("cat /mnt/boot/sentinel").strip() == "boot-ok"
        machine.succeed("rescue-umount")
        machine.fail("mountpoint -q /mnt")
        machine.fail("test -e /dev/mapper/crypted")
        machine.succeed("losetup -d $(cat /tmp/loopdev)")

    with subtest("recovery tools and desktop user config"):
        for tool in [
            "age",
            "age-plugin-yubikey",
            "ykman",
            "sbctl",
            "tpm2_pcrread",
            "restic",
            "mdadm",
            "disko",
            "nixos-anywhere",
            "claude",
            "gparted",
            "mount-desktop",
        ]:
            machine.succeed(f"command -v {tool}")
        machine.wait_for_unit("home-manager-nixos.service")
        machine.succeed("su - nixos -c 'command -v wl-copy'")
        machine.succeed("test -e /home/nixos/.config/umbriel/config.toml")
  '';
}
