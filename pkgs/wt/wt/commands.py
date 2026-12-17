"""The lifecycle verbs: new, close, drop, list, cd."""

from __future__ import annotations

import argparse
import json
import os
import shutil
import sys
import time
from collections.abc import Callable
from pathlib import Path
from typing import NoReturn

from .cargo import remove_build_directory, reported_build_directory, seed_build_directory
from .gh import has_origin, pr_merged, stack_layers
from .git import ProbeError, die, git, git_ok, info, inspect, is_within, normpath, probe, run
from .repo import Located, Repo, RepoLock, current_repo, registered_worktrees, repos_under_root, stale_worktrees
from .worktrees import (
    WIP_TRAILER,
    Entry,
    Row,
    ahead,
    applied,
    branch_exists,
    clear_record,
    conflicted,
    dir_name,
    dirty,
    entries,
    inspect_row,
    is_wip,
    landed,
    layers,
    operation_in_progress,
    prune_registration,
    read_only_git,
    records,
    refs_containing,
    resolve,
    rule_out_applied,
    set_layers,
    set_record,
)

STATUS_VERSION = 4


def _each(targets: list[str], act: Callable[[str], None]) -> None:
    """Run `act` on each target; one that refuses does not stop the rest, and the command then exits 1."""
    failed = False
    for target in dict.fromkeys(targets):
        try:
            act(target)
        except ProbeError as error:
            info(str(error))
            failed = True
        except SystemExit:
            # die() already said why.
            failed = True
    if failed:
        raise SystemExit(1)


# ---------------------------------------------------------------------------
# new


def _orphaned_dependency(source: str, dest: str, rel: str) -> bool:
    """Whether `rel` is a nested dependency that would create a parent with no source in it."""
    parent = os.path.dirname(rel)
    if not parent or os.path.basename(rel) != "node_modules":
        return False
    if os.path.lexists(os.path.join(dest, parent)):
        return False
    try:
        if os.listdir(os.path.join(source, parent)) != [os.path.basename(rel)]:
            return False
    except OSError:
        return False
    tracked = run(["git", "-C", source, "ls-files", "-z", "--", parent], check=False)
    return tracked.returncode == 0 and not tracked.stdout


def _copy_ignored(source: str, dest: str, excludes: list[str]) -> None:
    """Copy into `dest` the paths of checkout `source` that `excludes` selects and git ignores."""
    proc = run(["git", "-C", source, "ls-files", "-z", "--others", "--ignored", "--directory", *excludes], check=False)
    for rel in proc.stdout.split("\0"):
        rel = rel.rstrip("/")
        if not rel or run(["git", "-C", source, "check-ignore", "-q", "--", rel], check=False).returncode != 0:
            continue
        if _orphaned_dependency(source, dest, rel):
            info(f"skipped {rel}: it would create a folder holding only dependencies")
            continue
        target = os.path.join(dest, rel)
        if os.path.lexists(target):
            continue
        os.makedirs(os.path.dirname(target), exist_ok=True)
        run(["cp", "-a", "--", os.path.join(source, rel), target], check=False)


def copy_worktreeinclude(repo: Repo, dest: str) -> None:
    """Copy the primary checkout's gitignored paths listed in `.worktreeinclude` into `dest`."""
    include = os.path.join(repo.main, ".worktreeinclude")
    if os.path.isfile(include):
        _copy_ignored(repo.main, dest, [f"--exclude-from={include}"])


def submodules(checkout: str) -> dict[str, str]:
    """Path to name of the submodules `.gitmodules` declares in `checkout`; none without the file."""
    pattern = r"^submodule\..*\.path$"
    proc = run(
        ["git", "-C", checkout, "config", "--file", ".gitmodules", "--null", "--get-regexp", pattern], check=False
    )
    found: dict[str, str] = {}
    for record in proc.stdout.split("\0"):
        key, _, path = record.partition("\n")
        if path:
            found[path] = key[len("submodule.") : -len(".path")]
    return found


