"""`just drift`: how this machine differs from what the repo declares. Read-only.

Usage: drift MANIFEST, a JSON file with `fireproof.drift.manifest` (modules/base/drift.nix).
Exits 1 only when a check could not run; a difference is a finding, not a failure.
"""

import fnmatch
import json
import math
import os
import plistlib
import re
import shlex
import subprocess
import sys
from collections.abc import Callable
from pathlib import Path
from typing import Any
from urllib.parse import unquote
from xml.parsers.expat import ExpatError

HOME = Path.home()


class CheckError(Exception):
    """A check that could not run; the message says why."""


def run(*command: str, timeout: int = 30) -> str:
    try:
        done = subprocess.run(command, capture_output=True, text=True, timeout=timeout, check=False)
    except FileNotFoundError:
        raise CheckError(f"{command[0]} is not installed") from None
    except subprocess.TimeoutExpired:
        raise CheckError(f"{command[0]} did not answer within {timeout} s") from None
    if done.returncode != 0:
        reason = done.stderr.strip().splitlines() or [f"exit {done.returncode}"]
        raise CheckError(f"{command[0]}: {reason[-1]}")
    return done.stdout


def ignored(name: str, patterns: list[str]) -> bool:
    return any(fnmatch.fnmatchcase(name, pattern) for pattern in patterns)


# The running system


def check_system(manifest: dict[str, Any]) -> list[str]:
    """The paths differ for any change that reaches the build, committed or not."""
    if manifest["class"] == "home":
        current = HOME / ".local/state/home-manager/gcroots/current-home"
    else:
        current = Path("/run/current-system")
    if not current.exists():
        raise CheckError(f"{current} does not exist")
    if str(current.resolve()) == manifest["system"]:
        return []
    return [
        "the running system is not what this checkout builds; `just diff` shows the changes, `just switch` applies them"
    ]


def check_reboot(booted: Path = Path("/run/booted-system"), current: Path = Path("/run/current-system")) -> list[str]:
    changed = []
    for part in ("kernel", "kernel-modules"):
        before, after = booted / part, current / part
        # WSL and containers boot no kernel of their own.
        if before.exists() and after.exists() and before.resolve() != after.resolve():
            changed.append(part)
    return [f"reboot to load the new {' and '.join(changed)}"] if changed else []


# App configs


def check_configs() -> list[str]:
    """`config-reset diff` knows what it wrote last and which files a switch rewrites."""
    return summarize_diffs(run("config-reset", "diff"))


def summarize_diffs(diffs: str) -> list[str]:
    found: list[str] = []
    name, added, removed = "", 0, 0

    def flush() -> None:
        if name:
            found.append(f"{name}: +{added} -{removed} lines, see `config-reset diff {name}`")

    for line in diffs.splitlines():
        if start := re.fullmatch(r"--- (\S+) \(nix\)", line):
            flush()
            name, added, removed = start[1], 0, 0
        elif binary := re.fullmatch(r"Binary files (\S+) \(nix\) and .* differ", line):
            flush()
            name = ""
            found.append(f"{binary[1]}: no longer text, the next switch replaces it")
        elif re.fullmatch(r"\+\+\+ \S+ \(live\)", line):
            continue
        elif line.startswith("+"):
            added += 1
        elif line.startswith("-"):
            removed += 1
    flush()
    return found


# Packages installed by hand

# What Nix's own installer and standalone home-manager put in a profile.
OWN_PACKAGES = ["nix", "determinate-nix-*", "nix-[0-9]*", "nss-cacert*", "home-manager-path"]


def check_packages() -> list[str]:
    profiles = [
        HOME / ".nix-profile",
        HOME / ".local/state/nix/profiles/profile",
        Path("/nix/var/nix/profiles/default"),
    ]
    found: list[str] = []
    seen: set[Path] = set()
    for profile in profiles:
        if not profile.exists() or profile.resolve() in seen:
            continue
        seen.add(profile.resolve())
        for name in profile_packages(profile):
            if not ignored(name, OWN_PACKAGES):
                found.append(f"{name} in {profile}")
    return found


