#!/usr/bin/env bash
# Decide which configurations of one class a commit actually changes, for its build matrix.
# Usage: ci-plan.sh nixos|darwin
#
# A toplevel whose output the cache can already serve was built by an earlier
# run, so there is nothing left to prove about it: the matrix only carries what
# is left. Fails open — anything that can't be evaluated or checked gets built.
#
# ATTIC is the cache URL (e.g. https://attic.example.com/nixos). Output:
# `matrix`, a JSON array of {host, runner}.
set -uo pipefail

: "${ATTIC:?ATTIC must be the cache URL, e.g. https://attic.example.com/nixos}"

case ${1:-} in
nixos) configurations=nixosConfigurations toplevel=config.system.build.toplevel ;;
darwin) configurations=darwinConfigurations toplevel=system ;;
*)
  echo "usage: ci-plan.sh nixos|darwin" >&2
  exit 2
  ;;
esac

dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT

mapfile -t hosts < <(nix eval --json ".#$configurations" --apply builtins.attrNames |
  jq -r '.[] | select(startswith("bootstrap") | not)')
if [ "${#hosts[@]}" -eq 0 ]; then
  echo "::error::no $configurations to plan; refusing to skip the build"
  exit 1
fi

# One process per host, no eval cache: parallel evals otherwise stall on its SQLite lock.
# shellcheck disable=SC2016 # the substitutions belong to the subshell xargs fills in
printf '%s\n' "${hosts[@]}" | xargs -P 4 -I{} bash -c '
  nix eval --no-eval-cache --raw ".#$3.$1.config.nixpkgs.hostPlatform.system" >"$2/$1.system" 2>/dev/null
  out=$(nix eval --no-eval-cache --raw ".#$3.$1.$4.outPath" 2>/dev/null) || exit 0
  printf "%s\n" "$out" >"$2/$1"
' _ {} "$dir" "$configurations" "$toplevel"

# A host builds natively: the runners don't emulate other architectures.
runner() {
  case $(cat "$dir/$1.system" 2>/dev/null) in
  aarch64-linux) echo ubuntu-24.04-arm ;;
  *-darwin) echo macos-latest ;;
  *) if [ "$configurations" = darwinConfigurations ]; then echo macos-latest; else echo ubuntu-latest; fi ;;
  esac
}

build=()
rows=()
for host in "${hosts[@]}"; do
  out=$(cat "$dir/$host" 2>/dev/null)
  if [ -z "$out" ]; then
    reason="evaluating it failed"
  elif nix path-info --store "$ATTIC" "$out" >/dev/null 2>&1; then
    rows+=("| $host | no | already in the cache |")
    continue
  else
    reason="not in the cache"
  fi
  build+=("$(jq -nc --arg host "$host" --arg runner "$(runner "$host")" '{$host, $runner}')")
  rows+=("| $host | yes | $reason |")
done

if [ "${#build[@]}" -eq 0 ]; then
  matrix='[]'
else
  matrix=$(printf '%s\n' "${build[@]}" | jq -sc .)
fi

{
  echo "### Build plan"
  echo
  echo "| configuration | build | why |"
  echo "| --- | --- | --- |"
  printf '%s\n' "${rows[@]}"
} | tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}"

echo "matrix=$matrix" | tee -a "${GITHUB_OUTPUT:-/dev/null}"
