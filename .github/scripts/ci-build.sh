#!/usr/bin/env bash
# Build one flake attr for CI.
#
# --single: the attr resolves to one toplevel (a whole host), so `nix build`
# gets there without fetching nix-fast-build's own Nix first.
set -uo pipefail

fast_build=1
if [ "${1:-}" = --single ]; then
  fast_build=
  shift
fi
attr=$1
limit=${BUILD_TIMEOUT:-100m}

tools=(nixpkgs#coreutils)
if [ -n "$fast_build" ]; then
  tools+=(nixpkgs#nix-fast-build)
  builder=(nix-fast-build --skip-cached --no-nom --no-link --eval-workers 1 --flake "$attr")
else
  builder=(nix build --no-link "$attr")
fi

# nix shell for coreutils: macOS runners have no GNU timeout.
exec nix shell --inputs-from . "${tools[@]}" --command \
  timeout --signal=INT --kill-after=2m "$limit" \
  "${builder[@]}"
