# age-secrets-install <install|chown> <table> <identity> <dir>
#
# install: decrypt every secret in the table into <dir>. One that fails is reported and
#          keeps the plaintext it had; the others are not held up by it.
# chown:   give the secrets their owners. A second pass, because the system half
#          decrypts before the users exist (hashedPasswordFile).
#
# Table lines (_lib.nix writes them): name|encrypted file|custom path or -|mode|owner or -|group or -

command=$1 table=$2 identity=$3 dir=$4
failed=0

log() { echo "age-secrets: $*" >&2; }

case $command in
install)
    mkdir -p "$dir"
    if [ "$(id -u)" = 0 ]; then
        # ramfs never swaps. A user's copy lives in its runtime dir instead, which is already a tmpfs.
        mountpoint -q "$dir" || mount -t ramfs none "$dir" -o nodev,nosuid
        chmod 0751 "$dir"
    else
        chmod 0700 "$dir"
    fi

    if [ ! -r "$identity" ]; then
        log "no identity at $identity: enrol this host with 'just host-enrol', then 'just secret-rekey'"
        exit 1
    fi

    while IFS='|' read -r name file path mode _ _; do
        # stdin is the table; age must not read from it.
        if (umask 0377 && age --decrypt -i "$identity" -o "$dir/.$name.tmp" "$file" </dev/null); then
            chmod "$mode" "$dir/.$name.tmp"
            mv -f "$dir/.$name.tmp" "$dir/$name"
        else
            log "could not decrypt $name"
            rm -f "$dir/.$name.tmp"
            failed=1
        fi
        if [ "$path" != - ]; then
            mkdir -p "$(dirname "$path")"
            ln -sfnT "$dir/$name" "$path"
        fi
    done <"$table"

    # A secret the configuration no longer declares goes.
    names=$(cut -d'|' -f1 "$table")
    for old in "$dir"/*; do
        grep -qxF -- "$(basename "$old")" <<<"$names" || rm -f "$old"
    done
    ;;
chown)
    while IFS='|' read -r name _ _ _ owner group; do
        [ -e "$dir/$name" ] || continue
        chown "$owner:$group" "$dir/$name" || failed=1
    done <"$table"
    ;;
*)
    log "unknown command $command"
    exit 2
    ;;
esac

exit "$failed"
