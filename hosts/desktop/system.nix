{
  nixos = {
    programs.steam.enable = true;

    users.users.nickolaj.extraGroups = ["dialout"]; # SO-101 arm's USB serial adapter (rustyarm)

    # builds phone-vm's aarch64 disk image
    boot.binfmt.emulatedSystems = ["aarch64-linux"];
    systemd.settings.Manager.DefaultTimeoutStopSec = "15s";
    systemd.user.settings.Manager.DefaultTimeoutStopSec = "15s";
  };
}
