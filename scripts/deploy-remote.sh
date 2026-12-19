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

# Untracked files are invisible to the flake.
git add -- "hosts/$host"

temp=${DEPLOY_KEYS:-}
if [ -n "$temp" ]; then
    for f in etc/age/system.identity etc/age/user.identity etc/ssh/ssh_host_ed25519_key etc/ssh/ssh_host_ed25519_key.pub; do
        [ -e "$temp/$f" ] || { echo "Error: $temp has no $f." >&2; exit 1; }
    done
    if ! cmp -s "$temp/etc/ssh/ssh_host_ed25519_key.pub" "hosts/$host/keys/ssh.pub"; then
        echo "Error: $temp isn't the keys hosts/$host/keys holds now." >&2
        exit 1
    fi
else
    temp=$(mktemp -d -p "${XDG_RUNTIME_DIR:-/tmp}" "deploy-$host.XXXXXX")
    # Until the rekey is done the keys are no use to a rerun.
    trap 'rm -rf "$temp"' EXIT

    # The age identities root and the user decrypt with, into $temp/etc/age.
    just secret enrol "$host" --into "$temp"

    # The sshd host key, which modules/system/ssh/default.nix also copies to the user as their login key.
    user=$(just eval fireproof.username "$host" | tr -d '"')
    install -d -m755 "$temp/etc/ssh"
    ssh-keygen -q -t ed25519 -N "" -C "$user@$host" -f "$temp/etc/ssh/ssh_host_ed25519_key"
    cp "$temp/etc/ssh/ssh_host_ed25519_key.pub" "hosts/$host/keys/ssh.pub"
    git add -- "hosts/$host/keys"

    # Encrypt the host's secrets to the identities it is about to receive.
    just secret rekey
fi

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
