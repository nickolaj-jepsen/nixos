"""Write per-service use, dump ages and deploy state for node_exporter's textfile collector.

One long process instead of a timer: every run of a unit logs lines that are shipped to Loki.
"""

import json
import os
import re
import sys
import time
from collections import defaultdict
from collections.abc import Iterator
from glob import glob
from pathlib import Path

OUT = Path("/var/lib/node-exporter-textfile")
CGROUP = Path("/sys/fs/cgroup")
CONTAINERS = Path("/var/lib/docker/containers")
CURRENT = Path("/run/current-system")
BOOTED = Path("/run/booted-system")

INTERVAL = 60
# Below both, a unit explains nothing. The cap bounds the series count whatever happens.
MIN_CPU_SECONDS = 60
MIN_MEMORY_BYTES = 50 * 1024**2
MAX_SERVICES = 60

SCOPE = re.compile(r"docker-([0-9a-f]{64})\.scope")


def fields(path: Path) -> dict[str, int]:
    return {k: int(v) for k, v in (line.split() for line in path.read_text().splitlines())}


def disks() -> dict[str, str]:
    """Kernel device numbers of the disks behind / and the media pool, as io.stat names them.

    io.stat repeats a write to the mirror for md, each member and zram, so only these count.
    """
    found = {}
    for line in Path("/proc/self/mountinfo").read_text().splitlines():
        before, _, after = line.partition(" - ")
        mount, source = before.split()[4], after.split()[1]
        role = "system" if mount == "/" else "media" if mount.startswith("/mnt/data-disk/") else None
        if role is None or not source.startswith("/dev/"):
            continue
        rdev = os.stat(source).st_rdev
        block = Path(f"/sys/dev/block/{os.major(rdev)}:{os.minor(rdev)}").resolve()
        if (block / "partition").exists():
            block = block.parent
        found[(block / "dev").read_text().strip()] = role
    return found


def container(scope_id: str) -> str:
    try:
        return json.loads((CONTAINERS / scope_id / "config.v2.json").read_text())["Name"].lstrip("/")
    except OSError, ValueError, KeyError:
        return "container"


def services() -> Iterator[tuple[str, Path]]:
    yield "logins", CGROUP / "user.slice"
    # nix.slice is there once something was built since boot.
    pending = [s for s in (CGROUP / "system.slice", CGROUP / "nix.slice") if s.is_dir()]
    while pending:
        for child in pending.pop().iterdir():
            if child.suffix == ".slice":
                pending.append(child)
            elif match := SCOPE.fullmatch(child.name):
                yield container(match[1]), child
            # mergerfs reads and writes the pool for every app, so its mount holds that disk traffic.
            elif child.name == "mnt-data.mount":
                yield "media-pool", child
            # docker-<name>.service is only the CLI; the container has the scope above.
            elif child.suffix == ".service" and not child.name.startswith("docker-"):
                yield child.stem.replace("\\x2d", "-"), child


def measure(path: Path, roles: dict[str, str]) -> dict[str, float]:
    memory = fields(path / "memory.stat")
    result: dict[str, float] = defaultdict(float)
    result["cpu_seconds_total"] = fields(path / "cpu.stat")["usage_usec"] / 1e6
    # Without what the kernel gives back: the file cache (which counts shared memory too) and its
    # lists of files, which are gigabytes after a walk over the disk.
    current = int((path / "memory.current").read_text())
    result["memory_bytes"] = max(0, current - memory["file"] + memory["shmem"] - memory["slab_reclaimable"])
    result["swap_bytes"] = int((path / "memory.swap.current").read_text())
    for line in (path / "io.stat").read_text().splitlines():
        device, *pairs = line.split()
        if role := roles.get(device):
            io = dict(pair.split("=") for pair in pairs)
            result[f"disk_read_bytes_total,{role}"] += int(io["rbytes"])
            result[f"disk_written_bytes_total,{role}"] += int(io["wbytes"])
    return result


def service_lines() -> Iterator[str]:
    roles = disks()
    found: dict[str, dict[str, float]] = {}
    for name, path in services():
        try:
            values = measure(path, roles)
        except OSError, KeyError, ValueError:
            continue  # Stopped while we read it.
        held = values["memory_bytes"] + values["swap_bytes"]
        if name == "media-pool" or values["cpu_seconds_total"] >= MIN_CPU_SECONDS or held >= MIN_MEMORY_BYTES:
            found[name] = values
    largest = sorted(found, key=lambda n: found[n]["cpu_seconds_total"], reverse=True)[:MAX_SERVICES]
    for name in sorted(largest):
        for key, value in found[name].items():
            metric, _, disk = key.partition(",")
            labels = f'service="{name}"' + (f',disk="{disk}"' if disk else "")
            if value or not disk:
                yield f"homelab_service_{metric}{{{labels}}} {value:.15g}"


def state_lines(dumps: dict[str, str]) -> Iterator[str]:
    for app, pattern in dumps.items():
        # An empty file is a dump that failed, and counts as never.
        times = [int(s.st_mtime) if s.st_size else 0 for s in map(os.stat, glob(pattern))]
        if times:
            yield f'homelab_dump_timestamp_seconds{{app="{app}"}} {max(times)}'
    try:
        revision = (CURRENT / "etc/homelab-revision").read_text().strip()
    except OSError:
        revision = "unknown"
    activated = int(CURRENT.lstat().st_mtime)
    yield f'homelab_nixos_activated_timestamp_seconds{{revision="{revision}"}} {activated}'
    pending = any(
        (BOOTED / part).resolve() != (CURRENT / part).resolve() for part in ("kernel", "kernel-modules", "initrd")
    )
    yield f"homelab_nixos_reboot_pending {int(pending)}"


def write(name: str, lines: Iterator[str]) -> None:
    text = "\n".join(lines) + "\n"
    temporary = OUT / f"{name}.prom.tmp"
    temporary.write_text(text)
    temporary.rename(OUT / f"{name}.prom")


def main() -> None:
    dumps = json.loads(Path(sys.argv[1]).read_text())
    while True:
        write("services", service_lines())
        write("host-state", state_lines(dumps))
        if "--once" in sys.argv:
            return
        time.sleep(INTERVAL - time.time() % INTERVAL)


if __name__ == "__main__":
    main()
