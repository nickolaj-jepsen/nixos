"""Cargo's build directory for a worktree: found before the folder goes, removed after it."""

from __future__ import annotations

import json
import os
import shutil
import subprocess
from typing import Optional

from .git import info, is_within

TAG = "CACHEDIR.TAG"
# Cargo names a build directory for a worktree it never built in: nothing to remove or to warn about.
NEVER_BUILT = "it does not exist"


def reported_build_directory(worktree: str) -> Optional[str]:
    """What `cargo metadata` says the build directory is, or None (with a warning when cargo failed)."""
    manifest = os.path.join(worktree, "Cargo.toml")
    if not os.path.isfile(manifest):
        return None
    try:
        # Cargo hashes the path a symlinked manifest points to, so it would report the build
        # directory of that other workspace as this worktree's.
        if os.path.realpath(manifest) != os.path.join(os.path.realpath(worktree), "Cargo.toml"):
            raise ValueError("its Cargo.toml is a symlink")
        # Cargo reads config files from the current directory upwards, not from the manifest: asking
        # from the worktree's parent keeps the repository's own `.cargo/config.toml` (untrusted) out
        # of the answer, while the user's configuration still applies.
        result = subprocess.run(
            ["cargo", "metadata", "--format-version", "1", "--no-deps", "--offline", "--manifest-path", manifest],
            cwd=os.path.dirname(os.path.normpath(worktree)),
            stdin=subprocess.DEVNULL, text=True, capture_output=True, check=False, timeout=120,
        )
        if result.returncode != 0:
            raise ValueError(f"cargo exited {result.returncode}")
        answer = json.loads(result.stdout)
        if not isinstance(answer, dict):
            raise ValueError("its answer is not a JSON object")
        reported = answer.get("build_directory")
        if not isinstance(reported, str) or not reported:
            raise ValueError("no build_directory in its answer")
        if "\0" in reported:
            raise ValueError("the build directory contains a NUL byte")
        # A manifest can name a workspace elsewhere, which changes the root the user's template hashes.
        root = answer.get("workspace_root")
        if not isinstance(root, str) or os.path.realpath(root) != os.path.realpath(worktree):
            raise ValueError(f"its workspace is {root!r}, not the worktree")
        return reported
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        info(f"warning: could not ask cargo for the build directory of '{worktree}': {error}")
        return None


def remove_build_directory(worktree: str, reported: Optional[str]) -> None:
    """Delete the reported directory, only when it is cargo's own and outside the worktree.

    The path comes from the repository's own cargo configuration, so it is untrusted: it is judged
    after resolving symlinks, and anything that is not an ordinary tagged directory stays.
    """
    if reported is None:
        return
    try:
        problem = _problem(worktree, reported)
        if problem == NEVER_BUILT:
            return
        if problem:
            info(f"warning: kept the build directory {reported}: {problem}")
            return
        shutil.rmtree(reported)
        info(f"removed the build directory {reported}")
    except (OSError, ValueError) as error:
        info(f"warning: could not remove the build directory {reported}: {error}")


def _problem(worktree: str, reported: str) -> Optional[str]:
    if "\0" in reported:
        return "it contains a NUL byte"
    if not os.path.isabs(reported):
        return "not an absolute path"
    if os.path.islink(reported):
        return "it is a symlink"
    real = os.path.realpath(reported)
    if real != os.path.normpath(reported):
        return f"it resolves to {real}"
    tree = os.path.realpath(worktree)
    home = os.path.realpath(os.path.expanduser("~"))
    if real == os.sep:
        return "it is the filesystem root"
    if is_within(tree, real) or is_within(home, real):
        return "it holds the worktree or the home directory"
    if is_within(real, tree):
        return "it is inside the worktree"
    if not os.path.lexists(real):
        return NEVER_BUILT
    if not os.path.isdir(real):
        return "it is not a directory"
    holder = real
    while True:
        if os.path.lexists(os.path.join(holder, ".git")):
            return f"it is, or is inside, a git checkout ({holder})"
        parent = os.path.dirname(holder)
        if parent == holder:
            break
        holder = parent
    tag = os.path.join(real, TAG)
    if os.path.islink(tag) or not os.path.isfile(tag):
        return f"it has no {TAG}"
    return None
