"""The worktrees wt knows about, open or closed, and the git facts about each.

A worktree is open while its folder exists. Closing removes the folder and keeps the branch,
recorded in git config `wt.<name>.head`, so `wt new <name>` can bring it back.
"""

from __future__ import annotations

import contextlib
import os
import shutil
import subprocess
import time
from collections.abc import Callable, Generator
from dataclasses import dataclass, field
from pathlib import Path
from typing import TypeVar

from .git import ProbeError, die, git_ok, is_within, normpath, probe, run
from .repo import Repo, registered_worktrees

T = TypeVar("T")

# The trailer that marks the commit `close` makes from uncommitted changes.
WIP_KEY = "Wt-Wip"
WIP_TRAILER = f"{WIP_KEY}: 1"
# In-progress operations that leave a working tree half-way; closing one would bury the state.
_OPERATIONS = {
    "rebase-merge": "rebase",
    "rebase-apply": "rebase",
    "MERGE_HEAD": "merge",
    "CHERRY_PICK_HEAD": "cherry-pick",
    "REVERT_HEAD": "revert",
    "BISECT_LOG": "bisect",
}


@dataclass
class Entry:
    name: str
    branch: str
    path: str | None
    locked: bool = False
    # The commit a registration recorded, which is all a closed detached worktree still knows.
    head: str | None = None
    # The path git registered, which survives the folder and is what pruning names.
    registration: str | None = None

    @property
    def open(self) -> bool:
        return self.path is not None


@dataclass
class Row:
    """One worktree as listing reports it: a status value that could not be inspected stays None.

    `errors` carries the reason, so a partial row says which of its values are unknown instead of
    presenting a failed probe as a clean tree or a zero count.
    """

    name: str
    branch: str
    path: str | None
    open: bool
    ahead: int | None = None
    behind: int | None = None
    landed: bool | None = None
    dirty: bool | None = None
    wip: bool | None = None
    idle_seconds: int | None = None
    errors: list[str] = field(default_factory=list)

    @property
    def error(self) -> str | None:
        """Why some values are unknown, or None when every probe answered."""
        return "; ".join(self.errors) or None


def dir_name(branch: str) -> str:
    return branch.replace("/", "-")


@contextlib.contextmanager
def read_only_git() -> Generator[None]:
    """Make every git call forgo optional locks, so an inspection cannot change what it reads.

    With optional locks, `git status` refreshes the stat information in the index it reads, which
    both mutates the checkout and resets the idle time reported from that index to 0s.
    """
    previous = os.environ.get("GIT_OPTIONAL_LOCKS")
    os.environ["GIT_OPTIONAL_LOCKS"] = "0"
    try:
        yield
    finally:
        if previous is None:
            os.environ.pop("GIT_OPTIONAL_LOCKS", None)
        else:
            os.environ["GIT_OPTIONAL_LOCKS"] = previous


def records(repo: Repo) -> dict[str, str]:
    """Closed-or-open worktree name to the branch it last had checked out."""
    out = run(["git", "--git-dir", repo.common, "config", "--get-regexp", r"^wt\..*\.head$"], check=False).stdout
    found: dict[str, str] = {}
    for line in out.splitlines():
        key, _, value = line.partition(" ")
        found[key[len("wt.") : -len(".head")]] = value
    return found


def set_record(repo: Repo, name: str, branch: str) -> None:
    run(["git", "--git-dir", repo.common, "config", f"wt.{name}.head", branch])


def layers(repo: Repo, name: str) -> list[str]:
    """The stack layers `name` held when it was closed, besides its head branch."""
    out = run(["git", "--git-dir", repo.common, "config", "--get-all", f"wt.{name}.layer"], check=False).stdout
    return [line for line in out.splitlines() if line]


def set_layers(repo: Repo, name: str, branches: list[str]) -> None:
    run(["git", "--git-dir", repo.common, "config", "--unset-all", f"wt.{name}.layer"], check=False)
    for branch in branches:
        run(["git", "--git-dir", repo.common, "config", "--add", f"wt.{name}.layer", branch])


def clear_record(repo: Repo, name: str) -> None:
    run(["git", "--git-dir", repo.common, "config", "--remove-section", f"wt.{name}"], check=False)


