#!/usr/bin/env python3
"""Bump the hand-pinned packages in pkgs/ to their newest upstream release.

Each package with an updater gets its latest version looked up and
pkgs/<name>/ rewritten in place, prefetching a new hash where the package pins
one.
One package failing to update never stops the others.

Usage: update_packages.py [--only NAME ...] [--json PATH]

--json writes `{name: {"status": "updated"|"unchanged"|"failed", "old", "new",
"error"}}` for every package that ran. Exits 0 even when an updater fails; the
caller reads the failures from the JSON.
"""

import argparse
import json
import re
import subprocess
import sys
import urllib.request
from datetime import UTC, datetime, timedelta
from pathlib import Path
from urllib.parse import quote

ROOT = Path(__file__).resolve().parents[2]
PKGS = ROOT / "pkgs"
# The npm-sourced bumps automerge, and a broken or hijacked release is usually pulled within days.
# Pi opts out below so its harness updates land without waiting.
NPM_COOLDOWN_CUTOFF = datetime.now(UTC) - timedelta(days=3)
# lib.fakeHash: no fixed-output derivation has it, so building against it always reports the real one.
FAKE_HASH = "sha256-" + "A" * 43 + "="


def fetch(url: str) -> bytes:
    req = urllib.request.Request(url, headers={"User-Agent": "nixos-update-packages"})
    with urllib.request.urlopen(req, timeout=120) as resp:
        return resp.read()


def prefetch(url: str) -> str:
    """SRI sha256 of `url`."""
    cmd = ["nix", "store", "prefetch-file", "--json", "--hash-type", "sha256", url]
    out = subprocess.run(cmd, check=True, capture_output=True, text=True).stdout
    return json.loads(out)["hash"]


def prefetch_unpacked(url: str, name: str) -> tuple[str, Path]:
    """SRI sha256 of the unpacked archive and its store path, so the tree can be read."""
    out = subprocess.run(
        ["nix", "store", "prefetch-file", "--json", "--unpack", "--name", name, url],
        check=True,
        capture_output=True,
        text=True,
    ).stdout
    data = json.loads(out)
    return data["hash"], Path(data["storePath"])


def prefetch_npm_deps(lockfile: Path) -> str:
    """npmDepsHash for `lockfile`, computed by the fetcher buildNpmPackage itself uses."""
    exe = subprocess.run(
        [
            "nix",
            "build",
            "--no-link",
            "--print-out-paths",
            "--inputs-from",
            str(ROOT),
            "nixpkgs#prefetch-npm-deps",
        ],
        check=True,
        capture_output=True,
        text=True,
    ).stdout.strip()
    return subprocess.run(
        [f"{exe}/bin/prefetch-npm-deps", str(lockfile)],
        check=True,
        capture_output=True,
        text=True,
    ).stdout.strip()


def fod_hash(attr: str) -> str:
    """The SRI hash fixed-output derivation `attr` should carry. It must be pinned to FAKE_HASH: nix
    names the real hash when the build fails on the mismatch."""
    proc = subprocess.run(["nix", "build", "--no-link", f"{ROOT}#{attr}"], capture_output=True, text=True, check=False)
    m = re.search(r"^\s*got:\s+(sha256-\S+)\s*$", proc.stderr, flags=re.MULTILINE)
    if not m:
        raise RuntimeError(f"building {attr} reported no hash mismatch:\n{proc.stderr[-2000:]}")
    return m.group(1)


def latest_tag(repo: str) -> str:
    """The highest `v<version>` tag of GitHub `repo`, read over git: no API rate limit."""
    out = subprocess.run(
        ["git", "ls-remote", "--tags", "--refs", f"https://github.com/{repo}.git", "v*"],
        check=True,
        capture_output=True,
        text=True,
        # Not in the checkout: CI's git config there sends the bot's token to github.com.
        cwd="/",
    ).stdout
    tags = re.findall(r"refs/tags/v(\d+(?:\.\d+)+)$", out, flags=re.MULTILINE)
    if not tags:
        raise RuntimeError(f"no version tags in {repo}")
    return max(tags, key=version_key)


def sri_from_hex(hex_digest: str) -> str:
    out = subprocess.run(
        ["nix", "hash", "convert", "--hash-algo", "sha256", "--to", "sri", hex_digest],
        check=True,
        capture_output=True,
        text=True,
    ).stdout
    return out.strip()


def replace_once(text: str, pattern: str, value: str) -> str:
    """Replace group 1 of the single match of `pattern` in `text` with `value`."""
    matches = list(re.finditer(pattern, text, flags=re.MULTILINE))
    if len(matches) != 1:
        raise RuntimeError(f"expected one match for {pattern!r}, found {len(matches)}")
    m = matches[0]
    return text[: m.start(1)] + value + text[m.end(1) :]


