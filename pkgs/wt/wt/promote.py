"""wt promote: move a worktree's branch into the primary checkout and remove the worktree."""

from __future__ import annotations

import argparse
import os

from .commands import check_closable, free_branch, remove_folder
from .git import die, info, inspect, is_within, probe, run
from .land import changed_paths, clashes
from .land_root import root_branch
from .repo import Repo, RepoLock, current_repo
from .worktrees import (
    Entry,
    clear_record,
    conflicted,
    dirty,
    is_wip,
    operation_in_progress,
    refs_containing,
    resolve,
    set_record,
)


def _check_root(repo: Repo, entry: Entry) -> None:
    """Refuse a primary checkout that cannot take the branch; nothing has changed when this dies."""
    path = repo.main
    operation = inspect(path, lambda: operation_in_progress(path))
    if operation:
        die(f"{path} is in the middle of a {operation}; finish or abort it first")
    if inspect(path, lambda: conflicted(path)):
        die(f"{path} has unresolved conflicts; resolve them first")
    if not root_branch(repo) and not inspect(path, lambda: refs_containing(path, "HEAD")):
        die(f"{path} is detached at a commit nothing else points to; put it on a branch first")
    if not inspect(path, lambda: dirty(path)):
        return
    uncommitted = bool(entry.path) and inspect(f"'{entry.name}'", lambda: dirty(entry.path or ""))
    if uncommitted or inspect(entry.branch, lambda: is_wip(path, entry.branch)):
        die(
            f"both {path} and '{entry.name}' have uncommitted changes, which promoting would mix; "
            f"commit those of '{entry.name}' first"
        )
    clash = clashes(path, lambda: changed_paths(path, "HEAD", entry.branch))
    if clash:
        die(
            f"{path} has uncommitted changes to {', '.join(clash)}, which switching to {entry.branch} would change.\n"
            f"  Yours: commit or stash them in {path} first.\n"
            "  Another session's: leave them alone and promote once that checkout is clean."
        )


def cmd_promote(args: argparse.Namespace) -> None:
    repo = current_repo()
    with RepoLock(repo):
        entry = resolve(repo, args.target)
        if not entry.branch:
            die(f"'{entry.name}' is detached; there is no branch to promote")
        if entry.open:
            check_closable(repo, entry)
            if is_within(os.getcwd(), os.path.realpath(entry.path or "")):
                die(f"you are inside '{entry.name}'; run this from {repo.main}: wt promote {entry.name}")
        _check_root(repo, entry)
        blocked = free_branch(repo, entry.branch)
        if blocked:
            die(f"cannot check out {entry.branch}: {blocked}")
        before = root_branch(repo) or probe(repo.main, "rev-parse", "--short", "HEAD").strip()
        if entry.open:
            # Until the switch succeeds, the record is what lets `wt new` bring the worktree back.
            set_record(repo, entry.name, entry.branch)
            remove_folder(repo, entry)
        switched = run(["git", "-C", repo.main, "switch", "--quiet", entry.branch], check=False)
        if switched.returncode:
            die(
                f"could not switch {repo.main} to {entry.branch}: {switched.stderr.strip()}\n"
                f"  Its work is on the branch; 'wt new {entry.name}' reopens the worktree."
            )
        if is_wip(repo.main, "HEAD"):
            run(["git", "-C", repo.main, "reset", "--quiet", "--mixed", "HEAD~"])
            info(f"moved the uncommitted changes of '{entry.name}' along")
        # The branch is the primary checkout's now: a record would list it as a closed worktree.
        clear_record(repo, entry.name)
        info(f"{repo.main} is on {entry.branch} (was on {before}); removed the worktree '{entry.name}'")
