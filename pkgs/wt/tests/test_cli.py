#!/usr/bin/env python3
"""CLI-level tests for wt against real temporary git repositories.

Run with `PYTHONPATH=pkgs/wt python3 pkgs/wt/tests/test_cli.py`, or through
`nix build .#wt`, which runs the installed binary through WT_BIN.
"""

from __future__ import annotations

import contextlib
import io
import json
import os
import pty
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

WT_BIN = os.environ.get("WT_BIN")
PKG_ROOT = Path(__file__).resolve().parents[1]
WT_CMD = [WT_BIN] if WT_BIN else [sys.executable, "-m", "wt"]


class Base(unittest.TestCase):
    """A repository with one commit on main, and a worktree root of its own."""

    def setUp(self) -> None:
        self.root = tempfile.mkdtemp(prefix="wt-tests-")
        self.addCleanup(shutil.rmtree, self.root, True)
        self.main = os.path.join(self.root, "repo")
        os.makedirs(self.main)
        self.env = os.environ.copy()
        self.env.update(
            {
                "HOME": self.root,
                "WT_WORKTREE_ROOT": os.path.join(self.root, "trees"),
                "GIT_CONFIG_GLOBAL": os.path.join(self.root, "gitconfig"),
                "GIT_CONFIG_SYSTEM": os.devnull,
                "GIT_AUTHOR_DATE": "2026-01-01T00:00:00Z",
                "GIT_COMMITTER_DATE": "2026-01-01T00:00:00Z",
            }
        )
        Path(self.env["GIT_CONFIG_GLOBAL"]).write_text("")
        if not WT_BIN:
            # The subprocess runs in a fixture repo, so a relative PYTHONPATH breaks.
            self.env["PYTHONPATH"] = str(PKG_ROOT)
        self.git("init", "-q", "-b", "main")
        self.git("config", "user.email", "test@example.com")
        self.git("config", "user.name", "Test")
        self.write("a.txt", "base\n")
        self.commit("base")

    # helpers -----------------------------------------------------------------

    def wt(self, *args: str, cwd: str | None = None, check: bool = True) -> subprocess.CompletedProcess:
        return subprocess.run(
            [*WT_CMD, *args], cwd=cwd or self.main, env=self.env, text=True, capture_output=True, check=check
        )

    def git(self, *args: str, cwd: str | None = None, check: bool = True) -> str:
        return subprocess.run(
            ["git", *args], cwd=cwd or self.main, env=self.env, text=True, capture_output=True, check=check
        ).stdout

    def write(self, name: str, text: str, cwd: str | None = None) -> None:
        Path(cwd or self.main, name).write_text(text)

    def commit(self, message: str, cwd: str | None = None) -> None:
        self.git("add", "-A", cwd=cwd)
        self.git("commit", "-qm", message, cwd=cwd)

    def new(self, name: str, *base: str) -> Path:
        return Path(self.wt("new", name, *base).stdout.strip())

    def feature(self, name: str, filename: str = "b.txt") -> Path:
        path = self.new(name)
        self.write(filename, f"{name}\n", cwd=str(path))
        self.commit(name, cwd=str(path))
        return path

    def entry(self, name: str) -> dict:
        document = json.loads(self.wt("list", "--json").stdout)
        for row in document["repos"][0]["worktrees"]:
            if row["name"] == name:
                return row
        self.fail(f"no worktree {name} in {document}")

    def has_branch(self, branch: str) -> bool:
        return bool(self.git("branch", "--list", branch).strip())

    def current(self, cwd: str | None = None) -> str:
        return self.git("branch", "--show-current", cwd=cwd).strip()

    def sha(self, ref: str) -> str:
        return self.git("rev-parse", ref).strip()

    def subject(self, ref: str = "HEAD", cwd: str | None = None) -> str:
        return self.git("log", "-1", "--format=%s", ref, cwd=cwd).strip()

    def git_dir(self, path: Path) -> Path:
        return Path(self.git("rev-parse", "--absolute-git-dir", cwd=str(path)).strip())

    def corrupt_index(self, path: Path) -> None:
        """Break a worktree's index, as a damaged checkout does: every probe that reads it fails."""
        index = self.git_dir(path) / "index"
        self.assertTrue(index.is_file(), f"no index at {index}")
        index.chmod(0o644)
        index.write_bytes(b"garbage")

    def corrupt_loose_object(self, sha: str) -> None:
        """Break one loose object, as a damaged repository does: commits walked through it fail."""
        loose = Path(self.git("rev-parse", "--absolute-git-dir").strip(), "objects", sha[:2], sha[2:])
        self.assertTrue(loose.is_file(), f"{sha} is not a loose object")
        loose.chmod(0o644)
        loose.write_bytes(b"garbage")

    def other_repo(self, name: str) -> str:
        """A second repository beside the first, with its own commit on main."""
        path = os.path.join(self.root, name)
        os.makedirs(path)
        self.git("init", "-q", "-b", "main", cwd=path)
        self.git("config", "user.email", "test@example.com", cwd=path)
        self.git("config", "user.name", "Test", cwd=path)
        self.write("a.txt", f"{name}\n", cwd=path)
        self.commit(name, cwd=path)
        return path