def read_field(text: str, pattern: str) -> str:
    m = re.search(pattern, text, flags=re.MULTILINE)
    if not m:
        raise RuntimeError(f"no match for {pattern!r}")
    return m.group(1)


def version_key(v: str) -> list:
    return [int(p) if p.isdigit() else p for p in re.split(r"[.\-+~]", v)]


def npm_cooled(name: str, current: str) -> str:
    """The highest stable release of `name` up to its `latest` tag that was published before
    NPM_COOLDOWN_CUTOFF, or `current` when that is newer."""
    doc = json.loads(fetch(f"https://registry.npmjs.org/{quote(name, safe='@')}"))
    ceiling = version_key(doc["dist-tags"]["latest"])
    ripe = [
        v
        for v in doc["versions"]
        if "-" not in v and version_key(v) <= ceiling and datetime.fromisoformat(doc["time"][v]) <= NPM_COOLDOWN_CUTOFF
    ]
    return max([current, *ripe], key=version_key)


def update_claude_code() -> tuple[str, str]:
    path = PKGS / "claude-code" / "manifest.zst.json"
    old = json.loads(path.read_text())["version"]
    new = fetch("https://downloads.claude.ai/claude-code-releases/latest").decode().strip()
    if new != old:
        manifest = json.loads(fetch(f"https://downloads.claude.ai/claude-code-releases/{new}/manifest.zst.json"))
        if manifest.get("version") != new:
            raise RuntimeError(f"manifest for {new} reports version {manifest.get('version')}")
        path.write_text(json.dumps(manifest, indent=2) + "\n")
    return old, new


def update_pi_coding_agent() -> tuple[str, str]:
    path = PKGS / "pi-coding-agent" / "release.json"
    pins = json.loads(path.read_text())
    old = pins["version"]
    new = json.loads(fetch("https://registry.npmjs.org/@earendil-works/pi-coding-agent/latest"))["version"]
    if new != old:
        src_hash, src = prefetch_unpacked(
            f"https://github.com/earendil-works/pi/archive/refs/tags/v{new}.tar.gz", f"pi-{new}-src"
        )
        path.write_text(
            json.dumps(
                {
                    "version": new,
                    "srcHash": src_hash,
                    "npmDepsHash": prefetch_npm_deps(src / "package-lock.json"),
                    # The generated model catalog is absent from the source tarball.
                    "modelDataHash": prefetch(f"https://registry.npmjs.org/@earendil-works/pi-ai/-/pi-ai-{new}.tgz"),
                },
                indent=2,
            )
            + "\n"
        )
    return old, new


def update_claude_desktop() -> tuple[str, str]:
    path = PKGS / "claude-desktop" / "package.nix"
    text = path.read_text()
    old = read_field(text, r'^\s*version = "([^"]+)";')
    index = fetch(
        "https://downloads.claude.ai/claude-desktop/apt/stable/dists/stable/main/binary-amd64/Packages"
    ).decode()
    packages = []
    for stanza in index.split("\n\n"):
        fields = dict(line.split(": ", 1) for line in stanza.splitlines() if ": " in line and line[0] != " ")
        if fields.get("Package") == "claude-desktop":
            packages.append(fields)
    if not packages:
        raise RuntimeError("no claude-desktop entries in the apt index")
    latest = max(packages, key=lambda f: version_key(f["Version"]))
    new = latest["Version"]
    if new == old:
        return old, new
    expected_file = f"pool/main/c/claude-desktop/claude-desktop_{new}_amd64.deb"
    if latest["Filename"] != expected_file:
        raise RuntimeError(f"index Filename {latest['Filename']} no longer matches the package's URL")
    text = replace_once(text, r'^\s*version = "([^"]+)";', new)
    text = replace_once(text, r'^\s*hash = "([^"]+)";', sri_from_hex(latest["SHA256"]))
    path.write_text(text)
    return old, new


def update_npm_tarball(name: str) -> tuple[str, str]:
    """For a package whose src is fetchurl of the npm tarball at `version`, pinned by npm's integrity."""
    path = PKGS / name / "package.nix"
    text = path.read_text()
    old = read_field(text, r'^\s*version = "([^"]+)";')
    latest = json.loads(fetch(f"https://registry.npmjs.org/{quote(name, safe='@')}/latest").decode())
    new = latest["version"]
    if new == old:
        return old, new
    text = replace_once(text, r'^\s*version = "([^"]+)";', new)
    text = replace_once(text, r'^\s*hash = "([^"]+)";', latest["dist"]["integrity"])
    path.write_text(text)
    return old, new