def profile_packages(profile: Path) -> list[str]:
    manifest = profile / "manifest.json"
    if not manifest.exists():
        # Written by nix-env, which only reads its own profiles.
        return run("nix-env", "--profile", str(profile), "--query").split()
    elements = json.loads(manifest.read_text())["elements"]
    # A list before manifest version 3, by name since.
    if isinstance(elements, dict):
        return list(elements)
    return [element.get("attrPath") or ", ".join(element["storePaths"]) for element in elements]


# macOS settings


def declared_settings(script: str) -> list[tuple[str, str, Any]]:
    """(domain, key, value) of each `defaults write` nix-darwin runs on activation."""
    settings = []
    words = shlex.split(script, comments=True)
    for i in range(len(words) - 4):
        if words[i : i + 2] == ["defaults", "write"]:
            domain, key, value = words[i + 2 : i + 5]
            settings.append((domain, key, plistlib.loads(value.encode())))
    return settings


def matches(declared: Any, live: Any) -> bool:
    """Whether live is what was declared, allowing what macOS adds to it."""
    if isinstance(declared, dict):
        return isinstance(live, dict) and all(
            key in live and matches(value, live[key]) for key, value in declared.items() if key != "_CFURLStringType"
        )
    if isinstance(declared, list):
        return isinstance(live, list) and len(declared) == len(live) and all(map(matches, declared, live))
    if isinstance(declared, (bool, int, float)) and isinstance(live, (bool, int, float)):
        return math.isclose(declared, live, rel_tol=1e-6, abs_tol=1e-9)
    if isinstance(declared, str) and isinstance(live, str):
        return declared == live or file_path(declared) == file_path(live)
    return declared == live


def file_path(value: str) -> str:
    """The Dock rewrites the paths it is given as file:// URLs."""
    if value.startswith("file://"):
        value = unquote(value.removeprefix("file://"))
    return value.rstrip("/") if value.startswith("/") else value


def show(value: Any) -> str:
    if isinstance(value, list) and all(isinstance(tile, dict) for tile in value):
        return "[" + ", ".join(map(tile_name, value)) + "]"
    return json.dumps(value, default=str, ensure_ascii=False)


def tile_name(tile: dict[str, Any]) -> str:
    url = tile.get("tile-data", {}).get("file-data", {}).get("_CFURLString")
    return Path(file_path(url)).stem if url else "gap"


def read_domain(domain: str) -> dict[str, Any]:
    name = {"-g": "NSGlobalDomain"}.get(domain, os.path.expanduser(domain))
    return plistlib.loads(run("defaults", "export", name, "-").encode())


def check_settings(script: str, read: Callable[[str], dict[str, Any]] = read_domain) -> list[str]:
    found = []
    live: dict[str, dict[str, Any]] = {}
    for domain, key, value in declared_settings(script):
        if domain not in live:
            live[domain] = read(domain)
        name = f"{'global' if domain == '-g' else domain} {key}"
        if key not in live[domain]:
            found.append(f"{name}: {show(value)} in Nix, not set here")
        elif not matches(value, live[domain][key]):
            found.append(f"{name}: {show(value)} in Nix, {show(live[domain][key])} here")
    return found


# macOS login items

LOGIN_ITEMS = """
set found to {}
tell application "System Events"
  repeat with entry in login items
    set end of found to name of entry
  end repeat
end tell
set text item delimiters to linefeed
return found as text
"""
# What nix-darwin and home-manager name their jobs.
OWN_JOBS = ["org.nixos.*", "org.nix-community.home.*"]


def check_login_items(declared: list[str], skip: list[str]) -> list[str]:
    """Helpers that apps keep inside their own bundle are in neither list."""
    found = [
        f"{name} opens at login"
        for name in dict.fromkeys(run("osascript", "-e", LOGIN_ITEMS).splitlines())
        if name and name not in declared and not ignored(name, skip)
    ]
    jobs = [
        plist
        for folder in (HOME / "Library/LaunchAgents", Path("/Library/LaunchAgents"))
        for plist in sorted(folder.glob("*.plist"))
    ]
    found += [f"{job} runs at login" for job in jobs if not ignored(job.stem, OWN_JOBS + skip)]
    ours = {job.stem for job in jobs if ignored(job.stem, OWN_JOBS)}
    return found + disabled_jobs(run("launchctl", "print-disabled", f"gui/{os.getuid()}"), ours)


