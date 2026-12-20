#!/usr/bin/env -S bash -euo pipefail
# Installs hosts/<host> onto user@target with nixos-anywhere. FORMATS the target disks.
# Usage: scripts/deploy-remote.sh <host> <user@target>
# The host gets new keys every time: they are made here, travel only to the target,
# and git keeps the public halves. Needs a master identity (YubiKey) to rekey for them.
# A failed run keeps its keys on tmpfs and says how to reuse them (DEPLOY_KEYS=<dir>),
# so a rerun needs no new keys and no second rekey.
# Optional LUKS TPM unlock after install:
#   sudo systemd-cryptenroll --tpm2-device=auto --tpm2-pcrs=7 /dev/disk/by-partlabel/disk-main-luks
# Never add a TPM-only slot with desktop.autologin; boot would reach a signed-in desktop.

host=$1
target=$2

cd "$(dirname "$0")/.."
# shellcheck source=scripts/_enrol-keys.sh
source scripts/_enrol-keys.sh

# Untracked files are invisible to the flake.
git add -- "hosts/$host"

prepare_host_keys "$host" DEPLOY_KEYS deploy temp

luks_key=$(mktemp -p "${XDG_RUNTIME_DIR:-/tmp}" "deploy-luks-$host.XXXXXX")
chmod 0400 "$luks_key"
trap 'rc=$?; rm -f "$luks_key"; if [ "$rc" -eq 0 ]; then rm -rf "$temp"; else echo "The keys stay in $temp (tmpfs). Rerun with DEPLOY_KEYS=$temp just deploy-remote $host $target, or delete it." >&2; fi' EXIT
just secret show luks-password > "$luks_key"
if [ ! -s "$luks_key" ]; then
    echo "Error: luks-password is empty; refusing to format disks." >&2
    exit 1
fi

nix --experimental-features 'nix-command flakes' run --inputs-from . nixpkgs#nixos-anywhere -- \
    --flake ".#$host" \
    --disk-encryption-keys /luks-password "$luks_key" \
    --extra-files "$temp" \
    --target-host "$target"

echo "Installed. Commit hosts/$host/keys and what the rekey staged; a trusted host's new SSH key reaches the others at their next switch."
