#!/usr/bin/env -S bash -euo pipefail
# Provisions hosts/<host>, a pocketnix guest, onto the adb-attached phone: the app, its
# AVF grants, and the disk image with the host's keys written in. The deploy-remote of
# a phone: the keys are made here, travel only into the image, and git keeps the
# public halves. Needs a master identity (YubiKey) to rekey for them.
# Usage: scripts/provision.sh <host> [pocketnix provision args, e.g. --replace]
# A failed run keeps its keys on tmpfs and says how to reuse them (PROVISION_KEYS=<dir>),
# so a rerun needs no new keys and no second rekey.

host=$1
shift

cd "$(dirname "$0")/.."

if [ "$(just eval fireproof.pocketnix.enable "$host")" != true ]; then
    echo "Error: $host is not a pocketnix guest (fireproof.pocketnix.enable)." >&2
    exit 1
fi

keys=${PROVISION_KEYS:-}
if [ -n "$keys" ]; then
    for f in etc/age/system.identity etc/age/user.identity ssh_host_ed25519_key ssh_host_ed25519_key.pub; do
        [ -e "$keys/$f" ] || { echo "Error: $keys has no $f." >&2; exit 1; }
    done
    if ! cmp -s "$keys/ssh_host_ed25519_key.pub" "hosts/$host/keys/ssh.pub"; then
        echo "Error: $keys isn't the keys hosts/$host/keys holds now." >&2
        exit 1
    fi
else
    keys=$(mktemp -d -p "${XDG_RUNTIME_DIR:-/tmp}" "provision-$host.XXXXXX")
    # Until the rekey is done the keys are no use to a rerun.
    trap 'rm -rf "$keys"' EXIT

    # The age identities root and the user decrypt with, into $keys/etc/age.
    just secret enrol "$host" --into "$keys"

    # The sshd host key, which modules/system/ssh/default.nix also copies to the user as their login key.
    user=$(just eval fireproof.username "$host" | tr -d '"')
    ssh-keygen -q -t ed25519 -N "" -C "$user@$host" -f "$keys/ssh_host_ed25519_key"
    cp "$keys/ssh_host_ed25519_key.pub" "hosts/$host/keys/ssh.pub"
    git add -- "hosts/$host/keys"

    # Encrypt the host's secrets to the identities it is about to receive.
    just secret rekey
fi

# The keys go once they're in the image; a failure keeps them for the rerun.
trap 'if [ $? -eq 0 ]; then rm -rf "$keys"; else echo "The keys stay in $keys (tmpfs). Rerun with PROVISION_KEYS=$keys just provision $host, or delete it." >&2; fi' EXIT

nix --experimental-features 'nix-command flakes' run --inputs-from . pocketnix#provision -- \
    --image ".#nixosConfigurations.$host" \
    --inject /etc/age/system.identity="$keys/etc/age/system.identity" --mode 0400 \
    --inject /etc/age/user.identity="$keys/etc/age/user.identity" --mode 0400 \
    --inject /etc/ssh/ssh_host_ed25519_key="$keys/ssh_host_ed25519_key" --mode 0600 \
    --inject /etc/ssh/ssh_host_ed25519_key.pub="$keys/ssh_host_ed25519_key.pub" --mode 0644 \
    "$@"

echo "Provisioned. Commit hosts/$host/keys and what the rekey staged; its new SSH key reaches the other hosts at their next switch."