def disabled_jobs(listing: str, ours: set[str]) -> list[str]:
    """launchd also remembers jobs that are gone."""
    jobs = re.findall(r'"([^"]+)" => (?:disabled|true)', listing)
    return [f"{job} is declared but switched off in System Settings" for job in jobs if job in ours]


# macOS apps


def check_apps(casks: list[str], skip: list[str], folder: Path = Path("/Applications")) -> list[str]:
    names, bundles, packages = cask_contents(casks)
    found = []
    # A symlink is a system app: Safari lives on a sealed volume.
    apps = [app for app in folder.glob("[!.]*.app") if not app.is_symlink()]
    for app in sorted(apps, key=lambda app: app.name.lower()):
        if app.name in names or bundle_id(app) in bundles or ignored(app.stem, skip):
            continue
        if any(re.fullmatch(pattern, owner) for owner in installers(app) for pattern in packages):
            continue
        store = " (App Store)" if (app / "Contents/_MASReceipt").exists() else ""
        found.append(f"{app.stem}{store}")
    return found


def cask_contents(casks: list[str]) -> tuple[set[str], set[str], list[str]]:
    """What tells the casks' apps: file names, and for those with an installer the bundle ids it
    quits and patterns for its package ids. An app that updates itself can lose the latter."""
    names: set[str] = set()
    bundles: set[str] = set()
    packages: list[str] = []
    if not casks:
        return names, bundles, packages
    # Reading a cask must not first update Homebrew.
    info = json.loads(run("env", "HOMEBREW_NO_AUTO_UPDATE=1", "brew", "info", "--json=v2", "--cask", *casks))
    for artifact in (artifact for cask in info["casks"] for artifact in cask["artifacts"]):
        names.update(Path(app).name for app in artifact.get("app", []) if isinstance(app, str))
        if target := artifact.get("target"):
            names.add(Path(target).name)
        for step in artifact.get("uninstall", []):
            bundles.update(as_list(step.get("quit")))
            packages += as_list(step.get("pkgutil"))
    return names, bundles, packages


def as_list(value: str | list[str] | None) -> list[str]:
    return [value] if isinstance(value, str) else value or []


def bundle_id(app: Path) -> str | None:
    try:
        return plistlib.loads((app / "Contents/Info.plist").read_bytes()).get("CFBundleIdentifier")
    except OSError, plistlib.InvalidFileException, ExpatError:
        return None


def installers(app: Path) -> list[str]:
    return re.findall(r"^pkgid: (.+)$", run("pkgutil", "--file-info", str(app)), re.MULTILINE)


def checks_for(manifest: dict[str, Any]) -> list[tuple[str, Callable[[], list[str]]]]:
    checks: list[tuple[str, Callable[[], list[str]]]] = [
        ("Running system", lambda: check_system(manifest)),
        ("App configs changed since the last switch", check_configs),
        ("Packages installed by hand", check_packages),
    ]
    if manifest["class"] == "nixos":
        checks.append(("Kernel", check_reboot))
    if manifest["class"] == "darwin":
        skip = manifest["ignore"]
        checks += [
            ("macOS settings", lambda: check_settings(manifest["settings"])),
            ("Login items not in Nix", lambda: check_login_items(manifest["autostart"], skip["loginItems"])),
            ("Apps not in Nix", lambda: check_apps(manifest["casks"], skip["apps"])),
        ]
    return checks


def main() -> int:
    if len(sys.argv) != 2:
        print(__doc__, file=sys.stderr)
        return 2
    manifest = json.loads(Path(sys.argv[1]).read_text())
    failed = False
    for title, check in checks_for(manifest):
        try:
            found = check()
        except CheckError as error:
            failed = True
            print(f"? {title}: could not check, {error}")
            continue
        print(f"{'✗' if found else '✓'} {title}" + (f" ({len(found)})" if found else ""))
        for line in found:
            print(f"    {line}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