def branch_exists(repo: Repo, branch: str) -> bool:
    return bool(branch) and git_ok(repo.main, "rev-parse", "--verify", "--quiet", f"refs/heads/{branch}")


def entries(repo: Repo) -> list[Entry]:
    """Every worktree except the primary checkout: open ones first, then closed ones whose branch still exists.

    A registration whose folder is gone lists as closed: git keeps it until `worktree prune`, and a
    dead path is not an open worktree.
    """
    found: list[Entry] = []
    for item in registered_worktrees(repo.common)[1:]:
        path = item["path"] if os.path.isdir(item["path"]) else None
        found.append(
            Entry(
                os.path.basename(item["path"]),
                item["branch"],
                path,
                item["locked"],
                item["head"] or None,
                item["path"],
            )
        )
    open_names = {entry.name for entry in found}
    for name, branch in sorted(records(repo).items()):
        if name not in open_names and branch_exists(repo, branch):
            found.append(Entry(name, branch, None))
    return found


def resolve(repo: Repo, target: str) -> Entry:
    """The worktree a name, a path, or `.` (the one holding the cwd) names."""
    known = entries(repo)
    if target == "." or os.path.isabs(target):
        inside = os.path.realpath(os.getcwd() if target == "." else target)
        if is_within(inside, os.path.realpath(repo.main)) and not any(
            entry.path and is_within(inside, os.path.realpath(entry.path)) for entry in known
        ):
            die(f"{repo.main} is the primary checkout, not a worktree")
        for entry in sorted((e for e in known if e.path), key=lambda e: len(e.path or ""), reverse=True):
            if is_within(inside, os.path.realpath(entry.path or "")):
                return entry
        die(f"{'the current directory' if target == '.' else target} is not inside a worktree")
    for match in (
        lambda e: e.name == target,
        lambda e: e.name == dir_name(target),
        lambda e: e.branch == target,
    ):
        hits = [entry for entry in known if match(entry)]
        if len(hits) == 1:
            return hits[0]
        if len(hits) > 1:
            die(f"'{target}' is ambiguous: {', '.join(entry.path or entry.name for entry in hits)}")
    die(f"no worktree named '{target}'")


def operation_in_progress(path: str) -> str | None:
    """The in-progress operation's label, or None; a marker file that is absent is the normal answer.

    Raises ProbeError when git cannot name its own state directories, so the absence stays unproven.
    """
    for marker, label in _OPERATIONS.items():
        found = probe(path, "rev-parse", "--path-format=absolute", "--git-path", marker).strip()
        if found and os.path.exists(found):
            return label
    return None


def conflicted(path: str) -> list[str]:
    """Paths with unresolved conflicts; raises ProbeError when git cannot answer."""
    return [line for line in probe(path, "diff", "--name-only", "--diff-filter=U").splitlines() if line]


def dirty(path: str) -> bool:
    """Whether the working tree holds uncommitted work, ignored paths aside.

    `--untracked-files=all` overrides status.showUntrackedFiles, which would otherwise hide exactly
    the untracked-only work a close has to commit. Raises ProbeError when git cannot answer.
    """
    return bool(probe(path, "status", "--porcelain", "--untracked-files=all").strip())


def refs_containing(path: str, ref: str) -> list[str]:
    """Every ref whose history has `ref`, branches and tags and remotes alike.

    `git branch --contains` is not the question: it also prints the synthetic
    `(HEAD detached from <sha>)` line, which would make a commit nothing else points at look shared.
    """
    out = probe(path, "for-each-ref", f"--contains={ref}", "--format=%(refname)")
    return [line for line in out.splitlines() if line]


def prune_registration(repo: Repo, path: str | None) -> None:
    """Remove the registration for `path` alone, leaving every other registration untouched.

    `git worktree prune` takes every stale registration at once, and a stale registration whose
    worktree was detached is the only thing still naming its commit.
    """
    if not path or os.path.isdir(path):
        # Nothing named, or the folder is back: a live registration is not stale.
        return
    admin_root = os.path.join(repo.common, "worktrees")
    try:
        names = os.listdir(admin_root)
    except OSError:
        return
    for name in names:
        admin = os.path.join(admin_root, name)
        if os.path.exists(os.path.join(admin, "locked")):
            continue
        try:
            recorded = Path(admin, "gitdir").read_text().strip()
        except OSError:
            continue
        # `gitdir` names the worktree's `.git` file, relative to the admin dir when git wrote it so.
        if not os.path.isabs(recorded):
            recorded = os.path.join(admin, recorded)
        if normpath(os.path.dirname(recorded)) == normpath(path):
            shutil.rmtree(admin, ignore_errors=True)
            return


