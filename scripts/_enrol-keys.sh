# Shared helper for scripts/deploy-remote.sh and scripts/provision.sh.
# Prepares fresh age + SSH host keys on tmpfs (or validates a reused directory
# from the given env var), writes public halves to hosts/<host>/keys, stages
# them, and rekeys secrets.
# Usage: prepare_host_keys <host> <env_var_name> <prefix> <out_var>
prepare_host_keys() {
    local host=$1
    local env_var=$2
    local prefix=$3
    local out_var=$4
    local dir=${!env_var:-}

    if [ -n "$dir" ]; then
        for f in etc/age/system.identity etc/age/user.identity etc/ssh/ssh_host_ed25519_key etc/ssh/ssh_host_ed25519_key.pub; do
            [ -e "$dir/$f" ] || { echo "Error: $dir has no $f." >&2; exit 1; }
        done
        if ! cmp -s "$dir/etc/ssh/ssh_host_ed25519_key.pub" "hosts/$host/keys/ssh.pub"; then
            echo "Error: $dir isn't the keys hosts/$host/keys holds now." >&2
            exit 1
        fi
    else
        dir=$(mktemp -d -p "${XDG_RUNTIME_DIR:-/tmp}" "$prefix-$host.XXXXXX")
        # Until the rekey is done the keys are no use to a rerun.
        # shellcheck disable=SC2064
        trap "rm -rf '$dir'" EXIT

        # The age identities root and the user decrypt with, into $dir/etc/age.
        just secret enrol "$host" --into "$dir"

        # The sshd host key, which modules/system/ssh/default.nix also copies to the user as their login key.
        local user
        user=$(just eval fireproof.username "$host" | tr -d '"')
        install -d -m755 "$dir/etc/ssh"
        ssh-keygen -q -t ed25519 -N "" -C "$user@$host" -f "$dir/etc/ssh/ssh_host_ed25519_key"
        cp "$dir/etc/ssh/ssh_host_ed25519_key.pub" "hosts/$host/keys/ssh.pub"
        git add -- "hosts/$host/keys"

        # Encrypt the host's secrets to the identities it is about to receive.
        just secret rekey
    fi

    printf -v "$out_var" '%s' "$dir"
}
