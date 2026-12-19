#!/usr/bin/env -S bash -euo pipefail
# Creates hosts/<host>/ (a card, not an install). Its keys are made where the host is:
# by `just deploy-remote` at install, or by `just secret enrol` on a machine that already runs.
# Usage: scripts/new-host.sh <host> <username>

host=$1
user=$2

if ! [[ "$host" =~ ^[a-zA-Z0-9._-]+$ ]]; then
    echo "Error: Invalid hostname '$host'." >&2
    exit 1
fi
if ! [[ "$user" =~ ^[a-z_][a-z0-9_-]*$ ]]; then
    echo "Error: Invalid username '$user'." >&2
    exit 1
fi

cd "$(dirname "$0")/.."

if [ -d "hosts/$host" ]; then
    echo "Error: Host '$host' already exists."
    exit 1
fi

echo "Setting up folders"
mkdir -p "hosts/$host"

# Discovery is the presence of host.nix.
sed -e "s/@HOST@/$host/g" -e "s/@USER@/$user/g" > "hosts/$host/host.nix" <<'EOF'
# @HOST@'s host card: the feature toggles it enables + its facts. The
# presence of this file is what makes hosts/@HOST@/ a discovered host.
# Every host file is a card: enable features via
# `shared.fireproof.<feature>.enable = true`, add settings for the host's
# class under its bucket, and host-specific home-manager tweaks under
# `homeManager`.
{
  shared = {
    fireproof.hostname = "@HOST@";
    fireproof.username = "@USER@";
    # Enable features, e.g.:
    # fireproof.desktop.enable = true;
    # fireproof.dev.enable = true;
  };
}
EOF

release=$(nix --experimental-features 'nix-command flakes' eval --inputs-from . --raw nixpkgs#lib.trivial.release)
cat > "hosts/$host/state-version.nix" <<EOF
# Install-time release; never bump.
{
  nixos.system.stateVersion = "$release";
  homeManager.home.stateVersion = "$release";
}
EOF

# Untracked files are invisible to the flake.
git add -- "hosts/$host"

echo "Host '$host' created and staged; it is discovered automatically."
echo "Edit hosts/$host/host.nix to enable features via fireproof.*.enable — see modules/base/fireproof.nix."
echo "It builds once it has keys: 'just deploy-remote $host root@<ip>' to install it, or"
echo "'just secret enrol $host' on the machine itself followed by 'just secret rekey'; that route also"
echo "wants hosts/$host/keys/ssh.pub: a copy of the machine's ~/.ssh/id_ed25519.pub, or of"
echo "its /etc/ssh/ssh_host_ed25519_key.pub if the user has no key yet (the first switch makes one from it)."
echo "Set shared.fireproof.trusted = true there, then switch the other hosts, if its SSH key should log in across the fleet."