def _populated(checkout: str, sub: str) -> bool:
    return os.path.exists(os.path.join(checkout, sub, ".git"))


def _patterns_inside(include: str, sub: str) -> list[str]:
    """The lines of the `include` file as they read from inside submodule `sub`.

    The file reads as if submodules were plain folders: a bare `node_modules/` applies at any depth
    in them too, and `<sub>/dist/` names one folder in `sub`, so it loses that prefix.
    """
    if not os.path.isfile(include):
        return []
    patterns: list[str] = []
    for line in Path(include).read_text().splitlines():
        negated = line.startswith("!")
        body = line[1:] if negated else line
        if not body.strip() or body.startswith("#"):
            continue
        if "/" in body.rstrip("/") and not body.startswith("**/"):
            body = body.lstrip("/")
            if not body.startswith(f"{sub}/"):
                continue
            body = "/" + body[len(sub) + 1 :]
        patterns.append(("!" if negated else "") + body)
    return patterns


def populate_submodules(repo: Repo, dest: str) -> None:
    """Check out in `dest` the submodules the primary checkout has, with the ignored paths it lists in them.

    They clone from the primary checkout's copy, so a new worktree needs no network; origin then goes
    back to the real URL. Build output only fits the commit it was built from, so it is copied only
    when both sit on the same one.
    """
    for sub, name in submodules(dest).items():
        if not _populated(repo.main, sub):
            continue
        source = os.path.join(repo.main, sub)
        target = os.path.join(dest, sub)
        cloned = run(
            [
                "git",
                "-C",
                dest,
                "-c",
                "protocol.file.allow=always",
                "-c",
                f"submodule.{name}.url={source}",
                "submodule",
                "update",
                "--quiet",
                "--init",
                "--",
                sub,
            ],
            check=False,
        )
        url = git(repo.main, "config", f"submodule.{name}.url", check=False).strip()
        if url and _populated(dest, sub):
            run(["git", "-C", target, "remote", "set-url", "origin", url], check=False)
        if cloned.returncode != 0:
            info(f"{sub} is pinned to a commit the primary checkout lacks; run 'git submodule update --init' in {dest}")
            continue
        if (
            git(source, "rev-parse", "HEAD", check=False).strip()
            != git(target, "rev-parse", "HEAD", check=False).strip()
        ):
            info(f"{sub} is on another commit than in the primary checkout, so its ignored paths were not copied")
            continue
        excludes = _patterns_inside(os.path.join(repo.main, ".worktreeinclude"), sub)
        if excludes:
            _copy_ignored(source, target, [f"--exclude={pattern}" for pattern in excludes])


def refresh_origin_default(repo: Repo) -> None:
    """Fetch origin's default branch when the last fetch is over a day old; quiet on failure."""
    if run(["git", "--git-dir", repo.common, "remote", "get-url", "origin"], check=False).returncode != 0:
        return
    ref = f"refs/remotes/origin/{repo.default}"
    if git_ok(repo.main, "rev-parse", "--verify", "--quiet", ref):
        try:
            fetched = os.stat(os.path.join(repo.common, "FETCH_HEAD")).st_mtime
        except OSError:
            fetched = 0
        if time.time() - fetched <= 86400:
            return
    proc = run(["timeout", "5", "git", "-C", repo.main, "fetch", "--quiet", "origin", repo.default], check=False)
    if proc.returncode != 0:
        info(f"fetch of origin/{repo.default} failed; basing on the local ref")