def is_wip(cwd: str, ref: str) -> bool:
    """Whether `ref` is a wip commit from `close`; raises ProbeError when git cannot answer."""
    value = probe(cwd, "log", "-1", f"--format=%(trailers:key={WIP_KEY},valueonly)", ref, "--")
    return value.strip() == "1"


def head_of(repo: Repo, entry: Entry) -> tuple[str, str]:
    """The checkout and ref holding an entry's own commits.

    A detached worktree has its own HEAD, and a closed registration keeps the commit git recorded
    for it, so the primary checkout is never the right place to ask about either. Raises ProbeError
    when nothing identifies the entry's commits, rather than answering with another checkout's.
    """
    if entry.branch:
        return repo.main, entry.branch
    if entry.path:
        return entry.path, "HEAD"
    if entry.head:
        return repo.main, entry.head
    raise ProbeError(f"'{entry.name}' is closed with no branch and no recorded commit to read")


def ahead(repo: Repo, ref: str, cwd: str | None = None) -> int:
    """Commits `ref` in `cwd` has that the default branch does not; raises ProbeError rather than counting 0."""
    out = probe(cwd or repo.main, "rev-list", "--count", f"{repo.default}..{ref}", "--").strip()
    if not out.isdigit():
        raise ProbeError(f"git rev-list --count {repo.default}..{ref} answered {out!r}, not a count")
    return int(out)


def behind(repo: Repo, ref: str, cwd: str | None = None) -> int:
    """Commits the default branch has that `ref` in `cwd` does not; raises ProbeError rather than counting 0."""
    out = probe(cwd or repo.main, "rev-list", "--count", f"{ref}..{repo.default}", "--").strip()
    if not out.isdigit():
        raise ProbeError(f"git rev-list --count {ref}..{repo.default} answered {out!r}, not a count")
    return int(out)


def landed(repo: Repo, ref: str, cwd: str | None = None) -> bool | None:
    """Whether every commit of `ref` in `cwd` is in the default branch; None when git cannot tell.

    `merge-base --is-ancestor` exits 1 for a normal no, so only any other failure is unknown.
    """
    proc = run(["git", "-C", cwd or repo.main, "merge-base", "--is-ancestor", ref, repo.default], check=False)
    if proc.returncode == 0:
        return True
    return False if proc.returncode == 1 else None


# (repository, default tip, branch tip) of branches `rule_out_applied` found a change of its own in.
# Keyed by commits, so an answer never outlives the state it was read from.
_NOT_APPLIED: set[tuple[str, str, str]] = set()


def _tips(repo: Repo, ref: str) -> tuple[str, str, str]:
    default, tip = probe(repo.main, "rev-parse", f"{repo.default}^{{commit}}", f"{ref}^{{commit}}").split()
    return repo.common, default, tip


def applied(repo: Repo, branch: str) -> bool:
    """Whether the default branch has every commit of `branch` under another id: rebased or cherry-picked there.

    A merge commit can hold changes of its own that `git cherry` leaves out of its answer, so a
    branch with one never counts. Raises ProbeError when git cannot answer.
    """
    if _tips(repo, branch) in _NOT_APPLIED:
        return False
    if probe(repo.main, "rev-list", "--merges", "--max-count=1", f"{repo.default}..{branch}", "--").strip():
        return False
    lines = probe(repo.main, "cherry", repo.default, branch).splitlines()
    return bool(lines) and all(line.startswith("- ") for line in lines)


