#!/usr/bin/env -S bash -euo pipefail
# Build the recovery/installer ISO and flash it to a removable USB disk.
# Preserves a FAT32 partition labeled RESCUE if one exists on the target disk.
# Usage: scripts/flash-iso.sh [device]

device=${1:-}
cd "$(dirname "$0")/.."

nixcmd=(nix --experimental-features 'nix-command flakes')

echo "Building recovery ISO..."
if command -v nom >/dev/null 2>&1; then
    out=$({ "${nixcmd[@]}" build .#nixosConfigurations.bootstrap.config.system.build.isoImage --no-link --print-out-paths --log-format internal-json -v 2>&1 1>&3 | nom --json; } 3>&1)
else
    out=$("${nixcmd[@]}" build .#nixosConfigurations.bootstrap.config.system.build.isoImage --no-link --print-out-paths)
fi

shopt -s nullglob
isos=("$out"/iso/*.iso)
shopt -u nullglob
if [ "${#isos[@]}" -ne 1 ]; then
    echo "Error: expected exactly one ISO in $out/iso/, found ${#isos[@]}." >&2
    exit 1
fi
iso=${isos[0]}
iso_bytes=$(stat -c '%s' "$iso")
iso_size=$(du -h "$iso" | cut -f1)
echo "ISO: $iso ($iso_size)"

list_usb_disks() {
    local found=0
    while read -r path size tran rm model; do
        if [ "$rm" = "1" ] || [ "$tran" = "usb" ]; then
            found=1
            printf '  %s  %s  tran=%s  rm=%s  %s\n' "$path" "$size" "${tran:-?}" "$rm" "${model:-}"
            for link in /dev/disk/by-id/usb-*; do
                [ -e "$link" ] || continue
                [[ "$link" == *-part* ]] && continue
                if [ "$(readlink -f "$link")" = "$path" ]; then
                    printf '    by-id: %s\n' "$link"
                fi
            done
        fi
    done < <(lsblk -d -p -n -o PATH,SIZE,TRAN,RM,MODEL)
    if [ "$found" -eq 0 ]; then
        echo "  (none detected)"
    fi
}

if [ -z "$device" ]; then
    echo
    echo "Removable / USB whole disks:"
    list_usb_disks
    echo
    echo "Flash with: just flash-iso /dev/disk/by-id/<usb-disk>"
    exit 0
fi

if [ ! -e "$device" ]; then
    echo "Error: $device does not exist." >&2
    exit 1
fi

dev=$(readlink -f "$device")
if [ ! -b "$dev" ]; then
    echo "Error: $device ($dev) is not a block device." >&2
    exit 1
fi

dtype=$(lsblk -dn -o TYPE "$dev")
if [ "$dtype" != "disk" ]; then
    echo "Error: $dev is a '$dtype', not a whole disk. Pass the disk itself (not a partition)." >&2
    exit 1
fi

tran=$(lsblk -dn -o TRAN "$dev" | tr -d '[:space:]')
rm=$(lsblk -dn -o RM "$dev" | tr -d '[:space:]')
if [ "$rm" != "1" ] && [ "$tran" != "usb" ]; then
    echo "Error: refusing to flash $dev (tran=${tran:-?}, rm=${rm:-?}): not a removable or USB disk." >&2
    exit 1
fi

while IFS= read -r mp; do
    case "$mp" in
        / | /boot | /home | /nix)
            echo "Error: refusing to flash $dev: system mountpoint '$mp' is on it." >&2
            exit 1
            ;;
    esac
done < <(lsblk -nr -o MOUNTPOINTS "$dev")

dev_bytes=$(lsblk -bdn -o SIZE "$dev")
if [ "$iso_bytes" -gt "$dev_bytes" ]; then
    echo "Error: ISO ($iso_bytes bytes) does not fit on $dev ($dev_bytes bytes)." >&2
    exit 1
fi

rescue_backup=""
rescue_restored=0
tmp_mnt=""

cleanup() {
    if [ -n "$tmp_mnt" ]; then
        if mountpoint -q "$tmp_mnt" 2>/dev/null; then
            sudo umount "$tmp_mnt" || true
        fi
        rmdir "$tmp_mnt" 2>/dev/null || true
    fi
    if [ -n "$rescue_backup" ]; then
        if [ "$rescue_restored" -eq 1 ]; then
            rm -rf "$rescue_backup"
        else
            echo "RESCUE backup preserved at: $rescue_backup" >&2
        fi
    fi
}
trap cleanup EXIT

rescue_part=$(lsblk -nr -p -o PATH,LABEL "$dev" | awk '$2 == "RESCUE" { print $1; exit }')
rescue_start=""
if [ -n "$rescue_part" ]; then
    for tool in sfdisk mkfs.vfat; do
        if ! command -v "$tool" >/dev/null 2>&1; then
            echo "Error: $tool is required to preserve the RESCUE partition." >&2
            exit 1
        fi
    done

    iso_sectors=$(((iso_bytes + 511) / 512))
    rescue_start=$((((iso_sectors + 2047) / 2048) * 2048))
    dev_sectors=$((dev_bytes / 512))
    free_bytes=$(((dev_sectors - rescue_start) * 512))
    if [ "$free_bytes" -le 0 ]; then
        echo "Error: no free space left after ISO on $dev to recreate RESCUE." >&2
        exit 1
    fi

    existing_mnt=$(findmnt -rn -o TARGET -S "$rescue_part" || true)
    if [ -n "$existing_mnt" ]; then
        rescue_src=$existing_mnt
    else
        tmp_mnt=$(mktemp -d -p "${TMPDIR:-/tmp}" "rescue-mnt.XXXXXX")
        sudo mount -o ro "$rescue_part" "$tmp_mnt"
        rescue_src=$tmp_mnt
    fi

    rescue_backup=$(mktemp -d -p "${TMPDIR:-/tmp}" "rescue-backup.XXXXXX")
    echo "Backing up RESCUE partition ($rescue_part) to $rescue_backup..."
    cp -a "$rescue_src"/. "$rescue_backup"/

    if [ -n "$tmp_mnt" ]; then
        sudo umount "$tmp_mnt"
        rmdir "$tmp_mnt"
        tmp_mnt=""
    fi

    backup_bytes=$(du -sb "$rescue_backup" | cut -f1)
    min_free=$((backup_bytes + 16 * 1024 * 1024))
    if [ "$free_bytes" -lt "$min_free" ]; then
        echo "Error: RESCUE backup ($backup_bytes bytes) + 16 MiB headroom does not fit in free space ($free_bytes bytes) on $dev." >&2
        exit 1
    fi

    if [ -f "$rescue_backup/SHA256SUMS" ]; then
        echo "Verifying RESCUE backup checksums..."
        (cd "$rescue_backup" && sha256sum -c SHA256SUMS)
    fi
fi

echo
echo "Target device ($device -> $dev):"
lsblk -o NAME,SIZE,TYPE,FSTYPE,LABEL,MOUNTPOINTS,MODEL "$dev"
echo
echo "WARNING: ALL DATA ON $dev WILL BE DESTROYED."
if [ -n "$rescue_backup" ]; then
    echo "Note: RESCUE partition will be preserved and restored into the remaining free space."
fi
echo "ISO to write: $iso ($iso_size)"
base=$(basename "$dev")
read -r -p "Type '$base' to confirm: " confirm
if [ "$confirm" != "$base" ]; then
    echo "Aborted."
    exit 1
fi

while IFS= read -r part; do
    [ -n "$part" ] || continue
    if findmnt -rn -S "$part" >/dev/null 2>&1; then
        echo "Unmounting $part..."
        sudo umount "$part"
    fi
done < <(lsblk -nr -p -o PATH "$dev" | tail -n +2)

sudo dd if="$iso" of="$dev" bs=4M status=progress conv=fsync oflag=sync
sync
sudo blockdev --rereadpt "$dev" || true
sudo udevadm settle

if [ -n "$rescue_backup" ]; then
    echo "Recreating RESCUE partition starting at sector $rescue_start..."
    printf '%s,,c\n' "$rescue_start" | sudo sfdisk --force --append "$dev"
    sudo blockdev --rereadpt "$dev" || true
    sudo udevadm settle

    part3=$(lsblk -nr -p -o PATH,START "$dev" | awk -v s="$rescue_start" '$2 == s { print $1; exit }')
    if [ -z "$part3" ] || [ ! -b "$part3" ]; then
        echo "Error: could not locate newly created RESCUE partition starting at sector $rescue_start on $dev." >&2
        exit 1
    fi

    sudo mkfs.vfat -F32 -n RESCUE "$part3"
    tmp_mnt=$(mktemp -d -p "${TMPDIR:-/tmp}" "rescue-restore.XXXXXX")
    sudo mount -o "uid=$(id -u),gid=$(id -g)" "$part3" "$tmp_mnt"
    cp -a "$rescue_backup"/. "$tmp_mnt"/
    if [ -f "$tmp_mnt/SHA256SUMS" ]; then
        echo "Verifying restored RESCUE checksums..."
        (cd "$tmp_mnt" && sha256sum -c SHA256SUMS)
    fi
    sync
    sudo umount "$tmp_mnt"
    rmdir "$tmp_mnt"
    tmp_mnt=""
    rescue_restored=1
fi

echo
echo "Flashed $iso to $dev."
lsblk -o NAME,SIZE,TYPE,FSTYPE,LABEL "$dev"
