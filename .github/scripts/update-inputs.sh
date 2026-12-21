#!/usr/bin/env bash
# Update every flake input. When that fails, go one input at a time, so one host being down
# holds back only its own input. The held-back names go to $GITHUB_OUTPUT as `held`.
set -uo pipefail

held=()
if ! nix flake update; then
  echo "::warning::updating all inputs at once failed; updating them one at a time"
  mapfile -t inputs < <(jq -r '.nodes[.root].inputs | keys[]' flake.lock)
  for input in "${inputs[@]}"; do
    nix flake update "$input" || nix flake update "$input" || held+=("$input")
  done
  # Every input failing is this runner or this flake, not a host.
  if [ "${#held[@]}" -eq "${#inputs[@]}" ]; then
    echo "::error::no input could be updated"
    exit 1
  fi
fi

if [ "${#held[@]}" -gt 0 ]; then
  echo "::warning::held back: ${held[*]}"
fi
if [ -n "${GITHUB_OUTPUT:-}" ]; then
  echo "held=${held[*]}" >>"$GITHUB_OUTPUT"
fi
