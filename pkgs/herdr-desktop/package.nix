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
      # 0.1.21 reworded the update hint targeted by nixpkgs' Settings patch.
      postPatch =
        lib.replaceStrings
        ["A build from source: it updates with git, not here."]
        ["This build updates with git."]
        prev.postPatch;
    })
