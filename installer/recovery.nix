{
  pkgs,
  lib,
  inputs,
  ...
}: let
  # Narrow fileset so unrelated repo commits don't invalidate bootstrap's CI/attic cache.
  recoveryFiles = lib.fileset.toSource {
    root = ../.;
    fileset = lib.fileset.unions [
      ../docs
      ../hosts/_templates/disko
      ../hosts/desktop/disk-configuration.nix
      ../hosts/homelab/disk-configuration.nix
      ../hosts/laptop/disk-configuration.nix
      ../hosts/work/disk-configuration.nix
      ../hosts/minilab/disk-configuration.nix
    ];
  };

  enable-ssh-password = pkgs.writeShellApplication {
    name = "enable-ssh-password";
    runtimeInputs = with pkgs; [shadow systemd coreutils];
    text = ''
      if [ "$(id -u)" -ne 0 ]; then
        echo "Run it as root: sudo enable-ssh-password" >&2
        exit 1
      fi

      if [ -t 0 ]; then
        passwd root
      else
        IFS= read -r pass
        if [ -z "$pass" ]; then
          echo "Error: empty password received on stdin." >&2
          exit 1
        fi
        printf 'root:%s\n' "$pass" | chpasswd
      fi

      install -d -m 0755 /run/sshd-override.d
      cat > /run/sshd-override.d/99-password.conf <<'EOF'
      PermitRootLogin yes
      PasswordAuthentication yes
      KbdInteractiveAuthentication yes
      EOF

      systemctl reload sshd.service
      echo "Temporary root password SSH enabled until reboot."
    '';
  };

  rescue-mount = pkgs.writeShellApplication {
    name = "rescue-mount";
    runtimeInputs = with pkgs; [cryptsetup util-linux btrfs-progs mdadm coreutils];
    text = ''
      desktop_luks=/dev/disk/by-partuuid/3f97b831-56f0-4fd0-a83e-2df7b5e285a5
      desktop_esp=/dev/disk/by-partuuid/811a3c22-daaf-47d8-9b19-94adf986df12
      disko_luks=/dev/disk/by-partlabel/disk-main-luks
      disko_esp=/dev/disk/by-partlabel/disk-main-ESP

      usage() {
        echo "Usage: sudo rescue-mount [auto|desktop|disko|homelab]" >&2
      }

      if [ "$(id -u)" -ne 0 ]; then
        echo "Run it as root: sudo rescue-mount [auto|desktop|disko|homelab]" >&2
        exit 1
      fi
      if mountpoint -q /mnt; then
        echo "/mnt is already in use" >&2
        exit 1
      fi

      mount_subvol() {
        local dev=$1 subvol=$2 target=$3 opts=$4
        mkdir -p "$target"
        mount -o "subvol=$subvol,$opts" "$dev" "$target"
      }

      mount_desktop() {
        if [ ! -e /dev/mapper/crypted ]; then
          cryptsetup open "$desktop_luks" crypted
        fi
        mount_subvol /dev/mapper/crypted @ /mnt compress=zstd:1,noatime
        mount_subvol /dev/mapper/crypted @nix /mnt/nix compress=zstd:1,noatime
        mount_subvol /dev/mapper/crypted @home /mnt/home compress=zstd:1,noatime
        mount_subvol /dev/mapper/crypted @tmp /mnt/tmp compress=zstd:1,noatime
        mount_subvol /dev/mapper/crypted @docker /mnt/var/lib/docker compress=zstd:1,noatime
        mkdir -p /mnt/boot
        mount -o umask=0077 "$desktop_esp" /mnt/boot
      }

      mount_disko() {
        if [ ! -e /dev/mapper/crypted ]; then
          cryptsetup open "$disko_luks" crypted
        fi
        mount_subvol /dev/mapper/crypted @ /mnt compress=zstd,noatime
        mount_subvol /dev/mapper/crypted @nix /mnt/nix compress=zstd,noatime
        mount_subvol /dev/mapper/crypted @home /mnt/home compress=zstd,noatime
        mkdir -p /mnt/boot
        mount -o umask=0077 "$disko_esp" /mnt/boot
      }

      find_md_by_fstype() {
        local want=$1 preferred=$2
        if [ -b "$preferred" ]; then
          printf '%s\n' "$preferred"
          return 0
        fi
        local dev fstype
        for dev in /dev/md*; do
          [ -b "$dev" ] || continue
          fstype=$(blkid -s TYPE -o value "$dev" 2>/dev/null || true)
          if [ "$fstype" = "$want" ]; then
            printf '%s\n' "$dev"
            return 0
          fi
        done
        return 1
      }

      mount_homelab() {
        mdadm --assemble --scan || true
        local sys_dev boot_dev
        sys_dev=$(find_md_by_fstype btrfs /dev/md/system) || {
          echo "Error: could not find homelab btrfs mdadm array." >&2
          exit 1
        }
        boot_dev=$(find_md_by_fstype vfat /dev/md/boot) || {
          echo "Error: could not find homelab vfat boot mdadm array." >&2
          exit 1
        }
        mount_subvol "$sys_dev" @ /mnt compress=zstd,noatime
        mount_subvol "$sys_dev" @nix /mnt/nix compress=zstd,noatime
        mount_subvol "$sys_dev" @home /mnt/home compress=zstd,noatime
        mkdir -p /mnt/boot
        mount -o umask=0077 "$boot_dev" /mnt/boot
      }

      target=''${1:-auto}
      case "$target" in
        desktop) mount_desktop ;;
        disko) mount_disko ;;
        homelab) mount_homelab ;;
        auto)
          if [ -e "$desktop_luks" ]; then
            echo "Detected desktop layout."
            mount_desktop
          elif [ -e "$disko_luks" ]; then
            echo "Detected disko LUKS layout."
            mount_disko
          elif mdadm --assemble --scan >/dev/null 2>&1 || [ -e /dev/md/system ]; then
            if find_md_by_fstype btrfs /dev/md/system >/dev/null; then
              echo "Detected homelab mdadm layout."
              mount_homelab
            else
              echo "No known fleet layout detected." >&2
              lsblk -f >&2
              usage
              exit 1
            fi
          else
            echo "No known fleet layout detected." >&2
            lsblk -f >&2
            usage
            exit 1
          fi
          ;;
        -h | --help)
          usage
          exit 0
          ;;
        *)
          usage
          exit 1
          ;;
      esac

      echo "'sudo nixos-enter' opens a root shell in /mnt; 'sudo rescue-umount' unmounts and closes it."
    '';
  };

  mount-desktop = pkgs.writeShellApplication {
    name = "mount-desktop";
    runtimeInputs = [rescue-mount];
    text = ''
      exec rescue-mount desktop "$@"
    '';
  };

  rescue-umount = pkgs.writeShellApplication {
    name = "rescue-umount";
    runtimeInputs = with pkgs; [cryptsetup util-linux mdadm];
    text = ''
      if [ "$(id -u)" -ne 0 ]; then
        echo "Run it as root: sudo rescue-umount" >&2
        exit 1
      fi
      if mountpoint -q /mnt; then
        umount -R /mnt
        echo "Unmounted /mnt."
      fi
      if [ -e /dev/mapper/crypted ]; then
        cryptsetup close crypted
        echo "Closed /dev/mapper/crypted."
      fi
      if compgen -G '/dev/md*' >/dev/null; then
        mdadm --stop --scan || true
      fi
    '';
  };