class Local(Base):
    # interface ---------------------------------------------------------------

    def test_help_lists_exactly_the_verbs(self) -> None:
        usage = self.wt("--help").stdout
        block = usage.split("  <verb>\n", 1)[1].split("\n\n", 1)[0]
        listed = [line.split()[0] for line in block.splitlines()]
        self.assertEqual(sorted(listed), sorted(["new", "land", "promote", "close", "clean", "drop", "list", "cd"]))

    # new, list, cd -----------------------------------------------------------

    def test_new_is_outside_the_checkout_and_round_trips(self) -> None:
        path = self.new("feature")
        self.assertTrue(str(path).startswith(self.env["WT_WORKTREE_ROOT"]))
        self.assertEqual(self.wt("cd", "feature").stdout.strip(), str(path))
        self.assertEqual(self.wt("list", "--name").stdout.split(), ["feature"])
        self.assertEqual(self.wt("new", "feature").stdout.strip(), str(path))

    def test_cd_without_a_name_is_the_primary_checkout(self) -> None:
        path = self.new("feature")
        self.assertEqual(self.wt("cd", cwd=str(path)).stdout.strip(), self.main)
        self.assertEqual(self.wt("cd", "--main", cwd=str(path)).stdout.strip(), self.main)

    def test_new_names_the_folder_of_a_slashed_branch_with_dashes(self) -> None:
        path = self.new("feat/x")
        self.assertEqual(path.name, "feat-x")
        self.assertEqual(self.git("rev-parse", "--abbrev-ref", "HEAD", cwd=str(path)).strip(), "feat/x")
        self.assertEqual(self.wt("cd", "feat/x").stdout.strip(), str(path))

    def test_new_refuses_a_folder_that_holds_another_branch(self) -> None:
        path = self.feature("feat/y")
        self.assertEqual(path.name, "feat-y")
        self.assertEqual(self.wt("new", "feat/y").stdout.strip(), str(path))
        result = self.wt("new", "feat-y", check=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("feat/y", result.stderr)
        self.assertIn("feat-y", result.stderr)
        self.assertEqual(self.git("rev-parse", "--abbrev-ref", "HEAD", cwd=str(path)).strip(), "feat/y")
        self.wt("close", "feat/y")
        self.assertFalse(path.exists())
        result = self.wt("new", "feat-y", check=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("feat/y", result.stderr)
        self.assertFalse(path.exists())
        self.assertEqual(self.new("feat/y"), path)
        self.assertEqual(self.git("rev-parse", "--abbrev-ref", "HEAD", cwd=str(path)).strip(), "feat/y")

    def test_list_json_shows_open_and_closed(self) -> None:
        self.feature("kept")
        self.new("open")
        self.wt("close", "kept")
        rows = {row["name"]: row for row in json.loads(self.wt("list", "--json").stdout)["repos"][0]["worktrees"]}
        self.assertTrue(rows["open"]["open"])
        self.assertFalse(rows["kept"]["open"])
        self.assertIsNone(rows["kept"]["path"])
        self.assertEqual(rows["kept"]["ahead"], 1)
        self.assertEqual(sorted(self.wt("list", "--name").stdout.split()), ["kept", "open"])
        self.assertEqual(self.wt("list", "--name", "--open").stdout.split(), ["open"])

    def test_same_basename_repositories_get_separate_roots(self) -> None:
        other = os.path.join(self.root, "elsewhere", "repo")
        os.makedirs(other)
        self.git("init", "-q", "-b", "main", cwd=other)
        self.git("config", "user.email", "test@example.com", cwd=other)
        self.git("config", "user.name", "Test", cwd=other)
        self.write("a.txt", "other\n", cwd=other)
        self.commit("other", cwd=other)
        first = self.new("feature")
        second = Path(self.wt("new", "feature", cwd=other).stdout.strip())
        self.assertNotEqual(first, second)
        document = json.loads(self.wt("list", "--all", "--json", cwd=self.root).stdout)
        self.assertEqual([len(repo["worktrees"]) for repo in document["repos"]], [1, 1])

    def test_list_leaves_the_metadata_it_reports_untouched(self) -> None:
        path = self.feature("mtime")
        # An edit leaves the index's cached stat stale, so the next `git status` rewrites it: the
        # listing has to read that state, not cause it.
        self.write("b.txt", "edited\n", cwd=str(path))
        old = time.time() - 3 * 3600
        stamps = [self.git_dir(path) / name for name in ("index", "HEAD")]
        for stamp in stamps:
            os.utime(stamp, (old, old))
        row = self.entry("mtime")
        for stamp in stamps:
            self.assertEqual(int(stamp.stat().st_mtime), int(old), f"listing rewrote {stamp}")
        self.assertTrue(row["dirty"])
        # The index and HEAD stamps are what the row reports on, so a reset index would read 0s.
        self.assertGreaterEqual(row["idleSeconds"], 3 * 3600 - 60)
        self.assertLess(row["idleSeconds"], 3 * 3600 + 300)

    def test_list_reads_a_detached_worktrees_own_commits(self) -> None:
        path = self.new("detached")
        self.git("switch", "-q", "--detach", cwd=str(path))
        self.write("b.txt", "detached work\n", cwd=str(path))
        self.commit("detached work", cwd=str(path))
        # The primary checkout moves on: its tip is no answer for this worktree.
        self.write("a.txt", "moved on\n")
        self.commit("moved on")
        old = time.time() - 3 * 3600
        for name in ("index", "HEAD"):
            os.utime(self.git_dir(path) / name, (old, old))
        row = self.entry("detached")
        self.assertTrue(row["open"])
        self.assertEqual(row["branch"], "")
        self.assertEqual(row["ahead"], 1)
        self.assertGreaterEqual(row["idleSeconds"], 3 * 3600)
        self.assertLess(row["idleSeconds"], 4 * 3600)

    def test_a_deleted_folder_lists_as_closed_and_new_recreates_it(self) -> None:
        path = self.feature("gone")
        shutil.rmtree(path)
        listed = self.wt("list", "--json", check=False)
        self.assertEqual(listed.returncode, 0, listed.stderr)
        row = {row["name"]: row for row in json.loads(listed.stdout)["repos"][0]["worktrees"]}["gone"]
        self.assertFalse(row["open"])
        self.assertIsNone(row["path"])
        self.assertEqual(self.wt("list", "--name").stdout.split(), ["gone"])
        reopened = self.new("gone")
        self.assertEqual(reopened, path)
        self.assertEqual(Path(reopened, "b.txt").read_text(), "gone\n")
        self.assertEqual(self.git("rev-parse", "--abbrev-ref", "HEAD", cwd=str(reopened)).strip(), "gone")
        self.assertTrue(self.entry("gone")["open"])
        self.assertNotIn("prunable", self.git("worktree", "list", "--porcelain"))

    def test_a_detached_registration_whose_folder_is_gone_keeps_its_own_commit(self) -> None:
        """Detached and stale at once: the row must read the commit git recorded, not the primary HEAD."""
        path = self.new("detached")
        self.git("switch", "-q", "--detach", cwd=str(path))
        self.write("b.txt", "detached work\n", cwd=str(path))
        self.commit("detached work", cwd=str(path))
        sha = self.git("rev-parse", "HEAD", cwd=str(path)).strip()
        shutil.rmtree(path)
        listed = self.wt("list", "--json", check=False)
        self.assertEqual(listed.returncode, 0, listed.stderr)
        row = {row["name"]: row for row in json.loads(listed.stdout)["repos"][0]["worktrees"]}["detached"]
        self.assertFalse(row["open"])
        self.assertIsNone(row["path"])
        self.assertEqual(row["branch"], "")
        self.assertEqual(row["ahead"], 1)
        self.assertFalse(row["landed"])
        self.assertIsNone(row["error"])
        dropped = self.wt("drop", "detached")
        self.assertIn(f"git branch recovered/detached {sha}", dropped.stderr)
        self.assertNotIn("prunable", self.git("worktree", "list", "--porcelain"))

    def test_new_refuses_a_registration_with_no_branch_and_keeps_it(self) -> None:
        path = self.new("gone")
        self.git("switch", "-q", "--detach", cwd=str(path))
        sha = self.git("rev-parse", "HEAD", cwd=str(path)).strip()
        shutil.rmtree(path)
        refused = self.wt("new", "gone", check=False)
        self.assertNotEqual(refused.returncode, 0)
        self.assertIn(sha, refused.stderr)
        self.assertFalse(path.exists())
        # The registration is what still names the commit: pruning it here would lose it.
        self.assertIn("prunable", self.git("worktree", "list", "--porcelain"))

    def test_list_all_reports_a_root_whose_repository_is_gone(self) -> None:
        self.feature("healthy")
        other = self.other_repo("vanished")
        self.wt("new", "parked", cwd=other)
        shutil.rmtree(Path(other, ".git"))
        result = self.wt("list", "--all", "--json", cwd=self.root, check=False)
        self.assertEqual(result.returncode, 1, result.stderr)
        document = json.loads(result.stdout)
        repos = {repo["name"]: repo for repo in document["repos"]}
        self.assertEqual([row["name"] for row in repos["repo"]["worktrees"]], ["healthy"])
        self.assertIsNone(repos["vanished"]["main"])
        self.assertEqual(repos["vanished"]["worktrees"], [])
        self.assertIn("vanished", repos["vanished"]["error"])
        self.assertIn("vanished", result.stderr)

    def test_list_creates_nothing_in_the_worktree_root(self) -> None:
        root = Path(self.root, "trees")
        self.assertEqual(self.wt("list").returncode, 0)
        self.assertFalse(root.exists(), "listing created the worktree root")
        self.assertEqual(self.wt("list", "--all").returncode, 0)
        self.assertFalse(root.exists(), "listing created a root entry to discover")

    # list: inspection errors -------------------------------------------------
    def test_list_all_json_keeps_a_healthy_repository_beside_a_broken_one(self) -> None:
        self.feature("healthy")
        other = self.other_repo("broken")
        hurt = Path(self.wt("new", "hurt", cwd=other).stdout.strip())
        self.corrupt_index(hurt)
        result = self.wt("list", "--all", "--json", cwd=self.root, check=False)
        self.assertEqual(result.returncode, 1, result.stderr)
        document = json.loads(result.stdout)
        self.assertEqual(document["version"], 4)
        repos = {repo["name"]: repo for repo in document["repos"]}
        self.assertEqual(sorted(repos), ["broken", "repo"])
        healthy = repos["repo"]
        self.assertIsNone(healthy["error"])
        self.assertEqual(
            [(row["name"], row["dirty"], row["error"]) for row in healthy["worktrees"]],
            [("healthy", False, None)],
        )
        broken = repos["broken"]["worktrees"]
        self.assertEqual([row["name"] for row in broken], ["hurt"])
        self.assertTrue(broken[0]["open"])
        self.assertIsNone(broken[0]["dirty"])
        self.assertTrue(broken[0]["error"])
        self.assertIn("hurt", result.stderr)

    def test_list_marks_an_unknown_value_and_exits_1_for_one_broken_repository(self) -> None:
        path = self.feature("hurt")
        self.corrupt_index(path)
        table = self.wt("list", check=False)
        self.assertEqual(table.returncode, 1, table.stderr)
        cells = [line.split() for line in table.stdout.splitlines()]
        header, row = cells[0], cells[1]
        # The broken row's own DIRTY cell says the value is unknown, not that the tree is clean.
        self.assertEqual(row[header.index("DIRTY")], "?")
        self.assertEqual(row[header.index("NAME")], "hurt")
        answer = self.wt("list", "--json", check=False)
        self.assertEqual(answer.returncode, 1, answer.stderr)
        row = json.loads(answer.stdout)["repos"][0]["worktrees"][0]
        self.assertEqual(row["name"], "hurt")
        self.assertIsNone(row["dirty"])
        self.assertIsNotNone(row["error"])

    def test_list_json_reports_no_errors_when_everything_was_inspected(self) -> None:
        self.feature("kept")
        self.new("open")
        self.wt("close", "kept")
        result = self.wt("list", "--json")
        self.assertEqual(result.returncode, 0, result.stderr)
        document = json.loads(result.stdout)
        self.assertEqual(document["version"], 4)
        self.assertIsNone(document["repos"][0]["error"])
        rows = document["repos"][0]["worktrees"]
        self.assertEqual(sorted(row["name"] for row in rows), ["kept", "open"])
        for row in rows:
            self.assertIsNone(row["error"], row)
            for key in ("ahead", "landed", "dirty", "wip", "idleSeconds"):
                self.assertIsNotNone(row[key], f"{row['name']}.{key}")

    def test_list_all_names_a_repository_it_cannot_identify(self) -> None:
        self.feature("healthy")
        other = self.other_repo("unreadable")
        self.wt("new", "parked", cwd=other)
        # A half-written config is what a damaged .git looks like: git cannot name its worktrees.
        Path(other, ".git", "config").write_text("[core\n")
        result = self.wt("list", "--all", "--json", cwd=self.root, check=False)
        self.assertEqual(result.returncode, 1, result.stderr)
        document = json.loads(result.stdout)
        self.assertEqual(document["version"], 4)
        repos = {repo["name"]: repo for repo in document["repos"]}
        self.assertEqual(sorted(repos), ["repo", "unreadable"])
        self.assertEqual([row["name"] for row in repos["repo"]["worktrees"]], ["healthy"])
        self.assertEqual(repos["unreadable"]["worktrees"], [])
        self.assertIsNone(repos["unreadable"]["main"])
        self.assertIn("config", repos["unreadable"]["error"])

    def test_list_json_counts_commits_behind_the_default(self) -> None:
        self.feature("work")
        self.write("c.txt", "main moved\n")
        self.commit("main moved")
        row = self.entry("work")
        self.assertEqual((row["ahead"], row["behind"]), (1, 1))

    # clean -------------------------------------------------------------------

    def test_clean_without_a_terminal_lists_and_removes_nothing(self) -> None:
        tidy = self.feature("tidy")
        messy = self.feature("messy")
        self.write("b.txt", "edited\n", cwd=str(messy))
        result = self.wt("clean")
        self.assertIn("tidy", result.stdout)
        self.assertIn("+1 -0", result.stdout)
        self.assertNotIn("messy", result.stdout)
        self.assertIn("messy: uncommitted changes", result.stderr)
        self.assertTrue(tidy.exists() and messy.exists())

    def test_clean_says_which_branches_go_with_the_folder(self) -> None:
        # The picker ticks exactly these, so the listing must name them: nothing of it is left behind.
        self.feature("tidy")
        self.new("empty")
        lines = self.wt("clean", "--dry-run").stdout.splitlines()
        self.assertIn("BRANCH AFTER", lines[0])
        rows = {line.split()[0]: line for line in lines[1:]}
        self.assertIn("deleted", rows["empty"])
        self.assertIn("kept", rows["tidy"])

    def test_clean_yes_closes_only_what_holds_nothing_uncommitted(self) -> None:
        tidy = self.feature("tidy")
        empty = self.new("empty")
        messy = self.feature("messy")
        self.write("untracked.txt", "new\n", cwd=str(messy))
        self.wt("clean", "--yes")
        self.assertFalse(tidy.exists())
        self.assertFalse(empty.exists())
        self.assertTrue(messy.exists())
        # Unlanded commits keep the branch for `wt new`; a branch with nothing of its own goes.
        self.assertTrue(self.has_branch("tidy"))
        self.assertFalse(self.has_branch("empty"))
        self.assertTrue(Path(messy, "untracked.txt").exists())

    def test_clean_leaves_the_worktree_it_runs_in(self) -> None:
        here = self.feature("here")
        result = self.wt("clean", "--yes", cwd=str(here))
        self.assertTrue(here.exists())
        self.assertIn("here: you are in it", result.stderr)

    def test_clean_outside_a_repository_covers_every_repository(self) -> None:
        tidy = self.feature("tidy")
        result = self.wt("clean", "--dry-run", cwd=self.root)
        self.assertIn("repo", result.stdout.splitlines()[1])
        self.assertIn("tidy", result.stdout)
        self.assertTrue(tidy.exists())

    def test_clean_finished_closes_only_worktrees_whose_work_landed(self) -> None:
        landed = self.feature("landed")
        picked = self.feature("picked", "picked.txt")
        unlanded = self.feature("unlanded", "unlanded.txt")
        fresh = self.new("fresh")
        self.git("merge", "-q", "--ff-only", "landed")
        self.pick_onto_main("picked")
        listed = self.wt("clean", "--finished").stdout
        self.assertEqual([line.split()[0] for line in listed.splitlines()[1:]], ["landed", "picked"])
        result = self.wt("clean", "--finished", "--yes")
        self.assertEqual([p.exists() for p in (landed, picked, unlanded, fresh)], [False, False, True, True])
        self.assertIn("fresh: nothing was committed in it yet", result.stderr)

    def test_clean_yes_never_drops_a_closed_worktree(self) -> None:
        self.feature("old")
        self.wt("close", "old")
        for args in (["--yes"], ["--finished", "--yes"], []):
            result = self.wt("clean", *args)
            self.assertNotIn("old", result.stdout + result.stderr)
        self.assertTrue(self.has_branch("old"))

    def pick(self, keys: str) -> str:
        """Run `wt clean` in a terminal, press `keys` once the checklist shows, and return stderr."""
        terminal, inner = pty.openpty()
        screen = b""
        env = {**self.env, "TERM": "xterm-256color", "PROMPT_TOOLKIT_NO_CPR": "1"}
        with subprocess.Popen(
            [*WT_CMD, "clean"], cwd=self.main, env=env, stdin=inner, stdout=inner, stderr=subprocess.PIPE, text=True
        ) as picker:
            os.close(inner)
            pressed = False
            # Reading ends with an error once the picker, the last holder of the other end, exits.
            with contextlib.suppress(OSError):
                while chunk := os.read(terminal, 65536):
                    screen += chunk
                    if not pressed and b"cancel" in screen:
                        pressed = True
                        os.write(terminal, keys.encode())
            os.close(terminal)
            assert picker.stderr
            stderr = picker.stderr.read()
        self.assertEqual(picker.returncode, 0, stderr)
        self.screen = screen.decode(errors="replace")
        return stderr

    def closed_and_open(self) -> tuple[str, Path]:
        self.feature("old")
        self.wt("close", "old")
        return self.sha("old"), self.feature("work", "work.txt")

    def test_clean_picker_drops_a_ticked_closed_worktree(self) -> None:
        tip, work = self.closed_and_open()
        # The open one comes first; the closed one is below it.
        stderr = self.pick("j \r")
        self.assertFalse(self.has_branch("old"))
        self.assertIn(f"git branch old {tip}", stderr)
        self.assertTrue(work.exists())
        self.assertEqual(self.wt("list", "--name").stdout.split(), ["work"])

    def test_clean_picker_selects_no_closed_worktree_with_its_bulk_keys(self) -> None:
        for keys in ("a\r", "i\r"):
            _, work = self.closed_and_open()
            self.pick(keys)
            self.assertFalse(work.exists())
            self.assertTrue(self.has_branch("old"))
            self.git("branch", "-D", "old", "work")

    # close -------------------------------------------------------------------

    def test_close_and_drop_take_several_names_and_go_on_past_a_refusal(self) -> None:
        for verb in ("close", "drop"):
            names = f"{verb}-one", f"{verb}-two"
            one, two = (self.feature(name, name) for name in names)
            result = self.wt(verb, names[0], "missing", names[1], check=False)
            self.assertEqual(result.returncode, 1)
            self.assertIn("no worktree named 'missing'", result.stderr)
            self.assertFalse(one.exists() or two.exists())
            self.assertEqual([self.has_branch(name) for name in names], [verb == "close"] * 2)

    def test_close_commits_the_dirty_tree_and_new_brings_it_back(self) -> None:
        path = self.feature("work")
        self.write("b.txt", "edited\n", cwd=str(path))
        self.write("untracked.txt", "fresh\n", cwd=str(path))
        self.wt("close", "work")
        self.assertFalse(path.exists())
        self.assertIn("Wt-Wip: 1", self.git("log", "-1", "--format=%B", "work"))
        self.assertEqual(self.entry("work")["wip"], True)
        reopened = self.new("work")
        self.assertEqual(reopened, path)
        self.assertEqual(Path(path, "b.txt").read_text(), "edited\n")
        self.assertEqual(Path(path, "untracked.txt").read_text(), "fresh\n")
        self.assertEqual(self.subject(cwd=str(path)), "work")

    def test_close_commits_untracked_work_that_status_configuration_hides(self) -> None:
        self.git("config", "status.showUntrackedFiles", "no")
        path = self.new("hidden")
        self.write("fresh.txt", "fresh\n", cwd=str(path))
        self.wt("close", "hidden")
        self.assertFalse(path.exists())
        self.assertIn("fresh.txt", self.git("ls-tree", "-r", "--name-only", "hidden", check=False))
        self.assertEqual(self.git("show", "hidden:fresh.txt", check=False), "fresh\n")

    def test_close_aborts_when_the_index_cannot_be_read(self) -> None:
        path = self.feature("broken")
        self.write("b.txt", "edited\n", cwd=str(path))
        self.corrupt_index(path)
        result = self.wt("close", "broken", check=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("broken", result.stderr)
        self.assertTrue(path.exists())
        self.assertTrue(self.has_branch("broken"))
        self.assertEqual(Path(path, "b.txt").read_text(), "edited\n")

    def test_close_of_a_clean_worktree_succeeds(self) -> None:
        path = self.feature("clean")
        result = self.wt("close", "clean", check=False)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(path.exists())
        self.assertTrue(self.has_branch("clean"))

    def test_close_reopens_on_the_branch_it_was_closed_on(self) -> None:
        path = self.new("stacked")
        self.git("switch", "-qc", "layer-two", cwd=str(path))
        self.write("c.txt", "two\n", cwd=str(path))
        self.commit("two", cwd=str(path))
        self.wt("close", "stacked")
        self.new("stacked")
        self.assertEqual(self.git("rev-parse", "--abbrev-ref", "HEAD", cwd=str(path)).strip(), "layer-two")

    def test_close_ignores_commit_signing(self) -> None:
        path = self.new("signed")
        self.git("config", "commit.gpgsign", "true")
        self.git("config", "gpg.program", "false")
        self.write("b.txt", "work\n", cwd=str(path))
        self.wt("close", "signed")
        self.assertFalse(path.exists())
        self.assertTrue(self.entry("signed")["wip"])

    def test_close_deletes_a_branch_whose_work_landed(self) -> None:
        path = self.feature("done")
        self.git("merge", "-q", "--ff-only", "done")
        self.wt("close", "done")
        self.assertFalse(path.exists())
        self.assertFalse(self.has_branch("done"))
        self.assertEqual(self.wt("list", "--name").stdout.split(), [])

    def pick_onto_main(self, *refs: str) -> None:
        """Cherry-pick `refs` onto main after another commit, so the copies get ids of their own."""
        self.write("moved.txt", "on\n")
        self.commit("moved on")
        self.git("cherry-pick", *refs)

    def test_close_deletes_a_branch_whose_commits_were_cherry_picked(self) -> None:
        self.feature("picked")
        tip = self.sha("picked")
        self.pick_onto_main("picked")
        closed = self.wt("close", "picked")
        self.assertFalse(self.has_branch("picked"))
        self.assertIn(f"deleted picked at {tip}: its changes are in main as other commits", closed.stderr)

    def test_close_keeps_a_branch_with_one_commit_not_picked(self) -> None:
        path = self.feature("half")
        self.write("c.txt", "more\n", cwd=str(path))
        self.commit("more", cwd=str(path))
        self.pick_onto_main("half~1")
        self.wt("close", "half")
        self.assertTrue(self.has_branch("half"))

    def test_close_keeps_a_picked_branch_that_has_a_merge(self) -> None:
        # `git cherry` says nothing about a merge commit, which may hold changes of its own.
        path = self.feature("merged")
        self.write("m.txt", "main\n")
        self.commit("main's")
        self.git("merge", "-q", "--no-commit", "main", cwd=str(path))
        self.write("own.txt", "only in the merge\n", cwd=str(path))
        self.commit("merge main", cwd=str(path))
        self.git("cherry-pick", "merged~1")
        self.wt("close", "merged")
        self.assertTrue(self.has_branch("merged"))

    def test_clean_sweeps_picked_branches_and_keeps_the_rest(self) -> None:
        for name in ("one", "two", "own"):
            self.feature(name, f"{name}.txt")
            self.wt("close", name)
        self.feature("open-picked", "open.txt")
        self.pick_onto_main("one", "two", "open-picked")
        self.wt("clean", "--yes")
        self.assertEqual(self.git("branch", "--format=%(refname:short)").split(), ["main", "own"])

    def test_clean_keeps_a_binary_change_that_only_looks_like_one_on_main(self) -> None:
        # `git patch-id` hashes both as the same "Binary files differ" line.
        path = self.new("binary")
        Path(path, "x.bin").write_bytes(b"\0ours")
        self.commit("binary", cwd=str(path))
        self.wt("close", "binary")
        Path(self.main, "x.bin").write_bytes(b"\0theirs")
        self.commit("binary")
        self.wt("clean", "--yes")
        self.assertTrue(self.has_branch("binary"))

    def test_close_leaves_the_finished_branch_of_another_closed_worktree(self) -> None:
        self.feature("old")
        self.wt("close", "old")
        self.git("merge", "-q", "--ff-only", "old")
        self.feature("mine")
        closed = self.wt("close", "mine")
        self.assertTrue(self.has_branch("old"))
        self.assertNotIn("old", closed.stderr)
        self.assertFalse(self.entry("old")["open"])

    def test_clean_deletes_the_finished_branch_of_a_closed_worktree_and_prints_its_tip(self) -> None:
        self.feature("old")
        self.wt("close", "old")
        tip = self.git("rev-parse", "old").strip()
        self.git("merge", "-q", "--ff-only", "old")
        self.feature("pending")
        self.wt("close", "pending")
        cleaned = self.wt("clean", "--yes")
        self.assertFalse(self.has_branch("old"))
        self.assertIn(tip, cleaned.stderr)
        self.assertTrue(self.has_branch("pending"))
        self.assertEqual(self.wt("list", "--name").stdout.split(), ["pending"])

    def test_clean_without_yes_only_lists_the_finished_branch_of_a_closed_worktree(self) -> None:
        self.feature("old")
        self.wt("close", "old")
        tip = self.git("rev-parse", "old").strip()
        self.git("merge", "-q", "--ff-only", "old")
        listed = self.wt("clean")
        self.assertTrue(self.has_branch("old"))
        self.assertIn(f"would delete old at {tip}", listed.stderr)
        self.assertIn("--yes", listed.stderr)

    def test_clean_dry_run_only_lists_the_finished_branch_of_a_closed_worktree(self) -> None:
        self.feature("old")
        self.wt("close", "old")
        tip = self.git("rev-parse", "old").strip()
        self.git("merge", "-q", "--ff-only", "old")
        listed = self.wt("clean", "--dry-run")
        self.assertTrue(self.has_branch("old"))
        self.assertIn(f"would delete old at {tip}", listed.stderr)

    def test_clean_dry_run_with_yes_deletes_and_closes_nothing(self) -> None:
        self.feature("old")
        self.wt("close", "old")
        self.git("merge", "-q", "--ff-only", "old")
        open_path = self.new("idle")
        self.wt("clean", "--dry-run", "--yes")
        self.assertTrue(self.has_branch("old"))
        self.assertTrue(open_path.is_dir())
        self.assertTrue(self.entry("idle")["open"])

    def two_closed_with_x_checked_out(self) -> None:
        for name in ("x", "y"):
            self.feature(name, f"{name}.txt")
            self.wt("close", name)
        self.git("merge", "-q", "--no-edit", "x")
        self.git("merge", "-q", "--no-edit", "y")
        self.git("switch", "-q", "x")

    def test_clean_keeps_a_branch_git_refuses_to_delete_and_sweeps_the_rest(self) -> None:
        self.two_closed_with_x_checked_out()
        cleaned = self.wt("clean", "--yes", check=False)
        self.assertFalse(self.has_branch("y"))
        self.assertTrue(self.has_branch("x"))
        self.assertIn("kept x", cleaned.stderr)
        self.assertIn("checked out", cleaned.stderr)
        self.assertNotEqual(cleaned.returncode, 0)

    def test_clean_listing_names_a_checked_out_branch_as_kept(self) -> None:
        self.two_closed_with_x_checked_out()
        listed = self.wt("clean", "--dry-run")
        self.assertIn("kept x", listed.stderr)
        self.assertNotIn("would delete x", listed.stderr)
        self.assertIn("would delete y", listed.stderr)
        self.assertTrue(self.has_branch("y"))

    def test_close_deletes_a_branch_with_no_commits(self) -> None:
        self.new("empty")
        self.wt("close", "empty")
        self.assertFalse(self.has_branch("empty"))

    def test_close_refuses_a_detached_commit_nothing_else_points_to(self) -> None:
        path = self.new("loose")
        self.git("switch", "-q", "--detach", cwd=str(path))
        self.write("b.txt", "detached work\n", cwd=str(path))
        self.commit("detached work", cwd=str(path))
        sha = self.git("rev-parse", "HEAD", cwd=str(path)).strip()
        closed = self.wt("close", "loose", check=False)
        self.assertNotEqual(closed.returncode, 0)
        self.assertIn("nothing else points to", closed.stderr)
        self.assertTrue(path.exists())
        self.assertEqual(self.git("cat-file", "-t", sha).strip(), "commit")
        dropped = self.wt("drop", "loose", check=False)
        self.assertNotEqual(dropped.returncode, 0)
        self.assertTrue(path.exists())

    def test_close_takes_a_detached_worktree_a_tag_still_names(self) -> None:
        path = self.new("tagged")
        self.git("switch", "-q", "--detach", cwd=str(path))
        self.write("b.txt", "tagged work\n", cwd=str(path))
        self.commit("tagged work", cwd=str(path))
        self.git("tag", "keep", "HEAD", cwd=str(path))
        self.git("branch", "-q", "-D", "tagged")
        self.wt("close", "tagged")
        self.assertFalse(path.exists())
        self.assertEqual(self.git("log", "-1", "--format=%s", "keep").strip(), "tagged work")

    def test_close_takes_a_detached_worktree_a_remote_ref_still_names(self) -> None:
        path = self.feature("moved")
        self.git("update-ref", "refs/remotes/origin/moved", "HEAD", cwd=str(path))
        self.git("switch", "-q", "--detach", "origin/moved", cwd=str(path))
        self.wt("close", "moved")
        self.assertFalse(path.exists())
        self.assertEqual(self.subject("origin/moved"), "moved")

    def test_new_leaves_another_stale_registration_alone(self) -> None:
        loose = self.new("loose")
        self.git("switch", "-q", "--detach", cwd=str(loose))
        self.write("b.txt", "detached work\n", cwd=str(loose))
        self.commit("precious", cwd=str(loose))
        sha = self.git("rev-parse", "HEAD", cwd=str(loose)).strip()
        shutil.rmtree(loose)
        kept = self.new("kept")
        shutil.rmtree(kept)
        self.new("kept")
        # The detached registration is the only thing naming its commit: prune only what blocks.
        self.assertEqual(self.git("cat-file", "-t", sha).strip(), "commit")
        self.assertIn("prunable", self.git("worktree", "list", "--porcelain"))

    def test_close_leaves_another_stale_registration_alone(self) -> None:
        loose = self.new("loose")
        self.git("switch", "-q", "--detach", cwd=str(loose))
        self.write("b.txt", "detached work\n", cwd=str(loose))
        self.commit("precious", cwd=str(loose))
        sha = self.git("rev-parse", "HEAD", cwd=str(loose)).strip()
        shutil.rmtree(loose)
        closed = self.feature("closing")
        self.wt("close", "closing")
        self.assertFalse(closed.exists())
        self.assertEqual(self.git("cat-file", "-t", sha).strip(), "commit")
        self.assertIn("prunable", self.git("worktree", "list", "--porcelain"))

    def test_drop_leaves_another_stale_registration_alone(self) -> None:
        loose = self.new("loose")
        self.git("switch", "-q", "--detach", cwd=str(loose))
        self.write("b.txt", "detached work\n", cwd=str(loose))
        self.commit("precious", cwd=str(loose))
        sha = self.git("rev-parse", "HEAD", cwd=str(loose)).strip()
        shutil.rmtree(loose)
        self.feature("dropped")
        self.wt("drop", "dropped")
        self.assertFalse(self.has_branch("dropped"))
        self.assertEqual(self.git("cat-file", "-t", sha).strip(), "commit")
        self.assertIn("prunable", self.git("worktree", "list", "--porcelain"))

    def test_close_settles_a_branch_a_deleted_folder_still_claims(self) -> None:
        gone = self.new("gone")
        shutil.rmtree(gone)
        self.feature("closing")
        closed = self.wt("close", "closing", check=False)
        self.assertEqual(closed.returncode, 0, closed.stderr)
        self.assertTrue(self.has_branch("gone"))
        # The stale registration on a landed branch is repaired by the sweep, which reports it.
        cleaned = self.wt("clean", "--yes", check=False)
        self.assertEqual(cleaned.returncode, 0, cleaned.stderr)
        self.assertFalse(self.has_branch("gone"))
        self.assertIn("deleted gone", cleaned.stderr)

    def test_new_names_the_unlock_command_for_a_locked_registration(self) -> None:
        gone = self.new("gone")
        self.git("worktree", "lock", str(gone))
        shutil.rmtree(gone)
        refused = self.wt("new", "gone", check=False)
        self.assertNotEqual(refused.returncode, 0)
        self.assertIn("worktree unlock", refused.stderr)
        self.assertFalse(gone.exists())

    def test_close_keeps_a_branch_a_locked_registration_claims(self) -> None:
        gone = self.new("gone")
        self.git("worktree", "lock", str(gone))
        shutil.rmtree(gone)
        self.feature("closing")
        closed = self.wt("close", "closing", check=False)
        self.assertEqual(closed.returncode, 0, closed.stderr)
        cleaned = self.wt("clean", "--yes", check=False)
        self.assertEqual(cleaned.returncode, 0, cleaned.stderr)
        self.assertTrue(self.has_branch("gone"))
        self.assertIn("worktree unlock", cleaned.stderr)

    def test_drop_keeps_a_branch_a_locked_registration_claims(self) -> None:
        gone = self.new("gone")
        self.git("worktree", "lock", str(gone))
        shutil.rmtree(gone)
        dropped = self.wt("drop", "gone", check=False)
        self.assertEqual(dropped.returncode, 0, dropped.stderr)
        self.assertTrue(self.has_branch("gone"))
        self.assertIn("worktree unlock", dropped.stderr)

    def test_close_keeps_unlanded_work(self) -> None:
        self.feature("unlanded")
        self.wt("close", "unlanded")
        self.assertTrue(self.has_branch("unlanded"))
        self.assertFalse(self.entry("unlanded")["open"])

    def test_close_refuses_mid_rebase(self) -> None:
        path = self.new("conflict")
        self.write("a.txt", "theirs\n", cwd=str(path))
        self.commit("theirs", cwd=str(path))
        self.write("a.txt", "ours\n")
        self.commit("ours")
        self.git("rebase", "main", cwd=str(path), check=False)
        result = self.wt("close", "conflict", check=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("rebase", result.stderr)
        self.assertTrue(path.exists())

    def test_close_commits_late_edits_as_a_wip_commit(self) -> None:
        path = self.feature("late")
        self.write("b.txt", "late edit\n", cwd=str(path))
        self.wt("close", "late")
        self.assertFalse(path.exists())
        self.assertTrue(self.entry("late")["wip"])

    def test_close_refuses_the_folder_it_runs_in(self) -> None:
        path = self.new("self")
        result = self.wt("close", cwd=str(path), check=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("cd out of it first", result.stderr)
        self.assertTrue(path.exists())

    def test_close_takes_a_path_from_outside_any_checkout(self) -> None:
        path = self.new("by-path")
        self.wt("close", str(path), cwd=self.root)
        self.assertFalse(path.exists())

    # drop --------------------------------------------------------------------

    # promote ------------------------------------------------------------------

    def test_promote_moves_the_branch_and_removes_the_worktree(self) -> None:
        path = self.feature("feat/up")
        result = self.wt("promote", "feat/up")
        self.assertIn("was on main", result.stderr)
        self.assertFalse(path.exists())
        self.assertEqual(self.current(), "feat/up")
        self.assertEqual(self.subject(), "feat/up")
        self.assertEqual(self.git("status", "--porcelain"), "")
        self.assertEqual(self.wt("list", "--name").stdout, "")
        self.wt("land")
        self.assertEqual(self.current(), "main")
        self.assertEqual(self.subject(), "feat/up")
        self.assertFalse(self.has_branch("feat/up"))

    def test_promote_keeps_a_branch_with_no_commits(self) -> None:
        self.new("fresh")
        self.wt("promote", "fresh")
        self.assertEqual(self.current(), "fresh")

    def test_promote_moves_uncommitted_changes_along(self) -> None:
        path = self.feature("busy")
        self.write("a.txt", "edited\n", cwd=str(path))
        self.write("new.txt", "untracked\n", cwd=str(path))
        self.wt("promote", "busy")
        self.assertFalse(path.exists())
        self.assertEqual(self.subject(), "busy")
        self.assertEqual(self.git("status", "--porcelain").splitlines(), [" M a.txt", "?? new.txt"])

    def test_promote_takes_a_closed_worktree(self) -> None:
        path = self.feature("shut")
        self.write("new.txt", "untracked\n", cwd=str(path))
        self.wt("close", "shut")
        self.wt("promote", "shut")
        self.assertEqual(self.subject(), "shut")
        self.assertEqual(self.git("status", "--porcelain").strip(), "?? new.txt")
        self.assertEqual(self.wt("list", "--name").stdout, "")

    def test_promote_leaves_unrelated_changes_in_the_primary_checkout(self) -> None:
        self.feature("up")
        self.write("a.txt", "someone else's\n")
        self.wt("promote", "up")
        self.assertEqual(self.current(), "up")
        self.assertEqual(self.git("status", "--porcelain").strip(), "M a.txt")

    def assert_promote_refused(self, path: Path, reason: str, cwd: str | None = None) -> None:
        status = self.git("status", "--porcelain", cwd=str(path))
        result = self.wt("promote", path.name, cwd=cwd, check=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(reason, result.stderr)
        self.assertEqual(self.current(cwd=str(path)), path.name)
        self.assertEqual(self.git("status", "--porcelain", cwd=str(path)), status)
        self.assertEqual(self.current(), "main")

    def test_promote_refuses_to_overwrite_changes_in_the_primary_checkout(self) -> None:
        path = self.feature("up")
        self.write("b.txt", "someone else's\n")
        self.assert_promote_refused(path, "uncommitted changes to b.txt")
        self.assertEqual(Path(self.main, "b.txt").read_text(), "someone else's\n")

    def test_promote_refuses_to_mix_uncommitted_changes(self) -> None:
        path = self.feature("up")
        self.write("new.txt", "mine\n", cwd=str(path))
        self.write("a.txt", "someone else's\n")
        self.assert_promote_refused(path, "would mix")

    def test_promote_refuses_the_folder_it_runs_in(self) -> None:
        path = self.feature("up")
        self.assert_promote_refused(path, "you are inside", cwd=str(path))

    def test_promote_refuses_a_primary_checkout_mid_merge(self) -> None:
        path = self.feature("up")
        Path(self.main, ".git", "MERGE_HEAD").write_text(self.git("rev-parse", "up"))
        self.assert_promote_refused(path, "middle of a merge")

    def test_promote_reopens_when_the_switch_fails(self) -> None:
        path = self.feature("up")
        lock = Path(self.main, ".git", "index.lock")
        lock.write_text("")
        result = self.wt("promote", "up", check=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("'wt new up' reopens", result.stderr)
        lock.unlink()
        self.assertEqual(self.new("up"), path)
        self.assertEqual(self.subject(cwd=str(path)), "up")

    def test_drop_deletes_unlanded_work_and_prints_its_way_back(self) -> None:
        path = self.feature("doomed")
        self.write("b.txt", "uncommitted\n", cwd=str(path))
        stderr = self.wt("drop", "doomed").stderr
        self.assertFalse(path.exists())
        self.assertFalse(self.has_branch("doomed"))
        restore = stderr.split("restore with: ", 1)[1].split()
        self.git(*restore[1:])
        self.assertEqual(self.git("show", "doomed:b.txt"), "uncommitted\n")

    def test_drop_keeps_untracked_work_that_status_configuration_hides(self) -> None:
        self.git("config", "status.showUntrackedFiles", "no")
        path = self.new("hidden")
        self.write("fresh.txt", "fresh\n", cwd=str(path))
        stderr = self.wt("drop", "hidden").stderr
        self.assertFalse(path.exists())
        restore = stderr.split("restore with: ", 1)[1].split()
        self.git(*restore[1:])
        self.assertEqual(self.git("show", "hidden:fresh.txt", check=False), "fresh\n")

    def test_drop_removes_the_branch_of_a_deleted_folder(self) -> None:
        path = self.feature("vanished")
        shutil.rmtree(path)
        result = self.wt("drop", "vanished", check=False)
        self.assertEqual(result.returncode, 0, result.stderr)
        stderr = result.stderr
        self.assertFalse(self.has_branch("vanished"))
        restore = stderr.split("restore with: ", 1)[1].split()
        self.git(*restore[1:])
        self.assertEqual(self.git("show", "vanished:b.txt"), "vanished\n")
        self.assertNotIn("prunable", self.git("worktree", "list", "--porcelain"))

    def test_drop_aborts_when_the_index_cannot_be_read(self) -> None:
        path = self.feature("hurt")
        self.write("b.txt", "edited\n", cwd=str(path))
        self.corrupt_index(path)
        result = self.wt("drop", "hurt", check=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("could not inspect", result.stderr)
        self.assertTrue(path.exists())
        self.assertTrue(self.has_branch("hurt"))
        self.assertEqual(Path(path, "b.txt").read_text(), "edited\n")

    # land --------------------------------------------------------------------

    def test_land_fast_forwards_main_and_closes(self) -> None:
        path = self.feature("land-me")
        self.wt("land", "land-me")
        self.assertEqual(self.subject("main"), "land-me")
        self.assertFalse(path.exists())
        self.assertFalse(self.has_branch("land-me"))

    def test_land_from_inside_keeps_the_folder_open(self) -> None:
        path = self.feature("inside")
        self.wt("land", cwd=str(path))
        self.assertEqual(self.subject("main"), "inside")
        self.assertTrue(path.exists())
        self.assertTrue(self.entry("inside")["landed"])

    def test_land_refuses_a_wip_tip(self) -> None:
        path = self.new("wip")
        self.write("b.txt", "half\n", cwd=str(path))
        self.git("add", "-A", cwd=str(path))
        self.git("commit", "-qm", "wip: wip", "-m", "Wt-Wip: 1", cwd=str(path))
        result = self.wt("land", "wip", check=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("wip commit", result.stderr)
        self.assertEqual(self.subject("main"), "base")

    def test_land_refuses_uncommitted_changes(self) -> None:
        path = self.feature("dirty")
        self.write("b.txt", "more\n", cwd=str(path))
        result = self.wt("land", "dirty", check=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.subject("main"), "base")

    def test_land_conflict_pauses_and_abort_restores(self) -> None:
        path = self.new("conflict")
        self.write("a.txt", "theirs\n", cwd=str(path))
        self.commit("theirs", cwd=str(path))
        self.write("a.txt", "ours\n")
        self.commit("ours")
        result = self.wt("land", "conflict", check=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("rebase conflict", result.stderr)
        self.wt("land", "--abort", "conflict")
        self.assertEqual(self.git("status", "--porcelain", cwd=str(path)), "")
        self.assertEqual(self.git("rev-parse", "--abbrev-ref", "HEAD", cwd=str(path)).strip(), "conflict")

    def test_land_continue_finishes_a_paused_rebase(self) -> None:
        path = self.new("conflict")
        self.write("a.txt", "theirs\n", cwd=str(path))
        self.commit("theirs", cwd=str(path))
        self.write("a.txt", "ours\n")
        self.commit("ours")
        self.wt("land", "conflict", check=False)
        self.write("a.txt", "both\n", cwd=str(path))
        self.git("add", "a.txt", cwd=str(path))
        self.wt("land", "--continue", "conflict")
        self.assertEqual(Path(self.main, "a.txt").read_text(), "both\n")
        self.assertFalse(path.exists())

    def test_land_abort_on_conflict_restores_the_worktree(self) -> None:
        path = self.new("conflict")
        self.write("a.txt", "theirs\n", cwd=str(path))
        self.commit("theirs", cwd=str(path))
        self.write("a.txt", "ours\n")
        self.commit("ours")
        result = self.wt("land", "--abort-on-conflict", "conflict", check=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.git("status", "--porcelain", cwd=str(path)), "")
        self.assertEqual(self.git("rev-parse", "--abbrev-ref", "HEAD", cwd=str(path)).strip(), "conflict")

    def test_land_leaves_unrelated_uncommitted_main_changes_alone(self) -> None:
        self.feature("land-me")
        self.write("a.txt", "uncommitted\n")
        self.wt("land", "land-me")
        self.assertEqual(self.subject("main"), "land-me")
        self.assertEqual(Path(self.main, "a.txt").read_text(), "uncommitted\n")

    def test_land_refuses_when_the_branch_touches_dirty_main_paths(self) -> None:
        path = self.feature("land-me", filename="a.txt")
        self.write("a.txt", "uncommitted\n")
        result = self.wt("land", "land-me", check=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertTrue(path.exists())
        self.assertEqual(Path(self.main, "a.txt").read_text(), "uncommitted\n")
        self.assertEqual(self.subject("main"), "base")

    def test_land_refuses_an_untracked_path_it_would_overwrite_when_status_hides_untracked(self) -> None:
        self.git("config", "status.showUntrackedFiles", "no")
        path = self.feature("adds-b", filename="b.txt")
        self.write("b.txt", "mine, uncommitted\n")
        result = self.wt("land", "adds-b", check=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("b.txt", result.stderr)
        self.assertTrue(path.exists())
        self.assertEqual(Path(self.main, "b.txt").read_text(), "mine, uncommitted\n")
        self.assertEqual(self.subject("main"), "base")

    def test_land_aborts_when_the_commit_walk_fails_and_moves_nothing(self) -> None:
        path = self.new("corrupt")
        self.write("b.txt", "one\n", cwd=str(path))
        self.commit("one", cwd=str(path))
        self.write("c.txt", "two\n", cwd=str(path))
        self.commit("two", cwd=str(path))
        base = self.git("rev-parse", "main").strip()
        self.corrupt_loose_object(self.git("rev-parse", "HEAD~1", cwd=str(path)).strip())
        result = self.wt("land", "corrupt", check=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.git("rev-parse", "main").strip(), base)
        self.assertTrue(path.exists())
        self.assertTrue(self.has_branch("corrupt"))

    def test_land_moves_only_the_ref_when_no_checkout_has_the_default(self) -> None:
        self.feature("land-me")
        self.git("switch", "-qc", "elsewhere")
        self.write("c.txt", "theirs, uncommitted\n")
        self.wt("land", "land-me")
        self.assertEqual(self.subject("main"), "land-me")
        self.assertEqual(self.git("rev-parse", "--abbrev-ref", "HEAD").strip(), "elsewhere")
        self.assertFalse(Path(self.main, "b.txt").exists())

    def test_land_with_nothing_new_just_closes(self) -> None:
        path = self.new("idle")
        self.wt("land", "idle")
        self.assertFalse(path.exists())
        self.assertEqual(self.subject("main"), "base")

    # land from the primary checkout -------------------------------------------

    def topic(self, filename: str = "b.txt", text: str = "topic\n") -> None:
        """Put the primary checkout on a branch `topic` holding one commit, with main one commit further."""
        self.write("c.txt", "main\n")
        self.commit("moved on")
        self.git("switch", "-qc", "topic", "HEAD~1")
        self.write(filename, text)
        self.commit("topic")

    def test_land_from_the_root_lands_its_branch_and_returns_to_main(self) -> None:
        self.topic()
        self.write("d.txt", "someone else's\n")
        self.wt("land")
        self.assertEqual(self.current(), "main")
        self.assertEqual(self.subject("main"), "topic")
        self.assertEqual(self.subject("main~1"), "moved on")
        self.assertFalse(self.has_branch("topic"))
        self.assertEqual(Path(self.main, "d.txt").read_text(), "someone else's\n")

    def test_land_names_the_root_branch_from_a_worktree(self) -> None:
        self.topic()
        path = self.new("elsewhere")
        self.wt("land", "topic", cwd=str(path))
        self.assertEqual(self.current(), "main")
        self.assertEqual(self.subject("main"), "topic")

    def test_land_from_the_root_refuses_while_main_is_in_a_worktree(self) -> None:
        self.topic()
        self.git("worktree", "add", "-q", os.path.join(self.root, "holder"), "main")
        result = self.wt("land", check=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("checked out in", result.stderr)
        self.assertEqual(self.current(), "topic")
        self.assertEqual(self.subject("main"), "moved on")

    def test_land_refuses_a_branch_checked_out_nowhere(self) -> None:
        self.git("branch", "loose")
        result = self.wt("land", "loose", check=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("not checked out anywhere", result.stderr)

    def test_land_from_the_root_refuses_to_rebase_over_a_dirty_path(self) -> None:
        self.topic()
        self.write("c.txt", "uncommitted\n")
        result = self.wt("land", check=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("c.txt", result.stderr)
        self.assertEqual(self.current(), "topic")
        self.assertEqual(Path(self.main, "c.txt").read_text(), "uncommitted\n")

    def test_land_from_the_root_continues_a_paused_rebase(self) -> None:
        self.write("a.txt", "ours\n")
        self.commit("ours")
        self.git("switch", "-qc", "topic", "HEAD~1")
        self.write("a.txt", "theirs\n")
        self.commit("topic")
        result = self.wt("land", check=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("rebase conflict", result.stderr)
        self.write("a.txt", "both\n")
        self.git("add", "a.txt")
        self.wt("land", "--continue")
        self.assertEqual(self.current(), "main")
        self.assertEqual(self.subject("main"), "topic")
        self.assertEqual(Path(self.main, "a.txt").read_text(), "both\n")


class WorktreeInclude(Base):
    """A checkout whose .worktreeinclude selects dependency folders at several depths."""

    def setUp(self) -> None:
        super().setUp()
        self.write(".gitignore", "node_modules/\ngenerated/\n")
        self.write(".worktreeinclude", "node_modules/\ngenerated/\n")
        for package in ("kept", "trimmed"):
            os.makedirs(os.path.join(self.main, "packages", package), exist_ok=True)
            self.write(f"packages/{package}/package.json", "{}\n")
        self.commit("ignore dependencies")
        self.git("switch", "-qc", "trimmed")
        self.git("rm", "-q", "packages/trimmed/package.json")
        self.commit("drop the package")
        self.git("switch", "-q", "main")
        for rel, text in {
            "node_modules/root-dep/index.js": "root\n",
            "packages/kept/node_modules/dep/index.js": "kept\n",
            "packages/stale/node_modules/dep/index.js": "stale\n",
            "packages/trimmed/node_modules/dep/index.js": "trimmed\n",
            "packages/loose/src/keep.txt": "source\n",
            "packages/loose/node_modules/dep/index.js": "loose\n",
            "packages/copied/generated/out": "generated\n",
        }.items():
            os.makedirs(os.path.dirname(os.path.join(self.main, rel)), exist_ok=True)
            self.write(rel, text)

    def test_new_skips_a_dependency_whose_parent_holds_nothing_else(self) -> None:
        result = self.wt("new", "feature")
        path = Path(result.stdout.strip())
        self.assertEqual(result.stdout, f"{path}\n")
        self.assertFalse((path / "packages/stale").exists())
        self.assertIn("skipped packages/stale/node_modules", result.stderr)

    def test_new_copies_dependencies_with_a_parent_or_explicit_include(self) -> None:
        path = self.new("feature")
        self.assertEqual((path / "node_modules/root-dep/index.js").read_text(), "root\n")
        self.assertEqual((path / "packages/kept/node_modules/dep/index.js").read_text(), "kept\n")
        self.assertEqual((path / "packages/copied/generated/out").read_text(), "generated\n")
        self.assertEqual((path / "packages/loose/node_modules/dep/index.js").read_text(), "loose\n")
        self.assertFalse((path / "packages/stale").exists())

        trimmed = self.new("trimmed-base", "trimmed")
        self.assertFalse((trimmed / "packages/trimmed/package.json").exists())
        self.assertEqual((trimmed / "packages/trimmed/node_modules/dep/index.js").read_text(), "trimmed\n")


class Submodules(Base):
    """A repository with an upstream at vendor/s, checked out and built in the primary checkout."""

    def setUp(self) -> None:
        super().setUp()
        self.git("config", "--global", "user.email", "test@example.com")
        self.git("config", "--global", "user.name", "Test")
        self.upstream = os.path.join(self.root, "upstream")
        os.makedirs(self.upstream)
        self.git("init", "-q", "-b", "main", cwd=self.upstream)
        self.write(".gitignore", "build/\nother/\n", cwd=self.upstream)
        self.commit("upstream base", cwd=self.upstream)
        self.git("-c", "protocol.file.allow=always", "submodule", "add", "-q", self.upstream, "vendor/s")
        self.write(".worktreeinclude", "vendor/s/build/\n")
        self.commit("add submodule")
        self.sub = os.path.join(self.main, "vendor/s")
        for folder in ("build", "other"):
            os.makedirs(os.path.join(self.sub, folder))
            self.write(f"{folder}/out", "built\n", cwd=self.sub)

    def test_new_populates_from_the_primary_checkout_without_the_network(self) -> None:
        shutil.move(self.upstream, self.upstream + ".gone")
        path = self.new("a")
        self.assertTrue((path / "vendor/s/.gitignore").exists())
        self.assertEqual((path / "vendor/s/build/out").read_text(), "built\n")
        self.assertFalse((path / "vendor/s/other").exists(), "only listed paths are copied")
        self.assertEqual(self.git("remote", "get-url", "origin", cwd=str(path / "vendor/s")).strip(), self.upstream)
        self.assertEqual(self.git("status", "--porcelain", cwd=str(path)), "")

    def test_new_copies_no_build_output_from_another_commit(self) -> None:
        self.write("next", "next\n", cwd=self.sub)
        self.commit("primary moved on", cwd=self.sub)
        result = self.wt("new", "a")
        path = Path(result.stdout.strip())
        self.assertTrue((path / "vendor/s/.gitignore").exists())
        self.assertFalse((path / "vendor/s/build").exists())
        self.assertIn("not copied", result.stderr)

    def test_new_leaves_a_submodule_the_primary_checkout_lacks(self) -> None:
        self.git("submodule", "deinit", "-q", "--force", "vendor/s")
        path = self.new("a")
        self.assertEqual(list((path / "vendor/s").iterdir()), [])

    def test_close_refuses_uncommitted_submodule_changes(self) -> None:
        path = self.new("a")
        self.write("work", "work\n", cwd=str(path / "vendor/s"))
        result = self.wt("close", "a", check=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("uncommitted changes in submodule vendor/s", result.stderr)
        self.assertTrue((path / "vendor/s/work").exists())

    def test_close_refuses_commits_only_the_submodule_copy_holds(self) -> None:
        path = self.new("a")
        checkout = str(path / "vendor/s")
        self.write("work", "work\n", cwd=checkout)
        self.commit("local", cwd=checkout)
        result = self.wt("close", "a", check=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("exist nowhere else", result.stderr)
        self.assertTrue(path.exists())

    def test_close_removes_an_untouched_submodule(self) -> None:
        path = self.new("a")
        self.wt("close", "a")
        self.assertFalse(path.exists())
        self.assertFalse(self.has_branch("a"))

    def test_landing_over_a_moved_pin_leaves_no_wip_commit(self) -> None:
        path = self.feature("a")
        self.write("next", "next\n", cwd=self.upstream)
        self.commit("upstream next", cwd=self.upstream)
        self.git("pull", "-q", "origin", "main", cwd=self.sub)
        self.commit("bump submodule")
        pin = self.git("rev-parse", "HEAD:vendor/s").strip()
        self.wt("land", "a")
        self.assertFalse(path.exists())
        self.assertFalse(self.has_branch("a"))
        self.assertEqual(self.git("rev-parse", "HEAD:vendor/s").strip(), pin)
        self.assertEqual(self.subject(), "a")


class GitHub(Base):
    """The same repository with an origin remote and a fake `gh` first on PATH."""

    def setUp(self) -> None:
        super().setUp()
        origin = os.path.join(self.root, "origin.git")
        self.git("init", "-q", "--bare", origin)
        self.git("remote", "add", "origin", origin)
        self.git("push", "-q", "-u", "origin", "main")
        self.git("remote", "set-head", "origin", "main")
        self.state = Path(self.root, "gh")
        self.state.mkdir()
        bin_dir = Path(self.root, "bin")
        bin_dir.mkdir()
        fake = Path(__file__).resolve().with_name("fake_gh.py")
        Path(bin_dir, "gh").write_text(f'#!/bin/sh\nexec "{sys.executable}" "{fake}" "$@"\n')
        Path(bin_dir, "gh").chmod(0o755)
        self.env["PATH"] = f"{bin_dir}{os.pathsep}{self.env['PATH']}"
        self.env["FAKE_GH_DIR"] = str(self.state)
        self.env["WT_GH_POLL"] = "0.1"

    def calls(self) -> list[list[str]]:
        log = self.state / "calls.jsonl"
        return [json.loads(line) for line in log.read_text().splitlines()] if log.exists() else []

    def called(self, *prefix: str) -> list[list[str]]:
        return [call for call in self.calls() if call[: len(prefix)] == list(prefix)]

    def set_state(self, name: str, value) -> None:
        (self.state / name).write_text(json.dumps(value))

    def test_new_on_an_existing_local_branch_checks_it_out(self) -> None:
        self.git("switch", "-q", "-c", "feat/local")
        self.write("b.txt", "local\n")
        self.commit("local work")
        self.git("switch", "-q", "main")
        result = self.wt("new", "feat/local")
        self.assertIn("existing branch", result.stderr)
        path = result.stdout.strip()
        self.assertEqual(self.current(cwd=path), "feat/local")
        self.assertEqual(self.subject(cwd=path), "local work")
        self.assertNotEqual(self.wt("new", "feat/local", "main", check=False).returncode, 0)

    def test_new_on_an_origin_only_branch_tracks_it(self) -> None:
        self.git("switch", "-q", "-c", "feat/theirs")
        self.write("b.txt", "theirs\n")
        self.commit("their work")
        self.git("push", "-q", "origin", "feat/theirs")
        self.git("switch", "-q", "main")
        self.git("branch", "-q", "-D", "feat/theirs")
        # Never fetched here: only origin knows the branch.
        self.git("update-ref", "-d", "refs/remotes/origin/feat/theirs")
        refused = self.wt("new", "feat/theirs", "main", check=False)
        self.assertNotEqual(refused.returncode, 0)
        self.assertIn("origin/feat/theirs", refused.stderr)
        path = self.new("feat/theirs")
        self.assertEqual(self.current(cwd=str(path)), "feat/theirs")
        self.assertEqual(self.subject(cwd=str(path)), "their work")
        self.assertEqual(self.git("rev-parse", "--abbrev-ref", "@{u}", cwd=str(path)).strip(), "origin/feat/theirs")

    def test_new_ignores_a_stale_ref_to_a_branch_origin_deleted(self) -> None:
        self.write("b.txt", "gone\n")
        self.commit("gone work")
        self.git("update-ref", "refs/remotes/origin/feat/gone", "HEAD")
        self.git("reset", "-q", "--hard", "HEAD~")
        path = self.new("feat/gone")
        self.assertEqual(self.subject(cwd=str(path)), "base")
        self.assertNotEqual(
            self.git("rev-parse", "--abbrev-ref", "@{u}", cwd=str(path), check=False).strip(), "origin/feat/gone"
        )

    def test_new_starts_from_local_main_when_it_has_unpushed_commits(self) -> None:
        self.write("c.txt", "landed\n")
        self.commit("landed here")
        result = self.wt("new", "next")
        self.assertEqual(self.sha("next"), self.sha("main"))
        self.assertIn("1 commit(s) not on origin", result.stderr)
        # A PR still holds only the branch's own commits.
        path = result.stdout.strip()
        self.write("b.txt", "next\n", cwd=path)
        self.commit("next", cwd=path)
        self.wt("land", "--pr", "next")
        self.assertEqual(self.git("log", "--format=%s", "origin/main..origin/next").split(), ["next"])

    def test_new_starts_from_origin_when_local_main_is_behind(self) -> None:
        self.advance_origin()
        self.new("next")
        self.assertEqual(self.sha("next"), self.sha("origin/main"))

    def test_new_starts_from_origin_when_both_mains_moved(self) -> None:
        self.advance_origin()
        self.write("d.txt", "landed\n")
        self.commit("landed here")
        result = self.wt("new", "next")
        self.assertEqual(self.sha("next"), self.sha("origin/main"))
        self.assertIn("basing on origin/main", result.stderr)

    def test_pr_opens_and_keeps_the_branch_until_it_merges(self) -> None:
        path = self.feature("proposal")
        self.wt("land", "--pr", "proposal")
        self.assertEqual(len(self.called("pr", "create")), 1)
        self.assertNotIn("--draft", self.called("pr", "create")[0])
        self.assertEqual(self.git("ls-remote", "origin", "proposal").split()[0], self.sha("proposal"))
        self.assertFalse(path.exists())
        self.assertTrue(self.has_branch("proposal"))
        self.set_state("merged.json", [["proposal", self.sha("proposal")]])
        self.new("other")
        self.wt("close", "other")
        self.assertTrue(self.has_branch("proposal"))
        self.wt("clean", "--yes")
        self.assertFalse(self.has_branch("proposal"))
        self.assertEqual(self.wt("list", "--name").stdout.split(), [])

    def test_a_merged_pr_of_the_same_name_at_another_sha_keeps_the_branch(self) -> None:
        self.feature("reused")
        self.wt("close", "reused")
        self.set_state("merged.json", [["reused", "0" * 40]])
        self.new("other")
        self.wt("close", "other")
        self.wt("clean", "--yes")
        self.assertTrue(self.has_branch("reused"))

    def test_draft_opens_a_draft(self) -> None:
        self.feature("sketch")
        self.wt("land", "--draft", "sketch")
        self.assertIn("--draft", self.called("pr", "create")[0])

    def test_green_auto_merges_when_the_base_requires_checks(self) -> None:
        self.feature("gated")
        self.set_state("rules.json", [{"type": "required_status_checks"}])
        self.wt("land", "--green", "gated")
        merges = self.called("pr", "merge")
        self.assertEqual(len(merges), 1)
        self.assertIn("--auto", merges[0])
        self.assertIn("--rebase", merges[0])
        self.assertTrue(self.has_branch("gated"))

    def test_green_waits_and_merges_when_nothing_is_required(self) -> None:
        path = self.feature("ungated")
        self.wt("land", "--green", "ungated")
        merges = self.called("pr", "merge")
        self.assertEqual(len(merges), 1)
        self.assertNotIn("--auto", merges[0])
        self.assertFalse(path.exists())
        self.assertFalse(self.has_branch("ungated"))

    def test_green_stops_on_failing_checks(self) -> None:
        self.feature("red")
        self.wt("land", "--pr", "red")
        prs = json.loads((self.state / "prs.json").read_text())
        prs[0]["statusCheckRollup"] = [{"name": "CI gate", "status": "COMPLETED", "conclusion": "FAILURE"}]
        self.set_state("prs.json", prs)
        self.new("red")
        result = self.wt("land", "--green", "red", check=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("CI gate", result.stderr)
        self.assertEqual(self.called("pr", "merge"), [])

    def waiting_for_checks(self, *land: str) -> subprocess.Popen:
        """A `wt land --green` started and now waiting on PR #1's pending checks."""
        self.env.update({"WT_GH_POLL": "0.1", "WT_LOCK_WAIT_SECONDS": "0.5"})
        self.wt("land", "--pr", *land)
        self.set_checks([{"name": "CI", "status": "IN_PROGRESS"}])
        if land:
            self.new(*land)
        landing = subprocess.Popen(
            [*WT_CMD, "land", "--green", *land],
            cwd=self.main,
            env=self.env,
            text=True,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.PIPE,
        )
        self.addCleanup(landing.kill)
        assert landing.stderr
        self.addCleanup(landing.stderr.close)
        for line in landing.stderr:
            if "waiting for checks" in line:
                return landing
        self.fail("land --green ended without waiting")

    def set_checks(self, checks: list) -> None:
        prs = json.loads((self.state / "prs.json").read_text())
        prs[0]["statusCheckRollup"] = checks
        # Replaced whole: the waiting command may read it at any moment.
        (self.state / "next.json").write_text(json.dumps(prs))
        os.replace(self.state / "next.json", self.state / "prs.json")

    def passes(self, landing: subprocess.Popen) -> str:
        self.set_checks([{"name": "CI", "status": "COMPLETED", "conclusion": "SUCCESS"}])
        stderr = landing.communicate(timeout=30)[1]
        self.assertEqual(landing.returncode, 0, stderr)
        self.assertEqual(len(self.called("pr", "merge")), 1)
        return stderr

    def test_green_lets_other_commands_in_while_it_waits(self) -> None:
        path = self.feature("slow")
        landing = self.waiting_for_checks("slow")
        self.assertTrue(self.new("meanwhile").is_dir())
        self.passes(landing)
        self.assertFalse(path.exists())
        self.assertFalse(self.has_branch("slow"))

    def test_green_merges_a_worktree_closed_while_it_waited(self) -> None:
        self.feature("slow")
        landing = self.waiting_for_checks("slow")
        self.wt("close", "slow")
        self.assertIn("closed already", self.passes(landing))

    def test_green_leaves_a_primary_checkout_that_switched_while_it_waited(self) -> None:
        self.git("switch", "-qc", "topic")
        self.write("b.txt", "topic\n")
        self.commit("topic")
        landing = self.waiting_for_checks()
        self.git("switch", "-qc", "theirs")
        self.assertIn("no longer on topic", self.passes(landing))
        self.assertEqual(self.current(), "theirs")

    def stacked(self) -> Path:
        path = self.feature("bottom")
        self.git("switch", "-qc", "top", cwd=str(path))
        self.write("c.txt", "top\n", cwd=str(path))
        self.commit("top", cwd=str(path))
        self.set_state(
            "stack.json",
            {"trunk": "main", "currentBranch": "top", "branches": [{"name": "bottom"}, {"name": "top"}]},
        )
        return path

    def test_a_stack_lands_locally_all_at_once(self) -> None:
        path = self.stacked()
        self.write("a.txt", "moved on\n")
        self.commit("moved on")
        self.git("switch", "-q", "bottom", cwd=str(path))
        self.wt("land", "bottom")
        self.assertEqual(self.subject("main"), "top")
        self.assertEqual(self.subject("main~1"), "bottom")
        self.assertFalse(path.exists())
        self.assertFalse(self.has_branch("bottom"))
        self.assertFalse(self.has_branch("top"))

    def test_a_stack_lands_through_gh_stack(self) -> None:
        path = self.stacked()
        self.wt("land", "--green", "bottom")
        submit = self.called("stack", "submit")
        self.assertEqual(len(submit), 1)
        self.assertIn("--open", submit[0])
        self.assertEqual(len(self.called("stack", "merge")), 1)
        self.assertFalse(path.exists())
        self.assertFalse(self.has_branch("bottom"))
        self.assertFalse(self.has_branch("top"))

    def test_a_closed_stack_keeps_its_layers_and_reopens_on_the_top(self) -> None:
        path = self.stacked()
        self.wt("close", "bottom")
        self.assertTrue(self.has_branch("bottom"))
        self.assertTrue(self.has_branch("top"))
        self.new("bottom")
        self.assertEqual(self.git("rev-parse", "--abbrev-ref", "HEAD", cwd=str(path)).strip(), "top")
        stderr = self.wt("drop", "bottom").stderr
        self.assertIn("dropped top", stderr)
        self.assertIn("dropped bottom", stderr)

    # land from the primary checkout -------------------------------------------

    def advance_origin(self, filename: str = "c.txt") -> None:
        """Put a commit on origin/main that local main does not have."""
        self.write(filename, "origin\n")
        self.commit("origin's")
        self.git("push", "-q", "origin", "main")
        self.git("reset", "-q", "--hard", "HEAD~1")

    def remote_sha(self, branch: str) -> str:
        out = self.git("ls-remote", "origin", f"refs/heads/{branch}").split()
        return out[0] if out else ""

    def test_root_on_main_pushes_its_commits(self) -> None:
        self.write("b.txt", "mine\n")
        self.commit("mine")
        self.wt("land")
        self.assertEqual(self.remote_sha("main"), self.sha("main"))

    def test_root_on_main_rebases_onto_origin_only_with_rebase(self) -> None:
        self.advance_origin()
        self.write("b.txt", "mine\n")
        self.commit("mine")
        self.write("a.txt", "someone else's\n")
        result = self.wt("land", check=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("--rebase", result.stderr)
        self.assertEqual(self.subject(self.remote_sha("main")), "origin's")
        self.wt("land", "--rebase")
        self.assertEqual(self.remote_sha("main"), self.sha("main"))
        self.assertEqual(self.subject("main"), "mine")
        self.assertEqual(self.subject("main~1"), "origin's")
        self.assertEqual(Path(self.main, "a.txt").read_text(), "someone else's\n")

    def test_root_on_main_refuses_to_rebase_over_a_dirty_path(self) -> None:
        self.advance_origin("c.txt")
        self.write("b.txt", "mine\n")
        self.commit("mine")
        self.write("c.txt", "uncommitted\n")
        result = self.wt("land", "--rebase", check=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("c.txt", result.stderr)
        self.assertEqual(Path(self.main, "c.txt").read_text(), "uncommitted\n")
        self.assertEqual(self.subject("main"), "mine")

    def test_root_on_main_moves_its_commits_to_a_branch_for_a_pr(self) -> None:
        self.write("b.txt", "mine\n")
        self.commit("mine")
        result = self.wt("land", "--pr", check=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("--branch", result.stderr)
        self.wt("land", "--pr", "--branch", "feat/mine")
        self.assertEqual(self.current(), "feat/mine")
        self.assertEqual(self.sha("main"), self.sha("origin/main"))
        self.assertEqual(self.remote_sha("feat/mine"), self.sha("feat/mine"))
        self.assertEqual(self.subject("feat/mine"), "mine")
        self.assertEqual(len(self.called("pr", "create")), 1)
        self.assertTrue(Path(self.main, "b.txt").exists())

    def test_root_branch_stays_checked_out_while_its_draft_is_open(self) -> None:
        self.git("switch", "-qc", "topic")
        self.write("b.txt", "topic\n")
        self.commit("topic")
        self.wt("land", "--draft")
        self.assertIn("--draft", self.called("pr", "create")[0])
        self.assertEqual(self.current(), "topic")

    def test_root_branch_returns_to_main_once_its_pr_merges(self) -> None:
        self.git("switch", "-qc", "topic")
        self.write("b.txt", "topic\n")
        self.commit("topic")
        self.wt("land", "--green")
        self.assertEqual(len(self.called("pr", "merge")), 1)
        self.assertEqual(self.current(), "main")
        self.assertFalse(self.has_branch("topic"))

    def test_root_branch_rerun_returns_to_main_after_an_auto_merge(self) -> None:
        self.git("switch", "-qc", "topic")
        self.write("b.txt", "topic\n")
        self.commit("topic")
        self.set_state("rules.json", [{"type": "required_status_checks"}])
        self.wt("land", "--green")
        self.assertEqual(self.current(), "topic")
        prs = json.loads((self.state / "prs.json").read_text())
        prs[0]["state"] = "MERGED"
        self.set_state("prs.json", prs)
        self.wt("land", "--green")
        self.assertEqual(self.current(), "main")
        self.assertFalse(self.has_branch("topic"))

    def test_close_keeps_the_branch_when_gh_fails(self) -> None:
        path = self.feature("offline")
        self.env["FAKE_GH_FAIL"] = "1"
        self.wt("close", "offline")
        self.assertFalse(path.exists())
        self.assertTrue(self.has_branch("offline"))


class Cargo(Base):
    """A fake `cargo` first on PATH reports a build directory for the worktree being removed."""

    def setUp(self) -> None:
        super().setUp()
        self.bin = Path(self.root, "cargo-bin")
        self.bin.mkdir()
        self.log = Path(self.root, "cargo-calls")
        script = self.bin / "cargo"
        script.write_text(
            f'#!/bin/sh\necho "$PWD $*" >> "{self.log}"\n'
            'prev=; ws=; for a in "$@"; do [ "$prev" = --manifest-path ] && ws=$(dirname "$a"); prev=$a; done\n'
            'out=$FAKE_CARGO_OUT; [ "$(basename "$ws")" = topic ] && [ -n "$FAKE_CARGO_OUT_TOPIC" ] && out=$FAKE_CARGO_OUT_TOPIC\n'
            'printf "%s" "$out" | sed "s|@WS@|$ws|g; s|@NAME@|$(basename "$ws")|g"\n'
            'exit "${FAKE_CARGO_RC:-0}"\n'
        )
        script.chmod(0o755)
        self.env["PATH"] = f"{self.bin}{os.pathsep}{self.env['PATH']}"
        self.write("Cargo.toml", "[workspace]\n")
        self.commit("cargo")
        self.cache = Path(self.root, "cache", "abc")
        self.tagged(self.cache)

    def tagged(self, directory: Path) -> Path:
        directory.mkdir(parents=True)
        (directory / "CACHEDIR.TAG").write_text("Signature: 8a477f597d28d172789f06886806bc55\n")
        (directory / "artifact").write_text("built\n")
        return directory

    def report(self, directory: str | Path, workspace: str = "@WS@") -> None:
        """The fake answers with the workspace it was asked about, unless told otherwise."""
        self.env["FAKE_CARGO_OUT"] = json.dumps(
            {"packages": [], "build_directory": str(directory), "workspace_root": workspace}
        )

    def close_with(self, verb: str) -> tuple[Path, subprocess.CompletedProcess]:
        path = self.feature("topic") if verb == "land" else self.new("topic")
        self.report(Path(self.root, "cache", "@NAME@"))
        return path, self.wt("clean", "--yes") if verb == "clean" else self.wt(verb, "topic")

    def test_every_verb_removes_the_reported_tagged_directory(self) -> None:
        built = Path(self.root, "cache", "topic")
        for verb in ("close", "clean", "land", "drop"):
            with self.subTest(verb=verb):
                built.mkdir(parents=True, exist_ok=True)
                (built / "CACHEDIR.TAG").write_text("Signature: 8a477f597d28d172789f06886806bc55\n")
                path, result = self.close_with(verb)
                self.assertFalse(path.exists())
                self.assertFalse(built.exists(), result.stderr)
                self.assertTrue(Path(self.root, "cache").is_dir())
                self.assertIn("metadata --format-version 1 --no-deps --offline", self.log.read_text())
                self.assertIn(str(path), self.log.read_text())
                if verb != "drop":
                    self.git("branch", "-D", "topic", check=False)

    def test_a_directory_the_primary_checkout_reports_too_is_kept(self) -> None:
        # A global CARGO_TARGET_DIR, or a template without the workspace hash, names one shared directory.
        self.report(self.cache)
        path = self.new("topic")
        result = self.wt("close", "topic")
        self.assertFalse(path.exists())
        self.assertIn(f"kept the build directory {self.cache}: the primary checkout uses it too", result.stderr)
        self.assertTrue((self.cache / "artifact").exists())

    def test_a_directory_whose_sharing_cannot_be_checked_is_kept(self) -> None:
        self.report(Path(self.root, "cache", "@NAME@"))
        self.tagged(Path(self.root, "cache", "topic"))
        self.new("topic")
        self.env["FAKE_CARGO_OUT_TOPIC"] = self.env["FAKE_CARGO_OUT"]
        self.env["FAKE_CARGO_OUT"] = "not json"
        result = self.wt("close", "topic")
        self.assertIn("could not tell whether it is shared", result.stderr)
        self.assertTrue(Path(self.root, "cache", "topic", "artifact").exists())

    def test_cargo_is_asked_from_outside_the_repository(self) -> None:
        path, _ = self.close_with("close")
        # `new` asked about the primary checkout first; the close asks about the worktree.
        line = self.log.read_text().splitlines()[-1]
        cwd, _, args = line.partition(" ")
        self.assertEqual(os.path.realpath(cwd), os.path.realpath(path.parent))
        self.assertNotEqual(os.path.realpath(cwd), os.path.realpath(path))
        self.assertIn(f"--manifest-path {path}/Cargo.toml", args)

    def assert_kept(self, target: Path, *, link_to: Path | None = None) -> None:
        path = self.new("topic")
        result = self.wt("close", "topic")
        self.assertFalse(path.exists(), "the close still succeeds")
        self.assertIn("wt: warning", result.stderr)
        self.assertTrue(target.exists() or target.is_symlink(), f"{target} was removed")
        if link_to is not None:
            self.assertTrue((link_to / "artifact").exists())

    def test_the_filesystem_root_is_kept(self) -> None:
        self.report("/")
        self.assert_kept(Path("/"))

    def test_the_home_directory_is_kept(self) -> None:
        (Path(self.root) / "CACHEDIR.TAG").write_text("x")
        self.report(self.root)
        self.assert_kept(Path(self.root, "repo"))
        self.assertTrue(Path(self.root, "CACHEDIR.TAG").exists())

    def test_an_ancestor_of_the_worktree_is_kept(self) -> None:
        parent = Path(self.env["WT_WORKTREE_ROOT"])
        parent.mkdir(parents=True, exist_ok=True)
        (parent / "CACHEDIR.TAG").write_text("x")
        self.report(parent)
        self.assert_kept(parent)

    def test_a_directory_without_a_tag_is_kept(self) -> None:
        (self.cache / "CACHEDIR.TAG").unlink()
        self.report(self.cache)
        self.assert_kept(self.cache / "artifact")

    def test_a_symlink_is_kept_with_its_target(self) -> None:
        link = Path(self.root, "link")
        link.symlink_to(self.cache)
        self.report(link)
        self.assert_kept(link, link_to=self.cache)

    def test_a_path_through_a_symlink_is_kept(self) -> None:
        link = Path(self.root, "link")
        link.symlink_to(Path(self.root, "cache"))
        self.report(link / "abc")
        self.assert_kept(self.cache / "artifact")

    def test_a_relative_path_is_kept(self) -> None:
        self.report("cache/abc")
        self.assert_kept(self.cache / "artifact")

    def test_a_path_inside_the_worktree_is_named_as_such(self) -> None:
        self.report("@WS@/target")
        path = self.new("topic")
        result = self.wt("close", "topic")
        self.assertFalse(path.exists())
        self.assertIn(f"wt: warning: kept the build directory {path}/target: it is inside the worktree", result.stderr)

    def test_a_worktree_that_was_never_built_closes_without_a_warning(self) -> None:
        self.report(Path(self.root, "cache", "never-built"))
        path = self.new("topic")
        result = self.wt("close", "topic")
        self.assertFalse(path.exists())
        self.assertNotIn("warning", result.stderr)
        self.assertTrue((self.cache / "artifact").exists())

    def test_garbage_output_is_kept_out_of_the_way(self) -> None:
        self.env["FAKE_CARGO_OUT"] = "not json"
        self.assert_kept(self.cache / "artifact")

    def test_missing_build_directory_key_warns(self) -> None:
        self.env["FAKE_CARGO_OUT"] = "{}"
        self.assert_kept(self.cache / "artifact")

    def test_an_answer_that_is_not_an_object_only_warns(self) -> None:
        self.env["FAKE_CARGO_OUT"] = "[]"
        self.assert_kept(self.cache / "artifact")

    def test_a_failing_cargo_warns_and_the_close_succeeds(self) -> None:
        self.report(self.cache)
        self.env["FAKE_CARGO_RC"] = "101"
        self.assert_kept(self.cache / "artifact")

    def test_another_workspace_root_keeps_the_directory(self) -> None:
        self.report(self.cache, workspace=str(Path(self.root, "elsewhere")))
        self.assert_kept(self.cache / "artifact")

    def test_a_git_checkout_is_kept(self) -> None:
        (self.cache / ".git").mkdir()
        self.report(self.cache)
        self.assert_kept(self.cache / "artifact")

    def test_a_directory_inside_a_git_checkout_is_kept(self) -> None:
        checkout = Path(self.root, "checkout")
        (checkout / ".git").mkdir(parents=True)
        inner = self.tagged(checkout / "build")
        self.report(inner)
        self.assert_kept(inner / "artifact")

    def test_a_nul_byte_in_the_path_only_warns(self) -> None:
        self.env["FAKE_CARGO_OUT"] = json.dumps({"build_directory": f"{self.cache}\0b", "workspace_root": "@WS@"})
        path = self.new("topic")
        result = self.wt("close", "topic")
        self.assertFalse(path.exists())
        self.assertIn("wt: warning", result.stderr)
        self.assertIn("closed topic", result.stderr)
        self.assertTrue((self.cache / "artifact").exists())

    def test_cargo_is_not_called_without_a_root_cargo_toml(self) -> None:
        self.git("rm", "-q", "Cargo.toml")
        self.commit("no cargo")
        self.report(self.cache)
        path = self.new("topic")
        self.wt("close", "topic")
        self.assertFalse(path.exists())
        self.assertFalse(self.log.exists())
        self.assertTrue((self.cache / "artifact").exists())

    def test_a_symlinked_manifest_is_not_asked_about(self) -> None:
        # Cargo hashes the path a manifest symlink points to: it would report that workspace's directory.
        other = Path(self.root, "other")
        other.mkdir()
        (other / "Cargo.toml").write_text("[workspace]\n")
        self.git("rm", "-q", "Cargo.toml")
        Path(self.main, "Cargo.toml").symlink_to(other / "Cargo.toml")
        self.commit("linked manifest")
        self.report(self.cache)
        self.assert_kept(self.cache / "artifact")
        self.assertFalse(self.log.exists(), "cargo was asked")

    # seeding a new worktree's build directory -----------------------------------

    def primary_build(self) -> Path:
        """The primary checkout's build directory; each workspace gets `cache/<folder name>`."""
        self.report(Path(self.root, "cache", "@NAME@"))
        return self.tagged(Path(self.root, "cache", "repo"))

    def assert_not_seeded(self, warning: str | None = "wt: warning") -> Path:
        result = self.wt("new", "topic")
        path = Path(result.stdout.strip())
        self.assertTrue(path.is_dir(), "the worktree is made either way")
        self.assertFalse(Path(self.root, "cache", "topic").exists(), result.stderr)
        if warning:
            self.assertIn(warning, result.stderr)
        else:
            self.assertNotIn("warning", result.stderr)
        self.assertNotIn("wt-seed", " ".join(os.listdir(Path(self.root, "cache"))))
        return path

    def seed_in_process(self, path: Path, cp_fails: bool = False) -> tuple[list[list[str]], str]:
        """Run the seed here, not through `wt`: the test directory is rarely on a filesystem with
        reflinks, and the installed `wt` puts its own `cp` first on PATH. The `cp` asked for is
        recorded, then run as a plain copy (or made to fail the way a filesystem without reflinks does)."""
        sys.path.insert(0, str(PKG_ROOT))
        self.addCleanup(sys.path.remove, str(PKG_ROOT))
        from unittest import mock

        from wt import cargo

        calls: list[list[str]] = []
        real_run = subprocess.run

        def recording(argv, *args, **kwargs):
            calls.append(list(argv))
            if argv[0] == "cp":
                if cp_fails:
                    return subprocess.CompletedProcess(argv, 1, "", "cp: failed to clone: Operation not supported\n")
                argv = [a.replace("--reflink=always", "--reflink=auto") for a in argv]
            return real_run(argv, *args, **kwargs)

        environment = {key: self.env[key] for key in ("PATH", "HOME", "FAKE_CARGO_OUT")}
        stderr = io.StringIO()
        with (
            mock.patch.dict(os.environ, environment),
            mock.patch.object(cargo.subprocess, "run", recording),
            contextlib.redirect_stderr(stderr),
        ):
            cargo.seed_build_directory(self.main, str(path))
        return calls, stderr.getvalue()

    def test_new_seeds_from_the_primary_checkouts_build_directory(self) -> None:
        source = self.primary_build()
        (source / "debug" / "deps").mkdir(parents=True)
        (source / "debug" / "deps" / "libdep.rlib").write_text("compiled\n")
        os.utime(source / "artifact", (1_000_000, 1_000_000))
        path = self.new("topic")
        seeded = Path(self.root, "cache", "topic")
        shutil.rmtree(seeded, ignore_errors=True)
        calls, stderr = self.seed_in_process(path)
        self.assertEqual((seeded / "debug" / "deps" / "libdep.rlib").read_text(), "compiled\n")
        self.assertTrue((seeded / "CACHEDIR.TAG").is_file())
        self.assertEqual((seeded / "artifact").stat().st_mtime, 1_000_000, "cp -a keeps timestamps")
        self.assertIn(f"seeded the build directory {seeded} from {source}", stderr)
        self.assertEqual(sorted(os.listdir(Path(self.root, "cache"))), ["abc", "repo", "topic"])
        asked = self.log.read_text()
        self.assertIn(f"--manifest-path {self.main}/Cargo.toml", asked)
        self.assertIn(f"--manifest-path {path}/Cargo.toml", asked)
        self.assertTrue((source / "artifact").is_file(), "the source stays")
        copies = [argv for argv in calls if argv[0] == "cp"]
        self.assertEqual(len(copies), 1, calls)
        self.assertEqual(copies[0][:5], ["cp", "-a", "--reflink=always", "--", str(source)])
        self.assertEqual(os.path.dirname(os.path.dirname(copies[0][5])), str(Path(self.root, "cache")))

    def test_a_copy_that_cannot_reflink_seeds_nothing(self) -> None:
        self.primary_build()
        path = self.new("topic")
        shutil.rmtree(Path(self.root, "cache", "topic"), ignore_errors=True)
        _, stderr = self.seed_in_process(path, cp_fails=True)
        self.assertIn("could not seed the build directory", stderr)
        self.assertIn("failed to clone", stderr)
        self.assertEqual(len(stderr.splitlines()), 1)
        self.assertEqual(sorted(os.listdir(Path(self.root, "cache"))), ["abc", "repo"])

    def test_an_existing_build_directory_is_not_written_into(self) -> None:
        self.primary_build()
        existing = Path(self.root, "cache", "topic")
        existing.mkdir()
        (existing / "mine").write_text("kept\n")
        result = self.wt("new", "topic")
        self.assertIn(f"did not seed the build directory {existing}: it exists already", result.stderr)
        self.assertEqual(os.listdir(existing), ["mine"])

    def test_a_primary_build_directory_without_a_tag_is_not_copied(self) -> None:
        (self.primary_build() / "CACHEDIR.TAG").unlink()
        self.assert_not_seeded("has no CACHEDIR.TAG")

    def test_a_symlinked_primary_build_directory_is_not_copied(self) -> None:
        self.report(Path(self.root, "cache", "@NAME@"))
        Path(self.root, "cache", "repo").symlink_to(self.cache)
        self.assert_not_seeded("it is a symlink")

    def test_a_primary_build_directory_inside_the_checkout_is_not_copied(self) -> None:
        self.report("@WS@/target")
        self.tagged(Path(self.main, "target"))
        path = self.assert_not_seeded(warning=None)
        self.assertFalse((path / "target").exists())

    def test_a_primary_that_was_never_built_seeds_nothing_quietly(self) -> None:
        self.report(Path(self.root, "cache", "@NAME@"))
        self.assert_not_seeded(warning=None)

    def test_a_failing_cargo_only_warns_on_new(self) -> None:
        self.primary_build()
        self.env["FAKE_CARGO_RC"] = "101"
        self.assert_not_seeded("could not ask cargo")

    def test_a_symlinked_manifest_is_not_asked_about_on_new(self) -> None:
        other = Path(self.root, "other")
        other.mkdir()
        (other / "Cargo.toml").write_text("[workspace]\n")
        self.git("rm", "-q", "Cargo.toml")
        Path(self.main, "Cargo.toml").symlink_to(other / "Cargo.toml")
        self.commit("linked manifest")
        self.primary_build()
        self.assert_not_seeded("its Cargo.toml is a symlink")
        self.assertFalse(self.log.exists(), "cargo was asked")

    def test_new_without_a_root_cargo_toml_does_not_call_cargo(self) -> None:
        self.git("rm", "-q", "Cargo.toml")
        self.commit("no cargo")
        self.primary_build()
        self.assert_not_seeded(warning=None)
        self.assertFalse(self.log.exists())

    @unittest.skipIf(hasattr(os, "geteuid") and os.geteuid() == 0, "root reads every file")
    def topic_target(self, directory: Path | str) -> None:
        self.env["FAKE_CARGO_OUT_TOPIC"] = json.dumps(
            {"packages": [], "build_directory": str(directory), "workspace_root": "@WS@"}
        )

    def assert_target_refused(self, reason: str) -> None:
        result = self.wt("new", "topic")
        self.assertIn("did not seed the build directory", result.stderr)
        self.assertIn(reason, result.stderr)

    def test_a_target_the_primary_checkout_uses_too_is_not_seeded(self) -> None:
        self.report(self.cache)
        result = self.wt("new", "topic")
        self.assertIn("the primary checkout uses it too", result.stderr)
        self.assertEqual(sorted(os.listdir(self.cache)), ["CACHEDIR.TAG", "artifact"])

    def test_a_target_that_resolves_elsewhere_is_not_seeded(self) -> None:
        self.primary_build()
        elsewhere = Path(self.root, "elsewhere")
        elsewhere.mkdir()
        Path(self.root, "link").symlink_to(elsewhere)
        self.topic_target(Path(self.root, "link", "topic"))
        self.assert_target_refused("it resolves to")
        self.assertEqual(os.listdir(elsewhere), [])

    def test_a_target_inside_the_source_is_not_seeded(self) -> None:
        source = self.primary_build()
        self.topic_target(source / "nested")
        self.assert_target_refused("it overlaps the primary checkout's build directory")
        self.assertFalse((source / "nested").exists())

    def test_a_source_that_holds_the_worktree_is_not_seeded(self) -> None:
        trees = self.tagged(Path(self.root, "trees"))
        self.report(trees)
        self.topic_target(Path(self.root, "cache", "topic"))
        self.assert_target_refused("holds the worktree")
        self.assertFalse(Path(self.root, "cache", "topic").exists())

    def test_a_target_inside_the_worktree_is_not_seeded(self) -> None:
        self.primary_build()
        self.topic_target("@WS@/target")
        result = self.wt("new", "topic")
        self.assertIn("it is inside the worktree", result.stderr)

    def test_a_target_inside_a_git_checkout_is_not_seeded(self) -> None:
        self.primary_build()
        (Path(self.root, "checkout", ".git")).mkdir(parents=True)
        self.topic_target(Path(self.root, "checkout", "build"))
        self.assert_target_refused("it would be inside a git checkout")
        self.assertFalse(Path(self.root, "checkout", "build").exists())

    def test_stale_staging_folders_of_the_same_target_are_removed(self) -> None:
        self.primary_build()
        cache = Path(self.root, "cache")
        stale = cache / ".topic.wt-seed-ab12_x9z"
        stale.mkdir()
        (stale / "build").mkdir()
        keep = [cache / ".other.wt-seed-ab12_x9z", cache / ".topic.wt-seed-short", cache / ".topic.wt-seed-ab12_x9zz"]
        for folder in keep:
            folder.mkdir()
        outside = Path(self.root, "outside")
        outside.mkdir()
        (outside / "mine").write_text("kept\n")
        (cache / ".topic.wt-seed-linkedxx").symlink_to(outside)
        self.wt("new", "topic")
        self.assertFalse(stale.exists())
        self.assertTrue(all(folder.is_dir() for folder in keep))
        self.assertTrue((outside / "mine").is_file())
        self.assertTrue((cache / ".topic.wt-seed-linkedxx").is_symlink())

    def test_an_interrupted_copy_removes_its_staging_folder_and_warns(self) -> None:
        source = self.primary_build()
        target = Path(self.root, "cache", "topic")
        sys.path.insert(0, str(PKG_ROOT))
        self.addCleanup(sys.path.remove, str(PKG_ROOT))
        from unittest import mock

        from wt import cargo

        def interrupted(argv, *args, **kwargs):
            raise KeyboardInterrupt

        stderr = io.StringIO()
        with (
            mock.patch.object(cargo.subprocess, "run", interrupted),
            contextlib.redirect_stderr(stderr),
            self.assertRaises(KeyboardInterrupt),
        ):
            cargo._copy(str(source), str(target))
        self.assertIn("not seeded", stderr.getvalue())
        self.assertEqual(sorted(os.listdir(Path(self.root, "cache"))), ["abc", "repo"])

    def test_a_failed_copy_warns_and_leaves_nothing_behind(self) -> None:
        unreadable = self.primary_build() / "unreadable"
        unreadable.write_text("secret\n")
        unreadable.chmod(0)
        self.addCleanup(unreadable.chmod, 0o644)
        self.assert_not_seeded("could not seed the build directory")


@unittest.skipUnless(shutil.which("cargo"), "no cargo on PATH")
class RealCargo(Base):
    """The real cargo, to prove that the repository's own configuration cannot aim the removal."""

    def test_a_committed_build_dir_setting_cannot_aim_the_removal(self) -> None:
        outside = Path(self.root, "outside", "other-checkout-build")
        outside.mkdir(parents=True)
        (outside / "CACHEDIR.TAG").write_text("Signature: 8a477f597d28d172789f06886806bc55\n")
        (outside / "work").write_text("uncommitted\n")
        self.write("Cargo.toml", '[package]\nname = "probe"\nversion = "0.1.0"\nedition = "2021"\n')
        Path(self.main, "src").mkdir()
        Path(self.main, ".cargo").mkdir()
        self.write("src/lib.rs", "")
        self.write(".cargo/config.toml", f'[build]\nbuild-dir = "{outside}"\n')
        self.commit("cargo")
        path = self.new("topic")
        self.wt("close", "topic")
        self.assertFalse(path.exists())
        self.assertTrue((outside / "work").exists())


if __name__ == "__main__":
    unittest.main(verbosity=2)
