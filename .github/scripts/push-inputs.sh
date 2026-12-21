#!/usr/bin/env bash
# Push the sources of the flake inputs that live on plain git hosts to the attic cache.
#
# Nix takes a locked input from a substituter before it asks the input's own host, so one
# good run lets every later one evaluate while tangled.org or gitlab.com is down.
# GitHub's are left out: they are large, and CI can't run without GitHub anyway.
#
# ATTIC is the cache URL, ATTIC_CACHE its name; `attic` must be logged in.
set -uo pipefail

: "${ATTIC:?ATTIC must be the cache URL, e.g. https://attic.example.com/nixos}"
: "${ATTIC_CACHE:?ATTIC_CACHE must be the cache name}"

jq -c '[.nodes[].locked // empty | select(.type == "git")] | unique_by(.narHash)[]' flake.lock |
  while read -r locked; do
    url=$(jq -r .url <<<"$locked")
    hash=$(jq -r .narHash <<<"$locked")
    path=$(nix-store --print-fixed-path --recursive sha256 "$(nix hash convert --to nix32 "$hash" | sed 's/^sha256://')" source)
    if nix path-info --store "$ATTIC" "$path" >/dev/null 2>&1; then
      echo "cached: $url"
      continue
    fi
    # dir and __final belong to the flake reference, not to the fetcher.
    fetched=$(LOCKED=$(jq -c 'del(.dir, .__final)' <<<"$locked") nix eval --impure --raw \
      --expr '(builtins.fetchTree (builtins.fromJSON (builtins.getEnv "LOCKED"))).outPath')
    if [ "$fetched" != "$path" ]; then
      echo "::warning::could not fetch $url to cache it"
      continue
    fi
    attic push "$ATTIC_CACHE" "$path" </dev/null || echo "::warning::could not push $url"
  done