def fetch_origin_branch(repo: Repo, branch: str) -> bool:
    """Whether origin has `branch`, fetched into origin/<branch>; the local ref decides when origin is unreachable."""
    ref = f"refs/remotes/origin/{branch}"
    if run(["git", "--git-dir", repo.common, "remote", "get-url", "origin"], check=False).returncode != 0:
        return False
    proc = run(
        ["timeout", "5", "git", "-C", repo.main, "fetch", "--quiet", "origin", f"+refs/heads/{branch}:{ref}"],
        check=False,
        # The missing-ref message is matched below, so it must not be translated.
        env={"LC_ALL": "C"},
    )
    if proc.returncode == 0:
        return True
    if "couldn't find remote ref" in proc.stderr:
        return False
    known = git_ok(repo.main, "rev-parse", "--verify", "--quiet", ref)
    info(
        f"could not reach origin to look for '{branch}'; "
        + (f"using the last fetched origin/{branch}" if known else "treating it as new")
    )
    return known


def _base(repo: Repo, base: str | None) -> str:
    """The ref a new branch starts from: `base`, else whichever default branch has the other's commits.

    Work lands in the local default branch and is pushed later, so origin's may lack it. When each
    has commits of its own, origin's is the one others share.
    """
    if base:
        if not git_ok(repo.main, "rev-parse", "--verify", "--quiet", f"{base}^{{commit}}"):
            die(f"base ref '{base}' not found")
        return base
    refresh_origin_default(repo)
    local, remote = f"refs/heads/{repo.default}", f"refs/remotes/origin/{repo.default}"
    upstream = f"origin/{repo.default}"
    has_local = git_ok(repo.main, "rev-parse", "--verify", "--quiet", local)
    if not git_ok(repo.main, "rev-parse", "--verify", "--quiet", remote):
        if has_local:
            return repo.default
        die(f"no base: neither {upstream} nor {repo.default} exists")
    unpushed = git(repo.main, "rev-list", "--count", f"{remote}..{local}", check=False).strip() if has_local else ""
    if unpushed in ("", "0"):
        return upstream
    if git_ok(repo.main, "merge-base", "--is-ancestor", remote, local):
        info(f"local {repo.default} has {unpushed} commit(s) not on origin; the new branch includes them")
        return repo.default
    info(
        f"local {repo.default} has {unpushed} commit(s) {upstream} lacks, and the other way around; "
        f"basing on {upstream} (pass {repo.default} as the base for the local one)"
    )
    return upstream


def cmd_new(args: argparse.Namespace) -> None:
    repo = current_repo()
    with RepoLock(repo):
        name = dir_name(args.name)
        known = {entry.name: entry for entry in entries(repo)}
        entry = known.get(name)
        if entry and entry.branch and entry.branch != args.name and dir_name(entry.branch) == name:
            # `feat/y` and `feat-y` name one folder: the folder remembers which branch it holds.
            die(
                f"'{name}' holds branch '{entry.branch}', not '{args.name}'; "
                f"both map to the same folder, so name one of them differently"
            )
        if entry and entry.open:
            if args.base:
                die(f"'{name}' is already open at {entry.path}; a base applies only to a new branch")
            print(entry.path)
            return
        path = os.path.join(repo.directory, name)
        if os.path.exists(path):
            die(f"'{path}' exists but is not a worktree; move it away first")
        if entry and not entry.branch:
            # A registration git reported as detached has no branch to recreate the folder from.
            # Pruning it to get past `worktree add` would drop the only record of its commit.
            die(
                f"'{name}' is registered with no branch"
                + (f", detached at {entry.head}" if entry.head else "")
                + f"; 'wt drop {name}' removes it and names the commit, then create it again"
            )
        branch = entry.branch if entry else args.name
        # A deleted folder keeps its registration, which blocks this checkout and the branch delete
        # that follows; prune that registration alone, since another stale one may be the only
        # record of a detached commit.
        for item in stale_worktrees(repo.common):
            if normpath(item["path"]) != path and not (branch and item["branch"] == branch):
                continue
            if item["locked"]:
                die(
                    f"'{name}' is registered and locked at {item['path']}; unlock it with: "
                    f"git -C '{repo.main}' worktree unlock '{item['path']}'"
                )
            prune_registration(repo, item["path"])
        remote = f"origin/{branch}"
        if branch_exists(repo, branch):
            if args.base:
                die(f"branch '{branch}' already exists; a base applies only to a new branch")
            info(f"reopening '{name}' on {branch}" if entry else f"opening '{name}' on existing branch {branch}")
            run(["git", "-C", repo.main, "worktree", "add", "--quiet", path, branch])
            if inspect(f"'{name}'", lambda: is_wip(path, "HEAD")):
                # The changes `close` committed come back as they were left, unstaged.
                run(["git", "-C", path, "reset", "--quiet", "--mixed", "HEAD~"])
                info("restored the uncommitted changes it was closed with")
        elif fetch_origin_branch(repo, branch):
            # Someone else's or a pushed branch: a new branch of the same name off <default> would
            # hide its work and diverge from it on the next push.
            if args.base:
                die(f"branch '{remote}' already exists; a base applies only to a new branch")
            info(f"opening '{name}' on {branch}, tracking {remote}")
            run(["git", "-C", repo.main, "worktree", "add", "--quiet", "--track", "-b", branch, path, remote])
        else:
            base = _base(repo, args.base)
            info(f"creating '{name}' on new branch {branch} off {base}")
            run(["git", "-C", repo.main, "worktree", "add", "--quiet", "--no-track", "-b", branch, path, base])
        set_record(repo, name, branch)
        copy_worktreeinclude(repo, path)
        populate_submodules(repo, path)
        seed_build_directory(repo.main, path)
        print(path)


