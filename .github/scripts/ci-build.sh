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

tools=()
if ! command -v timeout >/dev/null 2>&1; then
  # macOS runners have no GNU timeout.
  tools+=(nixpkgs#coreutils)
fi
if [ -n "$fast_build" ]; then
  tools+=(nixpkgs#nix-fast-build)
  builder=(nix-fast-build --skip-cached --no-nom --no-link --eval-workers 1 --flake "$attr")
else
  builder=(nix build --no-link "$attr")
fi

cmd=(timeout --signal=INT --kill-after=2m "$limit" "${builder[@]}")
if [ "${#tools[@]}" -gt 0 ]; then
  exec nix shell --inputs-from . "${tools[@]}" --command "${cmd[@]}"
fi
exec "${cmd[@]}"
