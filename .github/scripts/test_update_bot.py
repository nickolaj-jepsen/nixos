import base64
import io
import json
import subprocess
import tempfile
import unittest
from argparse import Namespace
from contextlib import redirect_stdout
from pathlib import Path
from unittest.mock import patch

import update_bot as bot
import update_packages as pkg_updater
from update_bot import parse_job_log


class TriageTest(unittest.TestCase):
    def triage(self, attempt, *cancelled):
        jobs = [{"name": name, "conclusion": "cancelled", "databaseId": i} for i, name in enumerate(cancelled, 42)]
        jobs += [{"name": "CI gate", "conclusion": "failure"}, {"name": "fmt", "conclusion": "success"}]
        with (
            patch.object(bot, "gh_json", return_value={"headSha": "sha", "attempt": attempt, "jobs": jobs}),
            patch.object(bot, "run", return_value="sha"),
            patch.object(bot, "find_update_pr", return_value={"number": 515, "body": ""}),
            patch.object(bot, "changed_units", return_value=["nixpkgs"]),
            patch.object(bot, "load_state", return_value=(421, {})),
            patch.object(bot, "save_state"),
            patch.object(bot, "owner", return_value="owner"),
            patch.dict(bot.os.environ, GITHUB_REPOSITORY="owner/repo"),
            patch.object(bot, "gh") as gh,
        ):
            bot.cmd_triage(Namespace(run_id=123, dry_run=False))
        return gh

    def test_unassigned_runner_retries_only_cancelled_job(self):
        for name in ("darwin", "plan"):
            with self.subTest(name=name):
                self.triage(1, name).assert_called_once_with("run", "rerun", "--job", "42")

    def test_multiple_cancellations_retry_together(self):
        self.triage(1, "darwin", "build (work)").assert_called_once_with("run", "rerun", "123")

    def test_repeated_cancellation_reports_instead_of_looping(self):
        gh = self.triage(2, "darwin")
        gh.assert_called_once()
        self.assertEqual(gh.call_args.args[:3], ("issue", "comment", "421"))
        self.assertIn("darwin", gh.call_args.args[-1])


class ParseJobLogTest(unittest.TestCase):
    def test_hash_mismatch_is_root_not_failed_dependents(self):
        drv = "/nix/store/m5mpm6s4sn7gz6pzl7xdl05zpvz3sllw-jacquard-c17ce6c.drv"
        lines = [
            f"error: hash mismatch in fixed-output derivation '{drv}':",
            "         specified: sha256-expected",
            "            got:    sha256-actual",
            "error: Cannot build '/nix/store/parent.drv'.",
            "       Reason: 1 dependency failed.",
        ]
        failures = parse_job_log("build (homelab)", ["homelab"], lines)
        self.assertEqual([(f.kind, f.drv) for f in failures], [("build", drv)])
        self.assertEqual(failures[0].excerpt, "\n".join(lines[:3]))


class UpdateHardeningTest(unittest.TestCase):
    def test_update_npm_lock_rolls_back_on_failure(self):
        with tempfile.TemporaryDirectory() as tmp:
            pkgs = Path(tmp)
            pkg_dir = pkgs / "demo"
            pkg_dir.mkdir()
            pkg_json = pkg_dir / "package.json"
            lock_json = pkg_dir / "package-lock.json"
            before_pkg = json.dumps({"dependencies": {"foo": "1.0.0"}}, indent=2) + "\n"
            before_lock = json.dumps({"lockfileVersion": 3}, indent=2) + "\n"
            pkg_json.write_text(before_pkg)
            lock_json.write_text(before_lock)

            def fake_run(*_args, **_kwargs):
                lock_json.write_text('{"corrupt": true}\n')
                return subprocess.CompletedProcess([], 1, "", "npm boom")

            with (
                patch.object(pkg_updater, "PKGS", pkgs),
                patch.object(pkg_updater, "npm_cooled", return_value="1.1.0"),
                patch.object(pkg_updater.subprocess, "run", side_effect=fake_run),
                self.assertRaisesRegex(RuntimeError, "npm boom"),
            ):
                pkg_updater.update_npm_lock("demo")

            self.assertEqual(pkg_json.read_text(), before_pkg)
            self.assertEqual(lock_json.read_text(), before_lock)

    def test_fix_rules_zero_commits_returns_early(self):
        buf = io.StringIO()
        with (
            patch.object(bot, "run", return_value="") as run,
            patch.object(bot, "set_output") as set_output,
            redirect_stdout(buf),
        ):
            bot.cmd_fix_rules(Namespace())
        run.assert_called_once_with("git", "rev-list", "--reverse", "origin/main..HEAD")
        self.assertEqual(
            json.loads(buf.getvalue()),
            {"ok": False, "reasons": ["expected 1-2 commits (optional bump + fix), found 0"]},
        )
        set_output.assert_called_once()

    def test_fix_rules_rejects_binary_files(self):
        def fake_run(*cmd, **_kwargs):
            if cmd[:2] == ("git", "rev-list"):
                return "abc123\n"
            if "--name-only" in cmd:
                return "pkgs/demo/blob.bin\n"
            if "--numstat" in cmd:
                return "-\t-\tpkgs/demo/blob.bin\n"
            if "-U0" in cmd:
                return ""
            raise AssertionError(cmd)

        buf = io.StringIO()
        with (
            patch.object(bot, "run", side_effect=fake_run),
            patch.object(bot, "set_output"),
            redirect_stdout(buf),
        ):
            bot.cmd_fix_rules(Namespace())
        result = json.loads(buf.getvalue())
        self.assertFalse(result["ok"])
        self.assertIn("touches binary files", result["reasons"])

    def test_revert_units_skips_flake_lock_for_pkgs_only(self):
        with (
            patch.object(bot, "run") as run,
            patch.object(bot, "read_lock", side_effect=AssertionError("should not read flake.lock")),
            patch.object(bot, "write_lock", side_effect=AssertionError("should not write flake.lock")),
        ):
            bot.revert_units(Path("/tmp/tree"), ["pkgs/pi-packages"], "origin/main")
        run.assert_called_once_with("git", "checkout", "origin/main", "--", "pkgs/pi-packages", cwd=Path("/tmp/tree"))

    def test_git_push_uses_extraheader_env(self):
        with (
            patch.dict(bot.os.environ, BOT_TOKEN="secret-pat"),
            patch.object(bot, "run", return_value="") as run,
        ):
            bot.git_push("--force", "origin", "HEAD:refs/heads/auto/fix-foo")
        self.assertEqual(run.call_args.args, ("git", "push", "--force", "origin", "HEAD:refs/heads/auto/fix-foo"))
        env = run.call_args.kwargs["env"]
        expected = base64.b64encode(b"x-access-token:secret-pat").decode()
        self.assertEqual(env["GIT_CONFIG_COUNT"], "1")
        self.assertEqual(env["GIT_CONFIG_KEY_0"], "http.https://github.com/.extraheader")
        self.assertEqual(env["GIT_CONFIG_VALUE_0"], f"AUTHORIZATION: basic {expected}")
        self.assertNotIn("secret-pat", " ".join(run.call_args.args))

    def test_job_attrs_darwin_matrix(self):
        self.assertEqual(bot.job_attrs("darwin (macbook)"), ["darwinConfigurations.macbook.system"])
