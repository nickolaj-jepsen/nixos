#!/usr/bin/env -S bash -euo pipefail
# Build the recovery/installer ISO and boot it in QEMU/OVMF for testing.
# Usage: scripts/iso-vm.sh [--headless]

headless=0
for arg in "$@"; do
    case "$arg" in
        --headless) headless=1 ;;
        -h | --help)
            echo "Usage: scripts/iso-vm.sh [--headless]"
            exit 0
            ;;
        *)
            echo "Error: unknown argument '$arg'. Usage: scripts/iso-vm.sh [--headless]" >&2
            exit 1
            ;;
    esac
done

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

ovmf=$("${nixcmd[@]}" eval --inputs-from . --raw nixpkgs#OVMF.fd)

# shellcheck disable=SC2054 # QEMU key=value option strings use commas inside single array elements.
qemu_args=(
    -m 4096
    -smp 4
    -drive "if=pflash,format=raw,readonly=on,file=$ovmf"
    -cdrom "$iso"
    -boot d
    -netdev "user,id=net0,hostfwd=tcp:127.0.0.1:2222-:22"
    -device virtio-net-pci,netdev=net0
)

if [ -r /dev/kvm ] && [ -w /dev/kvm ]; then
    qemu_args+=(-enable-kvm -cpu host)
else
    echo "Note: /dev/kvm not accessible; falling back to TCG emulation."
fi

if [ "$headless" -eq 1 ]; then
    qemu_args+=(-nographic)
fi

echo "Booting $iso"
echo "SSH (once booted): ssh -p 2222 root@127.0.0.1"

exec "${nixcmd[@]}" shell --inputs-from . nixpkgs#qemu_kvm --command \
    qemu-system-x86_64 "${qemu_args[@]}"
