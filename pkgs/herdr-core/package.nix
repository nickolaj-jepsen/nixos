# Tracks herdr-core releases ahead of nixpkgs, the way pkgs/pi-coding-agent does:
# the pins live in ./release.json and the build is nixpkgs'. Once unstable has the
# pinned release or a newer one, its build is used untouched, so it comes from
# cache.nixos.org instead of a Rust and Zig compile.
{
  lib,
  unstable,
}: let
  release = lib.importJSON ./release.json;
  base = unstable.herdr-core;
in
  if lib.versionAtLeast base.version release.version
  then base
  else
    base.overrideAttrs (_: prev: {
      inherit (release) version cargoHash;
      # nixpkgs derives the tag, the vendored crates and the Zig packages from
      # version and src, so only the hashes it hardcodes are replaced.
      src = prev.src.overrideAttrs {outputHash = release.srcHash;};
      zigDeps = prev.zigDeps.overrideAttrs {outputHash = release.zigDepsHash;};
      # nixpkgs' 0.1.23 recipe drops the tests and their sandbox patches, which no
      # longer apply; they are the tail of the older postPatch. Both lines can go
      # once unstable has that recipe.
      postPatch = lib.head (lib.splitString "# The tests use /var/tmp" prev.postPatch);
      doCheck = false;
    })
