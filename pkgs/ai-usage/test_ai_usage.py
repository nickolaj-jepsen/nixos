import json
import tempfile
import unittest
from datetime import timedelta
from pathlib import Path
from unittest import mock

import ai_usage

T = ai_usage.parse_time("2026-12-15T23:00:00+00:00")


def at(hours):
    return (T + timedelta(hours=hours)).isoformat()


class Fetch(unittest.TestCase):
    def fetch(self, kind, answer):
        with tempfile.TemporaryDirectory() as d:
            key = Path(d) / "key"
            key.write_text("k")
            answers = answer if callable(answer) else lambda *_, **__: answer
            oauth = {"claudeAiOauth": {"accessToken": "t", "expiresAt": 9e15}}
            with (
                mock.patch.object(ai_usage, "http_json", answers),
                mock.patch.object(ai_usage, "claude_credentials", lambda _: oauth),
                mock.patch.object(ai_usage, "pi_credentials", lambda *_: {"access": "t"}),
                mock.patch.object(ai_usage, "agy_usage", lambda _: answer),
                mock.patch.object(ai_usage, "now", lambda: T),
            ):
                data = ai_usage.FETCHERS[kind]({"id": kind, "configDir": d, "keyFile": key})
        entry: ai_usage.Entry = {"fetchedAt": T.isoformat(), **data}
        return ai_usage.shape({"id": kind, "name": kind}, entry, T)

    def test_claude_says_why_a_column_is_empty(self):
        week = {"utilization": 35, "resets_at": at(70)}
        p = self.fetch("claude", {"five_hour": None, "seven_day": week})
        # What a plan without a 5-hour limit answers, also in the middle of a session.
        self.assertEqual(p["absent"], {"5h": "none", "30d": "none"})
        p = self.fetch("claude", {"five_hour": {"utilization": 0, "resets_at": None}, "seven_day": week})
        self.assertEqual(p["absent"]["5h"], "idle")

    def test_a_model_limit_does_not_fill_the_column(self):
        fable = {"group": "weekly", "percent": 99, "resets_at": at(31), "scope": {"model": {"display_name": "Fable"}}}
        session = {"group": "session", "percent": 10, "resets_at": at(3), "scope": None}
        p = self.fetch("claude", {"limits": [session, fable]})
        self.assertEqual([(w["slot"], w["scope"], w["usedPct"]) for w in p["windows"]], [("7d", "Fable", 99.0)])
        self.assertEqual(p["absent"]["7d"], "unreported")

    def test_an_untouched_model_limit_resets_with_the_week(self):
        week = {"utilization": 35, "resets_at": at(70)}
        limit = {"group": "weekly", "percent": 0, "resets_at": None, "scope": {"model": {"display_name": "Fable"}}}
        p = self.fetch("claude", {"seven_day": week, "limits": [limit]})
        self.assertEqual([(w["scope"], w["resetsAt"]) for w in p["windows"]], [(None, at(70)), ("Fable", at(70))])

    def test_claude_extra_usage(self):
        def extra(used):
            return {"is_enabled": True, "used_credits": used, "monthly_limit": 7000, "currency": "EUR"}

        p = self.fetch("claude", {"extra_usage": extra(7008)})
        self.assertEqual((p["notes"][0]["text"], p["notes"][0]["warn"]), ("Extra €70 spent", True))
        self.assertTrue(p["extraSpent"])
        p = self.fetch("claude", {"extra_usage": extra(1250)})
        self.assertEqual((p["notes"][0]["text"], p["notes"][0]["warn"]), ("€12.50 of €70 extra", False))
        self.assertFalse(p["extraSpent"])

    def test_antigravity(self):
        def bucket(name, span, left, hours=None):
            b = {"id": name, "window": span, "remaining_fraction": left}
            return b if hours is None else {**b, "reset_time": at(hours)}

        def groups(gemini, claude):
            found = [
                {"name": "Gemini Models", "buckets": gemini},
                {"name": "Claude and GPT models", "buckets": claude},
            ]
            return {"status": "SUCCESS", "command": {"name": "usage", "data": {"groups": found}}}

        # What a fresh account answers: a reset a whole window away, or none at all.
        p = self.fetch(
            "antigravity",
            groups(
                [bucket("gemini-weekly", "weekly", 1, 168), bucket("gemini-5h", "5h", 1, 5)],
                [bucket("3p-weekly", "weekly", 1), bucket("3p-5h", "5h", 1)],
            ),
        )
        self.assertEqual((p["windows"], p["absent"]), ([], {"5h": "idle", "7d": "idle", "30d": "none"}))
        # Claude's limit leaves the plan's own columns alone.
        p = self.fetch(
            "antigravity",
            groups([bucket("gemini-weekly", "weekly", 0.75, 70)], [bucket("3p-weekly", "weekly", 0.5, 60)]),
        )
        self.assertEqual(
            [(w["label"], w["slot"], w["scope"], w["usedPct"]) for w in p["windows"]],
            [("7d", "7d", None, 25.0), ("7d Claude and GPT", "7d", "Claude and GPT", 50.0)],
        )

    def test_google_ai_ultra(self):
        answer = {
            "remainingPercentage": 62.5,
            "resetTime": at(300),
            "modelUsages": [
                {"modelId": "gemini-helium", "usedPercentage": 20},
                {"modelId": "gemini-4-neon", "usedPercentage": 80},
            ],
        }
        (w,) = self.fetch("google-ai-ultra", answer)["windows"]
        self.assertEqual((w["slot"], w["usedPct"]), ("30d", 37.5))
        self.assertEqual(w["detail"], "of it gemini-4-neon 80%, gemini-helium 20%")
        # An exhausted allowance comes without its zero.
        (w,) = self.fetch("google-ai-ultra", {"resetTime": at(300)})["windows"]
        self.assertEqual((w["usedPct"], w["pace"]), (100.0, "exhausted"))

    def test_opencode_rolling_window_is_idle_until_used(self):
        def usage(percent, hours):
            return {"usage": {"rolling": {"percent": percent, "resetsAt": at(hours)}}}

        self.assertEqual(self.fetch("opencode-go", usage(0, 5))["absent"]["5h"], "idle")
        # Under half a percent rounds to 0, but a window that is counting down is open.
        self.assertNotIn("5h", self.fetch("opencode-go", usage(0, 3))["absent"])

    def test_command_code(self):
        def answer(url, *_):
            if url.endswith("credits"):
                return {
                    "credits": {"monthlyCredits": 11.01, "monthlyCreditsGranted": 70},
                    "windowLimits": {
                        "fiveHour": {"cap": 14, "used": 0, "resetAt": 0},
                        "weekly": {"cap": 35, "used": 2.79, "resetAt": at(58)},
                    },
                }
            return {"data": {"currentPeriodStart": at(-600), "currentPeriodEnd": at(66)}}

        p = self.fetch("command-code", answer)
        self.assertEqual(p["absent"], {"5h": "idle"})
        # pi's router reads the slot, and takes a missing one as untouched.
        self.assertEqual([(w["label"], w["slot"]) for w in p["windows"]], [("7d", "7d"), ("month", "30d")])
        self.assertEqual(p["notes"][0]["text"], "$58.99 of $70 used")

    def test_mistral_budget_windows(self):
        api = {
            "currency": "EUR",
            "initial_budget": 18,
            "reset_at": at(300),
            "usage_percentage": 12.5,
            "windows": [
                {"name": "month", "usage_percentage": 12.5, "resets_at": at(300), "used": 2.25, "amount": 18},
                {"name": "week", "usage_percentage": 40, "resets_at": at(70), "used": 1.6, "amount": 4},
                {"name": "5h", "usage_percentage": 0, "resets_at": None, "counts_for": "user"},
            ],
        }
        p = self.fetch("mistral", {"api_budget": api, "vibe_budget": {"usage_percentage": "30"}})
        self.assertEqual([(w["label"], w["usedPct"]) for w in p["windows"]], [("month", 12.5), ("7d", 40.0)])
        self.assertEqual(p["windows"][0]["detail"], "€2.25 of €18 used")
        self.assertEqual(p["absent"], {"5h": "idle"})
        self.assertEqual(p["notes"][0]["text"], "Vibe 30%")

    def test_mistral_month_without_windows(self):
        # The documented example: strings, no currency and no windows.
        api = {"initial_budget": "300", "reset_at": at(300), "usage_percentage": "42.5"}
        p = self.fetch("mistral", {"api_budget": api, "vibe_budget": api})
        self.assertEqual([(w["label"], w["slot"], w["usedPct"]) for w in p["windows"]], [("month", "30d", 42.5)])


class Collect(unittest.TestCase):
    def test_a_failed_part_leaves_its_host_fresh(self):
        def host(_):
            return {"windows": [ai_usage.window("7d", 35, at(70), timedelta(days=7))]}

        def part(_):
            raise ai_usage.FetchError("HTTP 401")

        config = {
            "providers": [
                {"id": "claude", "kind": "host", "name": "Claude"},
                {"id": "anthropic", "kind": "part", "name": "API credit", "partOf": "claude"},
            ]
        }
        with (
            tempfile.TemporaryDirectory() as d,
            mock.patch.dict("os.environ", {"XDG_CACHE_HOME": d}),
            mock.patch.dict(ai_usage.FETCHERS, {"host": host, "part": part}),
        ):
            result = ai_usage.collect(config, refresh=True)
        json.dumps(result)
        (claude,) = result["providers"]
        self.assertIsNone(claude["error"])
        self.assertEqual(claude["notes"][0]["text"], "API credit not updated")
        self.assertIn("HTTP 401", ai_usage.render(result, color=False))


if __name__ == "__main__":
    unittest.main()