# ---------------------------------------------------------------------------
# close


def _commit_wip(path: str, name: str) -> None:
    run(["git", "-C", path, "add", "--all"])
    # Signing could prompt for a key at session exit, and a wip commit never lands anyway.
    proc = run(
        [
            "git",
            "-C",
            path,
            "-c",
            "commit.gpgsign=false",
            "commit",
            "--quiet",
            "--no-verify",
            "-m",
            f"wip: {name}",
            "-m",
            WIP_TRAILER,
        ],
        check=False,
    )
    if proc.returncode != 0:
        die(f"could not commit the uncommitted changes in {path}; nothing was removed: {proc.stderr.strip()}")


def _submodule_work(repo: Repo, path: str, sub: str) -> str | None:
    """What removing the folder would lose from submodule `sub`, whose repository goes with the worktree.

    A commit is safe when a remote-tracking ref or the primary checkout's copy has it; the pinned
    commit is often on no ref at all, since the clone took it from a detached HEAD.
    """
    checkout = os.path.join(path, sub)
    if probe(checkout, "status", "--porcelain", "--untracked-files=all").strip():
        return "uncommitted changes"
    local = probe(checkout, "rev-list", "HEAD", "--branches", "--not", "--remotes").split()
    if not local or not _populated(repo.main, sub):
        return None
    source = os.path.join(repo.main, sub)
    known = run(["git", "-C", source, "cat-file", "--batch-check"], input_text="\n".join(local) + "\n", check=False)
    return "commits that exist nowhere else" if " missing" in known.stdout else None


def _empty_submodules(path: str) -> None:
    """Empty the submodule folders of a worktree about to go; `check_closable` found no work in them.

    A rebase that moves a pin leaves the old commit checked out, which git reads as a change and a
    wip commit would record, undoing the pin. Git does not compare an empty folder.
    """
    for sub in submodules(path):
        if _populated(path, sub):
            folder = os.path.join(path, sub)
            shutil.rmtree(folder)
            os.mkdir(folder)


