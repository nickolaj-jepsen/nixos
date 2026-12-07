# Tracks Herdr's desktop app (herdrdev/herdr-app) ahead of nixpkgs, the way
# pkgs/herdr-core does: pins in ./release.json, nixpkgs' build, and nixpkgs' own
# cached build once unstable has the pinned release or a newer one.
{
  lib,
  unstable,
  herdr-core,
}: let
  release = lib.importJSON ./release.json;
  # The app carries its herdr-core's store path. With unstable's own herdr-core
  # this is unstable's herdr-desktop, store path and all.
  base = unstable.herdr-desktop.override {inherit herdr-core;};
in
  if lib.versionAtLeast base.version release.version
  then base
  else
    base.overrideAttrs (_: prev: {
      inherit (release) version cargoHash;
      src = prev.src.overrideAttrs {outputHash = release.srcHash;};
      zigDeps = prev.zigDeps.overrideAttrs {outputHash = release.zigDepsHash;};
      # nixpkgs' 0.1.20 recipe drops the tests and their sandbox patches, which no
      # longer apply; they are the tail of the older postPatch. Both lines can go
      # once unstable has that recipe.
      postPatch = lib.head (lib.splitString "# The tests use /var/tmp" prev.postPatch);
      doCheck = false;
    })
