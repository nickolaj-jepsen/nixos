#!/usr/bin/env python3
"""Report newer releases of what the homelab pins by hand: container images and Jellyfin plugins.

Prints a Markdown table of what is behind, or nothing. Never edits a pin: these releases
carry database migrations, so each upgrade is done by hand after a backup.

Usage: homelab_updates.py [--jellyfin VERSION]
"""

import argparse
import json
import re
import sys
import urllib.request
from collections.abc import Callable, Iterator
from pathlib import Path
from typing import Any

HOMELAB = Path(__file__).resolve().parents[2] / "modules" / "homelab"
IMAGE = re.compile(r'\bimage = "(?P<repo>[a-z0-9._-]+/[a-z0-9._-]+):(?P<tag>[^"@]+)(?:@sha256:[0-9a-f]+)?"')
PLUGIN = re.compile(
    r'name = "(?P<name>[^"]+)";\s+guid = "(?P<guid>[^"]+)";.*?version = "(?P<version>[\d.]+)";', re.DOTALL
)


def fetch(url: str) -> Any:
    req = urllib.request.Request(url, headers={"User-Agent": "nixos-homelab-updates"})
    with urllib.request.urlopen(req, timeout=60) as resp:
        return json.load(resp)


def numbers(version: str) -> tuple[int, ...]:
    return tuple(int(n) for n in re.findall(r"\d+", version))


def newest_tag(current: str, tags: list[str]) -> str:
    """The highest of `tags` written like `current`: the same text around as many numbers."""
    shape = re.compile(r"\d+".join(re.escape(part) for part in re.split(r"\d+", current)))
    return max([current, *(t for t in tags if shape.fullmatch(t))], key=numbers)


def newest_plugin(current: str, versions: list[dict], server: str) -> str:
    """The highest plugin version that the running Jellyfin can load."""
    abi = (*numbers(server), 0, 0, 0, 0)[:4]
    return max([current, *(v["version"] for v in versions if numbers(v["targetAbi"]) <= abi)], key=numbers)


def images() -> Iterator[tuple[str, str, Callable[[], str], str]]:
    for path in sorted(HOMELAB.rglob("*.nix")):
        for pin in IMAGE.finditer(path.read_text()):
            repo, tag = pin["repo"], pin["tag"]
            url = f"https://hub.docker.com/v2/repositories/{repo}/tags?page_size=100&ordering=last_updated"
            yield (
                repo,
                tag,
                lambda url=url, tag=tag: newest_tag(tag, [t["name"] for t in fetch(url)["results"]]),
                f"https://hub.docker.com/r/{repo}/tags",
            )


def plugins(server: str) -> Iterator[tuple[str, str, Callable[[], str], str]]:
    text = (HOMELAB / "jellyfin" / "_plugins.nix").read_text()
    # The manifests are listed in the comment at the top of the file.
    manifests = re.findall(r"^# (https://\S+manifest\.json)$", text, flags=re.MULTILINE)
    catalog = {p["guid"].lower(): p["versions"] for url in manifests for p in fetch(url)}
    for pin in PLUGIN.finditer(text):
        guid, version = pin["guid"].lower(), pin["version"]
        yield (
            f"Jellyfin: {pin['name']}",
            version,
            lambda guid=guid, version=version: newest_plugin(version, catalog[guid], server),
            manifests[0],
        )


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--jellyfin", metavar="VERSION", help="the homelab's Jellyfin; without it plugins are skipped")
    args = parser.parse_args()

    rows, failed, seen = [], False, 0
    pins = [*images(), *(plugins(args.jellyfin) if args.jellyfin else [])]
    for name, current, latest, link in pins:
        seen += 1
        try:
            new = latest()
        except Exception as e:  # noqa: BLE001 - one registry failing must not hide the others
            print(f"{name}: FAILED: {type(e).__name__}: {e}", file=sys.stderr)
            failed = True
            continue
        print(f"{name}: {current}" + (f" -> {new}" if new != current else " (latest)"), file=sys.stderr)
        if new != current:
            rows.append(f"| [{name}]({link}) | {current} | {new} |")
    if rows:
        print("| pin | pinned | newest |\n| --- | --- | --- |")
        print("\n".join(rows))
    # A pattern that stopped matching must not read as "all up to date".
    if failed or not seen:
        sys.exit(1)


if __name__ == "__main__":
    main()