def check_closable(repo: Repo, entry: Entry) -> None:
    """Refuse what closing would lose or bury; the folder is untouched when this dies."""
    path = entry.path or ""
    context = f"'{entry.name}'"
    if entry.locked:
        die(f"'{entry.name}' is locked. Run: git -C '{repo.main}' worktree unlock '{path}'")
    operation = inspect(context, lambda: operation_in_progress(path))
    if operation:
        die(f"'{entry.name}' is in the middle of a {operation}; finish or abort it in {path}, then close")
    conflicts = inspect(context, lambda: conflicted(path))
    if conflicts:
        die(f"'{entry.name}' has unresolved conflicts; resolve them in {path}, then close")
    for sub in submodules(path):
        if _populated(path, sub):
            work = inspect(context, lambda sub=sub: _submodule_work(repo, path, sub))
            if work:
                die(
                    f"'{entry.name}' has {work} in submodule {sub}, which closing deletes; save or discard it there first"
                )
    if not entry.branch:
        if inspect(context, lambda: dirty(path)):
            die(f"'{entry.name}' is detached with uncommitted changes; put them on a branch first")
        if not inspect(context, lambda: refs_containing(path, "HEAD")):
            die(f"'{entry.name}' is detached at a commit nothing else points to; put it on a branch first")


def finished(repo: Repo, branch: str) -> str | None:
    """Why `branch` can go with nothing lost, or None when it must stay.

    Its commits are in the default branch, as they are or rebased or cherry-picked, or its PR
    merged at this tip.
    """
    if not branch_exists(repo, branch) or branch == repo.default:
        return None
    state = landed(repo, branch)
    if state:
        return f"its commits are in {repo.default}"
    if state is None:
        info(f"could not tell whether {branch} is in {repo.default}; keeping it")
        return None
    try:
        if applied(repo, branch):
            return f"its changes are in {repo.default} as other commits"
    except ProbeError as error:
        info(f"could not compare the changes of {branch} with {repo.default}: {error}")
    sha = git(repo.main, "rev-parse", f"refs/heads/{branch}").strip()
    if pr_merged(repo, branch, sha):
        return "its pull request merged"
    return None


def _checked_out(repo: Repo, branch: str) -> str | None:
    """Where `branch` is checked out, as a reason git would refuse to delete it; None when nowhere."""
    for item in registered_worktrees(repo.common):
        if item["branch"] == branch and os.path.isdir(item["path"]):
            return f"it is checked out at {item['path']}"
    return None


def _locked(repo: Repo, branch: str) -> str | None:
    """Why git would refuse to delete `branch` when a locked registration claims it."""
    for item in stale_worktrees(repo.common):
        if item["branch"] == branch and item["locked"]:
            return (
                f"a locked registration at {item['path']} claims it; git -C '{repo.main}' worktree "
                f"unlock '{item['path']}' && git -C '{repo.main}' worktree prune"
            )
    return None


def undeletable(repo: Repo, branch: str) -> str | None:
    """Why git would refuse to delete `branch` as things stand; None when it would not."""
    return _checked_out(repo, branch) or _locked(repo, branch)


def free_branch(repo: Repo, branch: str) -> str | None:
    """Prune stale registrations still claiming `branch`, which `git branch -d` refuses past.

    Only a registration on a branch is pruned: its commit is named by that very ref, so nothing is
    lost, while a stale registration with no branch is the only name its commit has. Returns why the
    branch stays when a locked registration claims it, since git refuses to delete past that.
    """
    blocked = _locked(repo, branch)
    if blocked:
        return blocked
    for item in stale_worktrees(repo.common):
        if item["branch"] == branch:
            prune_registration(repo, item["path"])
    return None


