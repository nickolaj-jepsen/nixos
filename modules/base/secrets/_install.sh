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

# Both are called as `if ! …`, where errexit is off: every step is chained by hand,
# so that one secret's failure is that secret's alone.
decrypt() {
    local name=$1 file=$2 mode=$3 tmp="$dir/.$1.tmp"
    # stdin is the table; age must not read from it.
    if (umask 0377 && age --decrypt -i "$identity" -o "$tmp" "$file" </dev/null) &&
        chmod "$mode" "$tmp" &&
        mv -f "$tmp" "$dir/$name"; then
        return 0
    fi
    rm -f "$tmp"
    return 1
}

link() {
    mkdir -p "$(dirname "$2")" && ln -sfnT "$1" "$2"
}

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
        log "no identity at $identity: enrol this host with 'just secret enrol', then 'just secret rekey'"
        exit 1
    fi

    while IFS='|' read -r name file path mode _ _; do
        if ! decrypt "$name" "$file" "$mode"; then
            log "could not decrypt $name"
            failed=1
        fi
        if [ "$path" != - ] && ! link "$dir/$name" "$path"; then
            log "could not link $path to $name"
            failed=1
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
