# pocketnix's GUI: each app as an Android window (wayland), and a whole sway
# desktop streamed into a tab (video, ⋮ → Desktop). There's no GPU: each app draws
# in software, and imv (OpenGL) or ghostty wouldn't start.
{
  shared.fireproof.gui.enable = true;

  nixos = {pkgs, ...}: {
    pocketnix.guest.gui.backends = ["wayland" "video"];

    environment.systemPackages = [
      pkgs.meld
      pkgs.swayimg
      pkgs.qalculate-gtk
    ];
  };
}
