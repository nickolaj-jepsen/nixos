"""Install pinned plugins while Jellyfin is stopped. It needs writable manifests."""

import filecmp
import json
import re
import shutil
import sys
from pathlib import Path

root = Path("plugins")
root.mkdir(exist_ok=True)
state = root / ".nix-managed"
previous = set(state.read_text().splitlines()) if state.exists() else set()
managed = set()

for source in map(Path, sys.argv[1:]):
    pin = json.loads((source / "meta.json").read_bytes())
    folder = f"{pin['name']}_{pin['version']}"
    managed.add(folder)
    target = root / folder
    target.mkdir(exist_ok=True)

    # Keep dashboard images, and avoid rewriting unchanged assemblies on each boot.
    for file in source.rglob("*"):
        if file.is_file() and file.name != "meta.json":
            dest = target / file.relative_to(source)
            if not dest.is_file() or not filecmp.cmp(file, dest, shallow=False):
                dest.parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(file, dest)

    # Keep a dashboard-set Disabled status. Only Nix should update the binaries.
    manifest = target / "meta.json"
    meta = json.loads(manifest.read_bytes()) if manifest.exists() else {}
    if not meta or meta.get("autoUpdate") is not False:
        manifest.write_text(json.dumps({**pin, **meta, "autoUpdate": False}))

# Never remove configurations or manually installed plugins on a pin change.
for folder in previous - managed:
    if re.fullmatch(r"[^/]+_\d+(?:\.\d+){3}", folder) and (root / folder).is_dir():
        shutil.rmtree(root / folder)
state.write_text("".join(f"{name}\n" for name in sorted(managed)))