def update_npm_lock(name: str, *, legacy_peer_deps: bool = False) -> tuple[str, str]:
    """Bump every cooled pin in a package manifest and regenerate its npm lock."""
    path = PKGS / name / "package.json"
    before = path.read_text()
    lock_path = path.with_name("package-lock.json")
    before_lock = lock_path.read_text() if lock_path.exists() else None
    package = json.loads(before)
    deps = package["dependencies"]
    cooled = {name: npm_cooled(name, deps[name]) for name in deps}
    changed = {name: (deps[name], cooled[name]) for name in deps if deps[name] != cooled[name]}
    if not changed:
        return "", ""
    try:
        path.write_text(json.dumps({**package, "dependencies": cooled}, indent=2) + "\n")
        # importNpmLock hashes this lock at eval, so regenerating it is the whole
        # bump. The build's nodejs writes it, not the runner's; --before holds new
        # transitive deps to the same cooldown.
        proc = subprocess.run(
            [
                "nix",
                "shell",
                "--inputs-from",
                str(ROOT),
                "nixpkgs#nodejs",
                "--command",
                "npm",
                "install",
                "--package-lock-only",
                "--ignore-scripts",
                *(["--legacy-peer-deps"] if legacy_peer_deps else []),
                f"--before={NPM_COOLDOWN_CUTOFF.isoformat()}",
            ],
            cwd=path.parent,
            capture_output=True,
            text=True,
            check=False,
        )
        if proc.returncode != 0:
            raise RuntimeError(f"regenerating package-lock.json failed:\n{proc.stderr[-2000:]}")
    except BaseException:
        path.write_text(before)
        if before_lock is not None:
            lock_path.write_text(before_lock)
        else:
            lock_path.unlink(missing_ok=True)
        raise
    return (
        ", ".join(f"{n}@{old}" for n, (old, _) in changed.items()),
        ", ".join(f"{n}@{new}" for n, (_, new) in changed.items()),
    )


def update_herdr(name: str, repo: str) -> tuple[str, str]:
    """For an override of nixpkgs' Rust and Zig build that applies while release.json is ahead of nixpkgs."""
    path = PKGS / name / "release.json"
    before = path.read_text()
    new = latest_tag(repo)
    # The version in use: the pin's, or nixpkgs' once it has caught up. A release nixpkgs has needs no pin.
    used = subprocess.run(
        ["nix", "eval", "--raw", f"{ROOT}#{name}.version"], check=True, capture_output=True, text=True
    ).stdout
    if version_key(new) <= version_key(used):
        return used, used
    pins = {"version": new, "srcHash": FAKE_HASH, "cargoHash": FAKE_HASH, "zigDepsHash": FAKE_HASH}
    try:
        # src first: the vendored crates and the Zig packages are fetched from it.
        for key, attr in [("srcHash", "src"), ("cargoHash", "cargoDeps"), ("zigDepsHash", "zigDeps")]:
            path.write_text(json.dumps(pins, indent=2) + "\n")
            pins[key] = fod_hash(f"{name}.{attr}")
        path.write_text(json.dumps(pins, indent=2) + "\n")
    except BaseException:
        path.write_text(before)
        raise
    return used, new


# pkgs/<name> -> updater; update_bot.py holds one back by reverting that directory.
UPDATERS = {
    "claude-code": update_claude_code,
    "claude-desktop": update_claude_desktop,
    "pi-coding-agent": update_pi_coding_agent,
    "herdr-core": lambda: update_herdr("herdr-core", "herdrdev/herdr-core"),
    "herdr-desktop": lambda: update_herdr("herdr-desktop", "herdrdev/herdr-app"),
    "pele": lambda: update_npm_tarball("pele"),
    "pi-packages": lambda: update_npm_lock("pi-packages", legacy_peer_deps=True),
}


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--only", action="append", choices=sorted(UPDATERS))
    parser.add_argument("--json", type=Path)
    args = parser.parse_args()

    results = {}
    for name in args.only or UPDATERS:
        try:
            old, new = UPDATERS[name]()
            status = "updated" if old != new else "unchanged"
            results[name] = {"status": status, "old": old, "new": new}
            print(f"{name}: {old} -> {new}" if old != new else f"{name}: {old} (latest)")
        except Exception as e:  # noqa: BLE001 - one broken upstream must not stop the rest
            results[name] = {"status": "failed", "error": f"{type(e).__name__}: {e}"}
            print(f"{name}: FAILED: {e}", file=sys.stderr)

    if args.json:
        args.json.write_text(json.dumps(results, indent=2) + "\n")


if __name__ == "__main__":
    main()
