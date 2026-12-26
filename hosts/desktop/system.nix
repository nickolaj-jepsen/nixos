{
  nixos = {
    programs.steam.enable = true;

    users.users.nickolaj.extraGroups = ["dialout"]; # SO-101 arm's USB serial adapter (rustyarm)

    # builds phone-vm's aarch64 disk image
    boot.binfmt.emulatedSystems = ["aarch64-linux"];
    # After five mount events systemd holds back mounts for up to a second. The local mounts use
    # that up, and sysinit.target then waits for binfmt_misc.
    systemd.managerEnvironment.SYSTEMD_DEFAULT_MOUNT_RATE_LIMIT_BURST = "30";
    systemd.settings.Manager.DefaultTimeoutStopSec = "15s";
    systemd.user.settings.Manager.DefaultTimeoutStopSec = "15s";
  };
}
