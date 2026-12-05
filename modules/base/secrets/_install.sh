# age-secrets-install <install|chown> <manifest> <identity> <dir>
#
# install: decrypt every secret in the manifest into a fresh generation under
#          <dir>.d and repoint <dir> at it. A secret that fails is reported and
#          skipped, so one bad file never takes the others down with it.
# chown:   apply owners; a second pass because the system half decrypts before
#          the users exist (hashedPasswordFile).
#
# Manifest lines: name|encrypted file|custom path or -|mode|owner or -|group or -

command=$1 manifest=$2 identity=$3 dir=$4
store=$dir.d
failed=0

log() { echo "age-secrets: $*" >&2; }

case $command in
install)
    current=0
    if [ -L "$dir" ]; then current=$(basename "$(readlink "$dir")"); fi
    case $current in '' | *[!0-9]*) current=0 ;; esac
    next=$((current + 1))

    mkdir -p "$store"
    if [ "$(id -u)" = 0 ]; then
        # ramfs never swaps. A user's copy lives in its runtime dir instead, which is already a tmpfs.
        # Linux only: the darwin system half declares no secrets (see default.nix).
        grep -q " $store ramfs " /proc/mounts || mount -t ramfs none "$store" -o nodev,nosuid,mode=0751
        dirmode=0751
    else
        dirmode=0700
    fi
    chmod "$dirmode" "$store"
    rm -rf "${store:?}/$next"
    mkdir "$store/$next"
    chmod "$dirmode" "$store/$next"

    readable=1
    if [ ! -r "$identity" ]; then
        log "no identity at $identity: enrol this host with 'just host-enrol', then 'just secret-rekey'"
        readable=0
        failed=1
    fi

    while IFS='|' read -r name file path mode _ _; do
        out=$store/$next/$name
        if [ "$readable" = 1 ]; then
            # stdin is the manifest; age must not read from it.
            if (umask 0377 && age --decrypt -i "$identity" -o "$out.tmp" "$file" </dev/null); then
                chmod "$mode" "$out.tmp"
                mv -f "$out.tmp" "$out"
            else
                log "could not decrypt $name"
                rm -f "$out.tmp"
                failed=1
            fi
        fi
        if [ "$path" != - ]; then
            mkdir -p "$(dirname "$path")"
            ln -sfnT "$dir/$name" "$path"
        fi
    done <"$manifest"

    ln -sfnT "$store/$next" "$dir"
    if [ "$current" -gt 0 ]; then rm -rf "${store:?}/$current"; fi
    ;;
chown)
    while IFS='|' read -r name _ _ _ owner group; do
        [ -e "$dir/$name" ] || continue
        chown "$owner:$group" "$dir/$name" || failed=1
    done <"$manifest"
    ;;
*)
    log "unknown command $command"
    exit 2
    ;;
esac

exit "$failed"