in {
  networking.hostName = lib.mkForce "nixos-recovery";

  services.avahi = {
    enable = true;
    nssmdns4 = true;
    openFirewall = true;
    settings.publish = {
      disable-publishing = false;
      publish-addresses = true;
    };
  };

  # Manual login only (`tailscale up`): no auth key baked into the unencrypted image.
  services.tailscale.enable = true;

  # Software RAID support for homelab rescue.
  boot.swraid = {
    enable = true;
    mdadmConf = "PROGRAM ${pkgs.coreutils}/bin/true";
  };

  # Offline runbooks and host disk layouts.
  environment.etc."recovery".source = recoveryFiles;

  users.motd = ''

    === NixOS installer and recovery (nixos-recovery.local) ===

    To repair a fleet host (Secure Boot must be off to boot this image):

      sudo rescue-mount [auto|desktop|disko|homelab]   # mounts the target on /mnt
      sudo nixos-enter                                 # root shell in /mnt
      sudo rescue-umount                               # unmount and close when done

    Graphical session: `desktop` (`desktop --software` if GPU rendering fails).
    Network / remote access: `nmtui` for WiFi, `tailscale up` for tailnet.
    Offline runbooks & disk configs: /etc/recovery/docs
    `claude` is here too; it needs a login and a network.

    SSH allows fleet keys only by default. For an untrusted machine:

      sudo enable-ssh-password   # sets a temporary root password until reboot

    This image installs no host of its own. Drive `nixos-anywhere` from a machine
    with this flake checked out:

      just deploy-remote <host> root@nixos-recovery.local   # FORMATS this disk

  '';

  # `services.getty.helpLine` is what shows at the TTY login prompt (BEFORE the user
  # logs in and sees the MOTD). \4 expands to the machine's IPv4 address.
  services.getty.helpLine = lib.mkForce ''

    Recovery & installer: nixos-recovery.local (\4)
    Log in as 'nixos' (no password): `nmtui` for WiFi, `desktop` for GUI,
    `sudo rescue-mount` to mount a host, or from a trusted host:
      just deploy-remote <host> root@nixos-recovery.local

  '';

  # Fleet SSH keys only by default; `enable-ssh-password` drops a runtime override
  # into /run/sshd-override.d/ (Include sorts ahead of K/P in settingsFormat).
  services.openssh = {
    enable = true;
    settings = {
      Include = "/run/sshd-override.d/*.conf";
      PermitRootLogin = lib.mkForce "prohibit-password";
      PasswordAuthentication = lib.mkForce false;
      KbdInteractiveAuthentication = lib.mkForce false;
    };
  };
  # nixpkgs ties PAM unixAuth to build-time PasswordAuthentication; keep it on so
  # `enable-ssh-password` works without rebuilding sshd's PAM config.
  security.pam.services.sshd.unixAuth = lib.mkForce true;
  systemd.tmpfiles.rules = ["d /run/sshd-override.d 0755 root root -"];

  # Recovery and installation tools.
  environment.systemPackages = with pkgs; [
    # Disk tools
    gptfdisk
    parted
    cryptsetup
    btrfs-progs
    dosfstools
    ntfs3g
    compsize
    hdparm

    # NixOS installation
    nixos-install-tools
    inputs.disko.packages.${pkgs.stdenv.hostPlatform.system}.disko
    nixos-anywhere

    # Network tools
    wget
    curl
    git
    ethtool
    dig
    mtr
    iperf3

    # Editors
    vim
    nano

    # System tools
    htop
    pciutils
    usbutils
    lsof

    # Hardware detection
    nixos-facter

    # YubiKey / age secrets
    age
    age-plugin-yubikey
    yubikey-manager

    # Homelab / storage / TPM
    mdadm
    restic
    mergerfs
    sqlite
    tpm2-tools

    # Recovery
    rescue-mount
    rescue-umount
    mount-desktop
    enable-ssh-password
    sbctl
    efibootmgr
    smartmontools
    ddrescue
    testdisk
    nvme-cli
    tmux
    rsync
    claude-code
  ];
}
