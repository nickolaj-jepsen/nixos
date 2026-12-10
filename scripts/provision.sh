#!/usr/bin/env -S bash -euo pipefail
# Provisions hosts/<host>, a pocketnix guest, onto the adb-attached phone: the app, its
# AVF grants, and the disk image with the host's keys written in. The deploy-remote of
# a phone: the keys are made here, travel only into the image, and git keeps the
# public halves. Needs a master identity (YubiKey) to rekey for them.
# Usage: scripts/provision.sh <host> [pocketnix provision args, e.g. --replace]

host=$1
shift

cd "$(dirname "$0")/.."

if [ "$(just eval fireproof.pocketnix.enable "$host")" != true ]; then
    echo "Error: $host is not a pocketnix guest (fireproof.pocketnix.enable)." >&2
    exit 1
fi

temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT

# The age identities root and the user decrypt with, into $temp/etc/age.
just secret enrol "$host" --into "$temp"

# The sshd host key, which modules/system/ssh/default.nix also copies to the user as their login key.
user=$(just eval fireproof.username "$host" | tr -d '"')
ssh-keygen -q -t ed25519 -N "" -C "$user@$host" -f "$temp/ssh_host_ed25519_key"
cp "$temp/ssh_host_ed25519_key.pub" "hosts/$host/keys/ssh.pub"
git add -- "hosts/$host/keys"

# Encrypt the host's secrets to the identities it is about to receive.
just secret rekey

nix --experimental-features 'nix-command flakes' run --inputs-from . pocketnix#provision -- \
    --image ".#nixosConfigurations.$host" \
    --inject /etc/age/system.identity="$temp/etc/age/system.identity" --mode 0400 \
    --inject /etc/age/user.identity="$temp/etc/age/user.identity" --mode 0400 \
    --inject /etc/ssh/ssh_host_ed25519_key="$temp/ssh_host_ed25519_key" --mode 0600 \
    --inject /etc/ssh/ssh_host_ed25519_key.pub="$temp/ssh_host_ed25519_key.pub" --mode 0644 \
    "$@"

echo "Provisioned. Commit hosts/$host/keys and what the rekey staged; its new SSH key reaches the other hosts at their next switch."
