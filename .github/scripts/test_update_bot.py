import unittest

from update_bot import parse_job_log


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
