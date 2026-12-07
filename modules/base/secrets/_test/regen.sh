#!/usr/bin/env -S bash -euo pipefail
# Rebuilds this directory's fixtures for the VM test in default.nix: two throwaway
# identities, committed on purpose (they guard nothing), and the files sealed to them.
# Run inside the dev shell (age) with openssl on PATH, then `just fmt` for manifest.json.

cd "$(dirname "$0")"
rm -rf identities hosts ./*.age manifest.json
mkdir -p identities hosts/vmtest

for half in system user; do
    age-keygen -pq -o "identities/$half.identity" 2>/dev/null
    age-keygen -y "identities/$half.identity" >"hosts/vmtest/$half.pub"
done

entries=()
seal() {
    local half=$1 name=$2 value=$3 recipient
    recipient=$(<"hosts/vmtest/$half.pub")
    printf '%s\n' "$value" | age -r "$recipient" -o "$name.age"
    # As pkgs/age-secrets writes it: the file's sha256, and the fingerprint of each reader.
    entries+=("\"$(sha256sum "$name.age" | cut -c1-64)\": {\"name\": \"$name\", \"readers\": {\"vmtest/$half\": \"$(printf '%s' "$recipient" | sha256sum | cut -c1-16)\"}}")
}

seal system password "$(openssl passwd -6 -salt fixture test)"
seal system owned owned-v1
seal system owned-rolled owned-v2
seal system linked linked-value
seal user plain user-plain
seal user token user-token

(
    IFS=,
    printf '{%s}\n' "${entries[*]}"
) >manifest.json