def settle_branches(repo: Repo, name: str, branches: list[str], dry_run: bool = False) -> tuple[int, int]:
    """Delete each of `branches` that is finished; forget `name` once none of its branches is left.

    A branch that cannot be deleted is reported as kept with the reason, and the rest go on. With
    `dry_run` it only says what it would delete, and changes nothing. Returns how many it would
    delete (dry run) and how many finished branches it could not delete (acting run).
    """
    would = 0
    failed = 0
    for branch in branches:
        why = finished(repo, branch)
        if not why:
            continue
        sha = git(repo.main, "rev-parse", f"refs/heads/{branch}").strip()
        if dry_run:
            blocked = undeletable(repo, branch)
            if blocked:
                info(f"kept {branch} at {sha}: {blocked}")
            else:
                info(f"would delete {branch} at {sha}: {why}")
                would += 1
            continue
        blocked = free_branch(repo, branch)
        if blocked:
            # A locked registration is a deliberate keep, as `close` has always treated it.
            info(f"kept {branch} at {sha}: {blocked}")
            continue
        blocked = _checked_out(repo, branch)
        if not blocked:
            proc = run(["git", "-C", repo.main, "branch", "--quiet", "-D", branch], check=False)
            if proc.returncode == 0:
                info(f"deleted {branch} at {sha}: {why}")
                continue
            blocked = (proc.stderr or proc.stdout).strip() or "git refused"
        info(f"kept {branch} at {sha}: {blocked}")
        failed += 1
    if dry_run:
        return would, failed
    record = records(repo).get(name)
    remaining = [branch for branch in [record or "", *layers(repo, name)] if branch_exists(repo, branch)]
    if not remaining:
        clear_record(repo, name)
    elif record and not branch_exists(repo, record):
        # The head went but other layers stay: reopen on the topmost one left.
        set_record(repo, name, remaining[-1])
    return would, failed


def prune(repo: Repo, dry_run: bool = False) -> tuple[int, int]:
    """Delete the branches of closed worktrees that finished since they were closed.

    Only `wt clean` calls this: `close` and `land` settle the one worktree they were asked about.
    With `dry_run` it names the branches it would delete and deletes none. Returns how many it
    would delete and how many it failed to delete (see `settle_branches`).
    """
    known = entries(repo)
    open_names = {entry.name for entry in known if entry.open}
    # The open ones too: clean asks about them next.
    branches = [b for entry in known for b in [entry.branch, *layers(repo, entry.name)] if branch_exists(repo, b)]
    rule_out_applied(repo, list(dict.fromkeys(branches)))
    would = failed = 0
    for name, head in list(records(repo).items()):
        if name not in open_names:
            more, bad = settle_branches(repo, name, [*layers(repo, name), head], dry_run)
            would, failed = would + more, failed + bad
    return would, failed


def remove_folder(repo: Repo, entry: Entry) -> bool:
    """Commit what is uncommitted and remove the open folder, its registration and its build directory.

    The caller has run `check_closable`. Returns whether there was anything to commit.
    """
    path = entry.path or ""
    _empty_submodules(path)
    committed = inspect(f"'{entry.name}'", lambda: dirty(path))
    if committed:
        _commit_wip(path, entry.name)
    build = reported_build_directory(path)
    run(["git", "-C", repo.main, "worktree", "remove", "--force", path])
    prune_registration(repo, entry.registration)
    remove_build_directory(path, build, repo.main)
    return committed


def close_entry(repo: Repo, entry: Entry) -> None:
    """Commit what is uncommitted, remove the folder, and drop the branch when nothing of it is unlanded.

    The caller holds the repo lock and has checked that the shell is not inside the folder.
    """
    path = entry.path or ""
    check_closable(repo, entry)
    # Read before the folder goes: `gh stack` answers for the checkout it runs in.
    stacked = [b for b in stack_layers(path) if b != entry.branch] if has_origin(repo) else []
    if entry.branch:
        set_record(repo, entry.name, entry.branch)
    set_layers(repo, entry.name, stacked)
    if remove_folder(repo, entry):
        info(f"committed the uncommitted changes in '{entry.name}' as a wip commit")
    info(f"closed {entry.name}")
    settle_branches(repo, entry.name, [*stacked, entry.branch] if entry.branch else stacked)
    if branch_exists(repo, entry.branch):
        try:
            info(
                f"{entry.branch} keeps {ahead(repo, entry.branch)} commit(s) not in {repo.default}; "
                f"'wt new {entry.name}' reopens it"
            )
        except ProbeError:
            info(f"{entry.branch} is kept; 'wt new {entry.name}' reopens it")


