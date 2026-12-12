import unittest

from types import SimpleNamespace
from unittest.mock import patch

import update_bot as bot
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
            bot.cmd_triage(SimpleNamespace(run_id=123, dry_run=False))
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
