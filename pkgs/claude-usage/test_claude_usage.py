import csv
import io
import json
import subprocess
import tempfile
import unittest
from datetime import UTC, datetime
from pathlib import Path

import claude_usage as cu

SESSION = "11111111-2222-3333-4444-abcdefabcdef"
ALWAYS = datetime.min.replace(tzinfo=UTC)


def line(id="msg_1", at="2026-12-20T10:15:00.000Z", cwd="", model="claude-opus-5-6", session=SESSION, **usage):
    usage = {"input_tokens": 1, "output_tokens": 5} | usage
    message = {"id": id, "model": model, "usage": usage, "content": [{"type": "text", "text": "SECRET PROMPT"}]}
    entry = {"type": "assistant", "timestamp": at, "sessionId": session, "cwd": cwd, "gitBranch": "SECRET-branch"}
    return json.dumps(entry | {"message": message}, separators=(",", ":"))


class Usage(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.home = Path(folder.name)
        self.projects = self.home / ".claude/projects"
        self.repositories = cu.Repositories(self.home, "Me", "Employer", {"claude-work"})

    def transcript(self, name, *lines):
        file = self.projects / name
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text("\n".join(lines) + "\n")

    def checkout(self, path, *remotes):
        folder = self.home / path
        subprocess.run(["git", "init", "-q", folder], check=True)
        for i, url in enumerate(remotes):
            subprocess.run(["git", "-C", folder, "remote", "add", f"r{i}", url], check=True)

    def rows(self, since=ALWAYS, source="claude-code", host="desktop"):
        return cu.total(cu.collect([(source, self.projects)], since), self.repositories, host=host)

    def test_an_answer_counts_once(self):
        self.transcript(
            "p/a.jsonl", line(output_tokens=5), line(output_tokens=90), '{"type":"user"}', '{"type":"assistant","usage"'
        )
        # A resumed session starts with a copy of the old one.
        self.transcript("p/b.jsonl", line(output_tokens=90), line(id="msg_2", output_tokens=7))
        [row] = self.rows()
        self.assertEqual((row["calls"], row["output_tokens"]), (2, 97))
        self.assertEqual(row["hour"], "2026-12-20T10:00:00+00:00")
        self.assertEqual(row["session_tail"], "abcdefabcdef")

    def test_subagents_and_cache_kinds(self):
        cache = {"cache_creation_input_tokens": 100, "cache_creation": {"ephemeral_1h_input_tokens": 60}}
        self.transcript("p/a.jsonl", line(**cache, cache_read_input_tokens=1000))
        self.transcript("p/s/subagents/workflows/w/agent-x.jsonl", line(id="msg_2", output_tokens=3))
        main, sub = self.rows()
        self.assertEqual((main["cache_write_5m_tokens"], main["cache_write_1h_tokens"]), (40, 60))
        self.assertEqual(main["max_context_tokens"], 1101)
        self.assertEqual((main["subagent"], sub["subagent"], sub["output_tokens"]), (False, True, 3))

    def test_the_advisor_is_billed_apart(self):
        parts = [{"type": "message"}, {"type": "advisor_message", "model": "claude-fable-5-2", "output_tokens": 40}]
        self.transcript("p/a.jsonl", line(iterations=parts))
        self.assertEqual(
            {(r["model"], r["output_tokens"]) for r in self.rows()}, {("claude-opus-5-6", 5), ("claude-fable-5-2", 40)}
        )

    def test_since_keeps_whole_hours(self):
        self.transcript(
            "p/a.jsonl",
            line(id="old", at="2026-12-20T09:59:59Z"),
            # Started before the hour: it belongs to the hour before, which is already loaded.
            line(id="long", at="2026-12-20T09:59:58Z"),
            line(id="long", at="2026-12-20T10:00:02Z"),
            line(id="new", at="2026-12-20T10:00:00Z"),
        )
        [row] = self.rows(cu.moment("2026-12-20T11:30:00+01:00"))
        self.assertEqual(row["calls"], 1)

    def test_labels(self):
        self.checkout("dev/mine", "git@github.com:Me/Mine.git", "git@github.com:upstream/mine.git")
        self.checkout("dev/job", "https://github.com/employer/job")
        self.checkout("dev/theirs", "git@github.com:upstream/theirs.git")
        self.checkout("dev/local")
        self.checkout("dots", "git@github.com:me/dots.git")
        for cwd, label in {
            "dev/mine/src/deep": "mine",
            "worktrees/mine/some-branch": "mine",
            ".local/share/agents/store/mine-0a1b2c3d/plans": "mine",
            "dots/modules": "dots",
            "dev/job": "work",
            "worktrees/job/branch": "work",
            "dev/theirs": "other",
            "dev/local": "other",
            "worktrees/client-name-gone/branch": "other",
            ".config/x": "other",
            "": "other",
        }.items():
            with self.subTest(cwd):
                self.assertEqual(self.repositories.label(str(self.home / cwd), "claude-code"), label)
        self.assertEqual(self.repositories.label("/tmp/x", "claude-code"), "other")
        self.assertEqual(self.repositories.label("/tmp/y", "claude-work"), "work")

    def test_nothing_but_totals_leaves(self):
        self.transcript(
            "-home-SECRET-path/a.jsonl",
            line(cwd="/home/SECRET/path"),
            line(id="msg_2", model="<synthetic>"),
            line(id="msg_3", session="SECRET title"),
        )
        out = io.StringIO()
        cu.write(self.rows(host="laptop"), out)
        self.assertNotIn("SECRET", out.getvalue())
        [row] = csv.DictReader(io.StringIO(out.getvalue()))
        self.assertEqual(list(row), cu.COLUMNS)
        self.assertEqual((row["host"], row["repo"], row["calls"]), ("laptop", "other", "1"))

    def test_host_validation(self):
        self.assertEqual(cu.host_name("Work-Box"), "work-box")
        with self.assertRaises(ValueError):
            self.rows(host="bad/host")


if __name__ == "__main__":
    unittest.main()
