# Opens a link or a local path with its Windows default app.
if [ $# -ne 1 ]; then
    echo "usage: xdg-open <url|path>" >&2
    exit 2
fi

case "$1" in
    http://* | https://* | mailto:*) target=$1 ;;
    *)
        path=${1#file://}
        if [ "$path" != "$1" ]; then
            path=${path#localhost}
            # A file:// URL is percent-encoded; double the backslashes so only ours are read.
            path=${path//\\/\\\\}
            printf -v path '%b' "${path//%/\\x}"
        fi
        if [ ! -e "$path" ]; then
            echo "xdg-open: no such file, and not a web or mail link: $1" >&2
            exit 2
        fi
        target=$(/bin/wslpath -w "$(realpath -- "$path")")
        ;;
esac

# The target goes over in the environment, never on the command line: PowerShell would run a
# $(...) inside it, which is also why this is not nixpkgs' wsl-open.
cd /mnt/c
# shellcheck disable=SC2016 # PowerShell expands it
XDG_OPEN_TARGET=$target WSLENV="${WSLENV:+$WSLENV:}XDG_OPEN_TARGET" \
    exec /mnt/c/Windows/System32/WindowsPowerShell/v1.0/powershell.exe \
    -NoProfile -NonInteractive -Command 'Start-Process -FilePath $env:XDG_OPEN_TARGET'
