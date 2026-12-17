"""Cargo's build directory for a worktree: seeded when it is made, found before it goes, removed after."""

from __future__ import annotations

import json
import os
import re
import shutil
import subprocess
import tempfile

from .git import info, is_within

TAG = "CACHEDIR.TAG"
# Cargo names a build directory for a worktree it never built in: nothing to remove or to warn about.
NEVER_BUILT = "it does not exist"


def reported_build_directory(worktree: str) -> str | None:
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
            stdin=subprocess.DEVNULL,
            text=True,
            capture_output=True,
            check=False,
            timeout=120,
        )
        if result.returncode != 0:
            raise ValueError(f"cargo exited {result.returncode}")
        answer = json.loads(result.stdout)
        if not isinstance(answer, dict):
            raise ValueError("its answer is not a JSON object")  # noqa: TRY004 the caller reports ValueErrors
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


def remove_build_directory(worktree: str, reported: str | None, primary: str) -> None:
    """Delete the reported directory, only when it is cargo's own and outside the worktree.

    A directory the primary checkout reports too is shared (a global `CARGO_TARGET_DIR`, a
    template without the workspace hash) and stays.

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
        shared = reported_build_directory(primary)
        if shared is None:
            info(f"warning: kept the build directory {reported}: could not tell whether it is shared")
            return
        if os.path.realpath(shared) == os.path.realpath(reported):
            info(f"warning: kept the build directory {reported}: the primary checkout uses it too")
            return
        shutil.rmtree(reported)
        info(f"removed the build directory {reported}")
    except (OSError, ValueError) as error:
        info(f"warning: could not remove the build directory {reported}: {error}")


def _problem(worktree: str, reported: str) -> str | None:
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
    checkout = _git_checkout_holding(real)
    if checkout:
        return f"it is, or is inside, a git checkout ({checkout})"
    tag = os.path.join(real, TAG)
    if os.path.islink(tag) or not os.path.isfile(tag):
        return f"it has no {TAG}"
    return None


def _git_checkout_holding(path: str) -> str | None:
    """The nearest folder at or above `path` that has a `.git`, if any."""
    holder = path
    while True:
        if os.path.lexists(os.path.join(holder, ".git")):
            return holder
        parent = os.path.dirname(holder)
        if parent == holder:
            return None
        holder = parent


def seed_build_directory(primary: str, worktree: str) -> None:
    """Start a new worktree's build directory as a copy of the primary checkout's.

    Cargo then finds the dependencies already compiled, and only rebuilds what the worktree
    changes. The copy is a reflink (copy-on-write), never a full copy: a filesystem without
    reflinks leaves the worktree unseeded. Both
    paths are judged as `remove_build_directory` judges one; anything unexpected warns and
    leaves the worktree without a seed.
    """
    if not os.path.isfile(os.path.join(worktree, "Cargo.toml")):
        return
    source = reported_build_directory(primary)
    if source is None:
        return
    # A build directory inside the checkout (`target/`) is not shared with a worktree: nothing to seed.
    if is_within(os.path.realpath(source), os.path.realpath(primary)):
        return
    try:
        problem = _problem(primary, source)
        if problem == NEVER_BUILT:
            return
        if problem:
            info(f"warning: did not seed the build directory from {source}: {problem}")
            return
        target = reported_build_directory(worktree)
        if target is None:
            return
        problem = _seed_problem(worktree, source, target)
        if problem:
            info(f"warning: did not seed the build directory {target}: {problem}")
            return
        _copy(source, target)
        info(f"seeded the build directory {target} from {source}")
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        info(f"warning: could not seed the build directory from {source}: {error}")


def _seed_problem(worktree: str, source: str, target: str) -> str | None:
    if os.path.realpath(source) == os.path.realpath(target):
        return "the primary checkout uses it too"
    if os.path.lexists(target):
        return "it exists already"
    # A path that does not exist yet passes every check up to that point and reports it as never built.
    problem = _problem(worktree, target)
    if problem != NEVER_BUILT:
        return problem or "it exists already"
    real_source = os.path.realpath(source)
    if is_within(target, real_source) or is_within(real_source, target):
        return f"it overlaps the primary checkout's build directory {source}"
    if is_within(os.path.realpath(worktree), real_source):
        return f"the primary checkout's build directory {source} holds the worktree"
    checkout = _git_checkout_holding(os.path.dirname(target))
    if checkout:
        return f"it would be inside a git checkout ({checkout})"
    return None


def _copy(source: str, target: str) -> None:
    """Copy `source` to a fresh folder beside `target`, then move it into place.

    A copy that fails halfway leaves nothing behind, and a folder that appears at `target`
    meanwhile is never written into.
    """
    parent = os.path.dirname(target)
    os.makedirs(parent, exist_ok=True)
    _remove_stale_staging(parent, os.path.basename(target))
    staging = tempfile.mkdtemp(prefix=f".{os.path.basename(target)}.wt-seed-", dir=parent)
    copy = os.path.join(staging, "build")
    try:
        result = subprocess.run(
            ["cp", "-a", "--reflink=always", "--", source, copy],
            stdin=subprocess.DEVNULL,
            text=True,
            capture_output=True,
            check=False,
        )
        if result.returncode != 0:
            reason = (result.stderr.strip().splitlines() or [""])[0]
            raise ValueError(f"cp exited {result.returncode} (the filesystem must support reflinks): {reason}")
        if os.path.lexists(target):
            raise ValueError(f"{target} appeared during the copy")
        os.rename(copy, target)
    except KeyboardInterrupt:
        shutil.rmtree(staging, ignore_errors=True)
        info(f"warning: not seeded: the copy to {target} was interrupted")
        raise
    finally:
        shutil.rmtree(staging, ignore_errors=True)


def _remove_stale_staging(parent: str, name: str) -> None:
    """Remove staging folders a killed seed of this same target left in `parent`, and nothing else."""
    pattern = re.compile(re.escape(f".{name}.wt-seed-") + r"[a-z0-9_]{8}")
    try:
        entries = os.listdir(parent)
    except OSError:
        return
    for entry in entries:
        path = os.path.join(parent, entry)
        if pattern.fullmatch(entry) and os.path.isdir(path) and not os.path.islink(path):
            shutil.rmtree(path, ignore_errors=True)
