#!/usr/bin/env -S bash -euo pipefail
# Creates hosts/<host>/ (a card, not an install). Its keys are made where the host is:
# by `just deploy-remote` at install, or by `just host-enrol` on a machine that already runs.
# Usage: scripts/new-host.sh <host> <username>

host=$1
user=$2

cd "$(dirname "$0")/.."

if [ -d "hosts/$host" ]; then
    echo "Error: Host '$host' already exists."
    exit 1
fi

temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT

echo "Setting up folders"
mkdir -p "hosts/$host"

# Discovery is the presence of host.nix.
cat > "$temp/host.nix" <<'EOF'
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
sed -e "s/@HOST@/$host/g" -e "s/@USER@/$user/g" "$temp/host.nix" > "hosts/$host/host.nix"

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
echo "'just host-enrol $host' on the machine itself followed by 'just secret-rekey'; that route also"
echo "wants the machine's ~/.ssh/id_ed25519.pub copied to secrets/hosts/$host/id_ed25519.pub."
echo "Set shared.fireproof.trusted = true there, then switch the other hosts, if its SSH key should log in across the fleet."