def cmd_close(args: argparse.Namespace) -> None:
    _each(args.targets or ["."], _close)


def _close(target: str) -> None:
    # A path names its own repository, so a hook can close without standing in a checkout.
    repo = current_repo(target if os.path.isabs(target) and os.path.isdir(target) else None)
    with RepoLock(repo):
        entry = resolve(repo, target)
        if not entry.open:
            info(f"'{entry.name}' is already closed")
            return
        check_closable(repo, entry)
        if is_within(os.getcwd(), os.path.realpath(entry.path or "")):
            die(f"you are inside '{entry.name}'; cd out of it first")
        close_entry(repo, entry)


# ---------------------------------------------------------------------------
# drop


def drop_entry(repo: Repo, entry: Entry) -> None:
    """Remove the worktree and delete its branches whatever they hold, saying how to get each back.

    The caller holds the repo lock.
    """
    stacked = layers(repo, entry.name)
    if entry.open:
        path = entry.path or ""
        if has_origin(repo):
            stacked = stack_layers(path)
        if is_within(os.getcwd(), os.path.realpath(path)):
            die(f"you are inside '{entry.name}'; cd out of it first")
        check_closable(repo, entry)
        remove_folder(repo, entry)
    else:
        # Only data that is still somewhere else can be dropped without a recovery point.
        if not entry.branch and entry.head:
            info(
                f"'{entry.name}' was detached at {entry.head}; keep it with: git branch recovered/{entry.name} {entry.head}"
            )
        # A stale registration still claims its branch: pruned, or the branch delete refuses.
        prune_registration(repo, entry.registration)
    clear_record(repo, entry.name)
    dropped = [b for b in dict.fromkeys([*stacked, entry.branch]) if branch_exists(repo, b) and b != repo.default]
    if not dropped:
        info(f"dropped {entry.name}")
        return
    for branch in dropped:
        sha = git(repo.main, "rev-parse", f"refs/heads/{branch}").strip()
        blocked = free_branch(repo, branch)
        if blocked:
            info(f"kept {branch} at {sha}: {blocked}")
            continue
        run(["git", "-C", repo.main, "branch", "--quiet", "-D", branch])
        info(f"dropped {branch} at {sha}; restore with: git branch {branch} {sha}")


def cmd_drop(args: argparse.Namespace) -> None:
    repo = current_repo()

    def drop(name: str) -> None:
        with RepoLock(repo):
            drop_entry(repo, resolve(repo, name))

    _each(args.names, drop)


# ---------------------------------------------------------------------------
# list and cd


def _row_document(row: Row) -> dict:
    """One listing row in the JSON shape: a value that could not be inspected is null."""
    return {
        "name": row.name,
        "branch": row.branch,
        "path": row.path,
        "open": row.open,
        "ahead": row.ahead,
        "behind": row.behind,
        "landed": row.landed,
        "dirty": row.dirty,
        "wip": row.wip,
        "idleSeconds": row.idle_seconds,
        "error": row.error,
    }


def _repo_document(item: Located, found: list[Row]) -> dict:
    """One repository in the JSON shape; `error` is set when the repository itself failed."""
    return {
        "name": item.name,
        "main": item.repo.main if item.repo else None,
        "defaultBranch": item.repo.default if item.repo else None,
        "error": item.error,
        "worktrees": [_row_document(row) for row in found],
    }


def format_age(seconds: int) -> str:
    for size, unit in ((2592000, "mo"), (86400, "d"), (3600, "h"), (60, "m")):
        if seconds >= size:
            return f"{seconds // size}{unit}"
    return f"{seconds}s"


