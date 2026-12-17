# Builds kache's main branch with nixpkgs' recipe, for link keys that include
# NIX_LDFLAGS (kunobi-ninja/kache#2239). Without it, a checkout built after its Nix
# shell changed can get a cached binary whose RUNPATH names the old shell's libraries.
# Once unstable has a release after 2.5.1, its build is used untouched.
{
  lib,
  unstable,
}: let
  base = unstable.kache;
in
  if lib.versionOlder "2.5.1" base.version
  then base
  else
    base.overrideAttrs {
      version = "2.5.1-unstable-2026-12-17";
      src = unstable.fetchFromGitHub {
        owner = "kunobi-ninja";
        repo = "kache";
        rev = "120ef068595ed6719475bbdd45fdc21fe45b570c";
        hash = "sha256-oAvXPdUFgPYaIA9OlWJo1H5SLNjr8DINQf8FZbweg3k=";
      };
      cargoHash = "sha256-0jf5zYpoK0W1/f2wZvZljKJHqKUz1C5E1+DqaVlSq00=";
      # The binary reports only the last release.
      preVersionCheck = "version=2.5.1";
    }
