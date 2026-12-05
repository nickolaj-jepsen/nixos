#!/usr/bin/env -S bash -euo pipefail
# Installs hosts/<host> onto user@target with nixos-anywhere. FORMATS the target disks.
# Usage: scripts/deploy-remote.sh <host> <user@target>
# The host gets new keys every time: they are made here, travel only to the target,
# and git keeps the public halves. Needs a master identity (YubiKey) to rekey for them.
# Optional LUKS TPM unlock after install:
#   sudo systemd-cryptenroll --tpm2-device=auto --tpm2-pcrs=7 /dev/disk/by-partlabel/disk-main-luks
# Never add a TPM-only slot with desktop.autologin; boot would reach a signed-in desktop.

host=$1
target=$2

cd "$(dirname "$0")/.."

nixcmd=(nix --experimental-features 'nix-command flakes')

# Untracked files are invisible to the flake.
git add -- "hosts/$host"

temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT

# The age identities root and the user decrypt with, into $temp/etc/age.
"${nixcmd[@]}" run .#age-secrets -- enrol "$host" --into "$temp"

# The sshd host key, which modules/system/ssh.nix also copies to the user as their login key.
user=$(just eval fireproof.username "$host" | tr -d '"')
install -d -m755 "$temp/etc/ssh"
ssh-keygen -q -t ed25519 -N "" -C "$user@$host" -f "$temp/etc/ssh/ssh_host_ed25519_key"
cp "$temp/etc/ssh/ssh_host_ed25519_key.pub" "secrets/hosts/$host/id_ed25519.pub"
git add -- "secrets/hosts/$host"

# Encrypt the host's secrets to the identities it is about to receive.
just secret-rekey

"${nixcmd[@]}" run github:nix-community/nixos-anywhere -- \
    --flake ".#$host" \
    --disk-encryption-keys /luks-password <(just decrypt secrets/luks-password.age) \
    --extra-files "$temp" \
    --target-host "$target"

echo "Installed. Commit secrets/; a trusted host's new SSH key reaches the others at their next switch."
