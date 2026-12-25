{
  nixos = {
    # cross-builds the Raspberry Pi kiosk SD image (~/dev/kiosk)
    boot.binfmt.emulatedSystems = ["aarch64-linux"];
    # After five mount events systemd holds back mounts for up to a second. The local mounts use
    # that up, and sysinit.target then waits for binfmt_misc.
    systemd.managerEnvironment.SYSTEMD_DEFAULT_MOUNT_RATE_LIMIT_BURST = "30";
  };
}
