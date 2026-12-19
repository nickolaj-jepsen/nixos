# phone-vm — NixOS on the Pixel 8 Pro, a lean dev env run by the
# pocketnix app (modules/system/pocketnix.nix). Never evaluate or build on the
# phone, it freezes: CI builds it into attic, and the desktop builds aarch64.
#
# Install, with the phone on adb: `just provision phone-vm` (`--replace` over an
# existing guest). It enrols new keys, rekeys and writes them into the image.
# tailscaled enrols it as `phone-vm` (delete an older node of that name first, or
# it becomes `phone-vm-1`), and the ssh alias reaches it by that name:
# `just switch phone-vm phone-vm`. Before that, over USB: `adb forward tcp:2222
# tcp:2222`, then `NIX_SSHOPTS="-p 2222" just switch phone-vm nickolaj@localhost`.
{
  class = "nixos";

  shared = {
    fireproof.hostname = "phone-vm";
    fireproof.trusted = true;
    fireproof.pocketnix.enable = true;

    fireproof.dev.enable = true;
    fireproof.dev.intellij.enable = false;
    fireproof.dev.clickhouse.enable = false;
    # Disk is scarce on the phone (~500 MiB together) and these have no use there.
    fireproof.docker.enable = false;
    fireproof.dev.tilt.enable = false;
    fireproof.dev.copilot.enable = false;
    # The image carries the whole closure: Rust (rustc and LLVM come with cargo), Codex,
    # agent-browser's Chromium and mdfried are ~3 GiB of it.
    fireproof.dev.rust.enable = false;
    fireproof.dev.codex.enable = false;
    fireproof.dev.antigravity.enable = false;
    fireproof.dev.pi.agent-browser.enable = false;
    fireproof.dev.mdfried.enable = false;
  };

  nixos = {
    nixpkgs.hostPlatform = "aarch64-linux";
    # A full-width build inside the VM freezes the whole phone; stay slow but usable.
    nix.settings = {
      max-jobs = 1;
      cores = 2;
    };
  };
}