def _patch_ids(repo: Repo, revisions: list[str]) -> dict[str, str]:
    """Commit to patch id for the non-merge commits in `revisions`; a commit that changes nothing has none."""
    log = [
        "git",
        "-C",
        repo.main,
        "log",
        "--stdin",
        "--patch",
        "--no-merges",
        "--no-color",
        "--no-ext-diff",
        "--no-textconv",
        "--format=commit %H",
    ]
    # Piped as bytes between the two: patches are large and need not be text.
    patches = subprocess.Popen(log, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    ids = subprocess.Popen(["git", "patch-id", "--stable"], stdin=patches.stdout, stdout=subprocess.PIPE)
    assert patches.stdin and patches.stdout
    patches.stdout.close()
    patches.stdin.write("".join(f"{revision}\n" for revision in revisions).encode())
    patches.stdin.close()
    out = ids.communicate()[0].decode()
    if patches.wait() or ids.returncode:
        raise ProbeError("git could not compute patch ids")
    return {commit: patch for patch, commit in (line.split() for line in out.splitlines())}


def rule_out_applied(repo: Repo, branches: list[str]) -> None:
    """Find the branches with a change the default branch lacks, in one pass, so `applied` need not ask about each.

    `git cherry` walks the default branch again for every branch, which takes many seconds in a
    repository with a hundred of them. This only rules out: equal ids here are not proof, since
    `git patch-id` reads two different binary changes as the same.
    """
    try:
        own = {b: probe(repo.main, "rev-list", "--no-merges", f"{repo.default}..{b}", "--").split() for b in branches}
        own = {branch: commits for branch, commits in own.items() if commits}
        if not own:
            return
        fork = run(["git", "-C", repo.main, "merge-base", "--octopus", repo.default, *own], check=False).stdout.split()
        theirs = set(_patch_ids(repo, [repo.default, *(f"^{base}" for base in fork)]).values())
        ours = _patch_ids(repo, [*own, f"^{repo.default}"])
        for branch, commits in own.items():
            if any(ours.get(commit) not in theirs for commit in commits):
                _NOT_APPLIED.add(_tips(repo, branch))
    except (OSError, ProbeError):
        # Only a shortcut: `applied` still asks git about every branch not ruled out.
        return


def idle_seconds(repo: Repo, entry: Entry) -> int:
    """Seconds since the latest git-metadata activity on the entry: its commit, HEAD and index.

    Working-tree file mtimes are ignored on purpose: they move on every save and say nothing about
    whether the work is idle. A detached worktree's commit is its own, not the primary tip's.
    Raises ProbeError when git cannot name the entry's commit or metadata directory.
    """
    now = int(time.time())
    cwd, ref = head_of(repo, entry)
    stamps: list[int] = []
    commit = probe(cwd, "log", "-1", "--format=%ct", ref, "--").strip()
    if not commit.isdigit():
        raise ProbeError(f"git log -1 --format=%ct {ref} in {cwd} answered {commit!r}, not a commit time")
    stamps.append(int(commit))
    if entry.path:
        git_dir = probe(entry.path, "rev-parse", "--path-format=absolute", "--git-dir").strip()
        for name in ("HEAD", "index"):
            try:
                stamps.append(int(os.stat(os.path.join(git_dir, name)).st_mtime))
            except OSError:
                pass
    return max(0, now - max(stamps))


def inspect_row(repo: Repo, entry: Entry) -> Row:
    """Every listing fact about `entry`, keeping the ones that answered.

    One damaged checkout must not cost the whole listing its other rows, so a probe that raises
    leaves its value unknown and records the reason on the row instead of ending the verb.
    """
    row = Row(name=entry.name, branch=entry.branch, path=entry.path, open=entry.open)

    def asked(question: Callable[[], T]) -> T | None:
        try:
            return question()
        except ProbeError as error:
            row.errors.append(str(error))
            return None

    def ahead_of() -> int:
        cwd, ref = head_of(repo, entry)
        return ahead(repo, ref, cwd)

    def landed_of() -> bool:
        cwd, ref = head_of(repo, entry)
        answer = landed(repo, ref, cwd)
        if answer is None:
            raise ProbeError(f"could not tell whether {ref} is in {repo.default}")
        return answer

    def behind_of() -> int:
        cwd, ref = head_of(repo, entry)
        return behind(repo, ref, cwd)

    row.ahead = asked(ahead_of)
    row.behind = asked(behind_of)
    row.landed = asked(landed_of)
    # A closed worktree has no folder, so there is nothing of it to be dirty.
    row.dirty = asked(lambda: dirty(entry.path or "")) if entry.path else False
    row.wip = asked(lambda: is_wip(repo.main, entry.branch)) if entry.branch else False
    row.idle_seconds = asked(lambda: idle_seconds(repo, entry))
    return row