def _table(rows: list[list[str]]) -> str:
    widths = [max(len(row[i]) for row in rows) for i in range(len(rows[0]))]
    return "\n".join("  ".join(cell.ljust(widths[i]) for i, cell in enumerate(row)).rstrip() for row in rows)


# What a value a probe could not answer prints as, instead of a clean tree or a zero count.
UNKNOWN = "?"


def _ahead_cell(row: dict) -> str:
    if row["landed"] is None:
        return UNKNOWN
    if row["landed"]:
        return "landed"
    return UNKNOWN if row["ahead"] is None else str(row["ahead"])


def _state_cell(row: dict) -> str:
    if row["dirty"]:
        return "yes"
    if row["dirty"] is None:
        return UNKNOWN
    if row["wip"]:
        return "wip"
    return UNKNOWN if row["wip"] is None else "-"


def _table_row(row: dict) -> list[str]:
    return [
        row["name"],
        row["branch"] or "(detached)",
        "open" if row["open"] else "closed",
        _ahead_cell(row),
        _state_cell(row),
        UNKNOWN if row["idleSeconds"] is None else format_age(row["idleSeconds"]),
    ]


def _die_partial(failures: list[str]) -> NoReturn:
    """Report each failed inspection, then end the listing as partial instead of successful."""
    sys.stdout.flush()
    for failure in failures:
        info(failure)
    die("not every value could be inspected; the listing is partial")


def cmd_list(args: argparse.Namespace) -> None:
    if args.all and args.target:
        die("--all lists every repository; drop it to narrow to one worktree")
    failures: list[str] = []
    documents: list[dict] = []
    names: list[str] = []
    # Listing reports git metadata, so every question it asks must forgo optional locks: a status
    # call that refreshes the index would mutate the checkout and report its own write as 0s idle.
    with read_only_git():
        if args.all:
            found = repos_under_root()
        else:
            here = current_repo(create=False)
            found = [Located(name=here.key, repo=here)]
        for item in found:
            repo = item.repo
            if repo is None:
                failures.append(f"{item.name}: {item.error}")
                documents.append(_repo_document(item, []))
                continue
            try:
                selected = [resolve(repo, args.target)] if args.target else entries(repo)
            except ProbeError as error:
                # The repository is there but its worktrees cannot be read: report it, keep the rest.
                failures.append(f"{repo.key}: {error}")
                documents.append(_repo_document(Located(name=repo.key, repo=repo, error=str(error)), []))
                continue
            if args.open:
                selected = [entry for entry in selected if entry.open]
            if args.name:
                names.extend(row.name for row in selected)
                continue
            rows = [inspect_row(repo, entry) for entry in selected]
            failures.extend(f"'{row.name}' in {repo.key}: {row.error}" for row in rows if row.error)
            documents.append(_repo_document(item, rows))
    if args.name:
        for name in names:
            print(name)
        if failures:
            _die_partial(failures)
        return
    if args.json:
        print(json.dumps({"version": STATUS_VERSION, "repos": documents}, indent=2))
    else:
        blocks = []
        for document in documents:
            if not document["worktrees"]:
                continue
            table = [["NAME", "BRANCH", "FOLDER", "AHEAD", "DIRTY", "IDLE"]]
            table.extend(_table_row(row) for row in document["worktrees"])
            blocks.append(f"{document['name']}  ({document['main']})\n{_table(table)}" if args.all else _table(table))
        if blocks:
            print("\n\n".join(blocks))
        elif not failures:
            info("no worktrees")
    sys.stdout.flush()
    if failures:
        _die_partial(failures)


def cmd_cd(args: argparse.Namespace) -> None:
    repo = current_repo()
    if args.main or not args.target:
        print(repo.main)
        return
    if args.target == "-":
        die("only the shell knows where it was; 'wt cd -' needs the fish wt function")
    entry = resolve(repo, args.target)
    if not entry.open:
        die(f"'{entry.name}' is closed; 'wt new {entry.name}' reopens it")
    print(entry.path)
