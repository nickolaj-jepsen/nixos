{
  pkgs,
  lib,
  inputs,
  ...
}: let
  # The partitions and subvolumes of hosts/desktop/filesystems.nix. Written out, so a broken
  # desktop config can't break the image that repairs it.
  mount-desktop = pkgs.writeShellApplication {
    name = "mount-desktop";
    runtimeInputs = with pkgs; [cryptsetup util-linux];
    text = ''
      if [ "$(id -u)" -ne 0 ]; then
        echo "Run it as root: sudo mount-desktop" >&2
        exit 1
      fi
      if mountpoint -q /mnt; then
        echo "/mnt is already in use" >&2
        exit 1
      fi
      if [ ! -e /dev/mapper/crypted ]; then
        cryptsetup open /dev/disk/by-partuuid/3f97b831-56f0-4fd0-a83e-2df7b5e285a5 crypted
      fi
      mount -o subvol=@,compress=zstd:1,noatime /dev/mapper/crypted /mnt
      mount -o subvol=@nix,compress=zstd:1,noatime /dev/mapper/crypted /mnt/nix
      mount -o subvol=@home,compress=zstd:1,noatime /dev/mapper/crypted /mnt/home
      mount -o umask=0077 /dev/disk/by-partuuid/811a3c22-daaf-47d8-9b19-94adf986df12 /mnt/boot
      echo "The desktop is mounted on /mnt. 'sudo nixos-enter' opens a root shell in it."
    '';
  };
in {
  # Upstream minimal installation ISO as the base.
  imports = [
    "${inputs.nixpkgs}/nixos/modules/installer/cd-dvd/installation-cd-minimal.nix"
  ];

  users.motd = ''

    === NixOS installer and recovery ===

    To repair the desktop (Secure Boot must be off to boot this image):

      sudo mount-desktop   # asks for the disk passphrase, mounts it on /mnt
      sudo nixos-enter     # a root shell in it, with its own sbctl keys

    `desktop` starts a graphical session with Firefox, GParted and a file manager.
    `claude` is here too; it needs a login and a network (nmtui for WiFi).

    This image installs no host of its own. Either drive `nixos-anywhere` from a
    machine with this flake checked out

      just deploy-remote <host> root@<this-machine>   # FORMATS this disk

    or install by hand: nmtui for WiFi, then the host's disko config followed by
    nixos-install.

  '';

  # `services.getty.helpLine` is what shows at the TTY login prompt (BEFORE the user
  # logs in and sees the MOTD). Upstream sets it to a passwd/wpa_supplicant blurb
  # that's wrong for this flow.
  services.getty.helpLine = lib.mkForce ''

    Generic installer. Log in as 'nixos' (no password): nmtui for WiFi, then
    either `nixos-install` by hand or `just deploy-remote` over ssh.

  '';

  # Password root SSH is what `just deploy-remote` (nixos-anywhere) logs into.
  services.openssh = {
    enable = true;
    settings = {
      PermitRootLogin = lib.mkForce "yes";
      PasswordAuthentication = lib.mkForce true;
      KbdInteractiveAuthentication = lib.mkForce true;
    };
  };

  users.users.root = {
    initialHashedPassword = lib.mkForce null;
    initialPassword = lib.mkForce "nixos";
  };

  # Disable systemd-boot as we're using ISO bootloader
  boot.loader.systemd-boot.enable = lib.mkForce false;

  networking.networkmanager.enable = true;
  networking.wireless.enable = lib.mkForce false; # Conflicts with networkmanager

  # Installation tools
  environment.systemPackages = with pkgs; [
    # Disk tools
    gptfdisk
    parted
    cryptsetup
    btrfs-progs
    dosfstools
    ntfs3g

    # NixOS installation
    nixos-install-tools

    # Network tools
    wget
    curl
    git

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

    # Recovery
    mount-desktop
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

  system.stateVersion = "25.11";
}
