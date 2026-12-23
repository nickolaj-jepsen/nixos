#!/usr/bin/env -S bash -euo pipefail
# Creates hosts/<host>/ (a card, not an install). Its keys are made where the host is:
# by `just deploy-remote` at install, or by `just secret enrol` on a machine that already runs.
# Usage: scripts/new-host.sh <host> <username> [nixos|darwin|home]

host=$1
user=$2
class=${3:-nixos}

if ! [[ "$host" =~ ^[a-zA-Z0-9._-]+$ ]]; then
    echo "Error: Invalid hostname '$host'." >&2
    exit 1
fi
if ! [[ "$user" =~ ^[a-z_][a-z0-9_-]*$ ]]; then
    echo "Error: Invalid username '$user'." >&2
    exit 1
fi
case "$class" in
    nixos | darwin | home) ;;
    *)
        echo "Error: Invalid class '$class' (expected nixos, darwin, or home)." >&2
        exit 1
        ;;
esac

cd "$(dirname "$0")/.."

if [ -d "hosts/$host" ]; then
    echo "Error: Host '$host' already exists."
    exit 1
fi

echo "Setting up folders"
mkdir -p "hosts/$host"

class_line=""
if [ "$class" != nixos ]; then
    class_line=$'  class = "'"$class"$'";\n\n'
fi

# Discovery is the presence of host.nix.
{
    cat <<EOF
# $host's host card: the feature toggles it enables + its facts. The
# presence of this file is what makes hosts/$host/ a discovered host.
# Every host file is a card: enable features via
# \`shared.fireproof.<feature>.enable = true\`, add settings for the host's
# class under its bucket, and host-specific home-manager tweaks under
# \`homeManager\`.
{
${class_line}  shared = {
    fireproof.username = "$user";
    # Enable features, e.g.:
    # fireproof.desktop.enable = true;
    # fireproof.dev.enable = true;
  };
}
EOF
} > "hosts/$host/host.nix"

release=$(nix --experimental-features 'nix-command flakes' eval --inputs-from . --raw nixpkgs#lib.trivial.release)
case "$class" in
    nixos)
        cat > "hosts/$host/state-version.nix" <<EOF
# Install-time release; never bump.
{
  nixos.system.stateVersion = "$release";
  homeManager.home.stateVersion = "$release";
}
EOF
        ;;
    darwin)
        cat > "hosts/$host/state-version.nix" <<EOF
# Install-time versions; never bump.
{
  darwin.system.stateVersion = 7;
  homeManager.home.stateVersion = "$release";
}
EOF
        ;;
    home)
        cat > "hosts/$host/state-version.nix" <<EOF
# Install-time release; never bump.
{
  homeManager.home.stateVersion = "$release";
}
EOF
        ;;
esac

# Untracked files are invisible to the flake.
git add -- "hosts/$host"

echo "Host '$host' created and staged; it is discovered automatically."
echo "Edit hosts/$host/host.nix to enable features via fireproof.*.enable — see modules/base/fireproof.nix."
echo "It builds once it has keys: 'just deploy-remote $host root@<ip>' to install it, or"
echo "'just secret enrol $host' on the machine itself followed by 'just secret rekey'; that route also"
echo "wants hosts/$host/keys/ssh.pub: a copy of the machine's ~/.ssh/id_ed25519.pub, or of"
echo "its /etc/ssh/ssh_host_ed25519_key.pub if the user has no key yet (the first switch makes one from it)."
echo "Set shared.fireproof.trusted = true there, then switch the other hosts, if its SSH key should log in across the fleet."
