#!/usr/bin/env python3
"""Print quota windows (and credit balances) for AI agent subscriptions.

Output is a table, or JSON with --json.

Providers come from $XDG_CONFIG_HOME/ai-usage/config.json (written by the
ai-usage home-manager leaf). Each provider's last result is cached per id for
CACHE_TTL; a failed fetch serves the cached result marked stale. Credentials
are only ever read, never refreshed or written.
"""

import argparse
import calendar
import email.utils
import hashlib
import json
import os
import subprocess
import sys
import urllib.error
import urllib.request
from collections.abc import Callable, Iterator
from concurrent.futures import ThreadPoolExecutor
from datetime import UTC, datetime, timedelta
from pathlib import Path
from typing import Any, Literal, NotRequired, TypedDict

CACHE_TTL = timedelta(minutes=2)
# Bump when the cached entry shape changes, so an upgrade discards old entries.
CACHE_VERSION = 6
TIMEOUT = 10
# Projections from the first few % of a window, or from trivial usage, are noise.
MIN_ELAPSED_PCT = 5
MIN_USED_PCT = 10
# The widget's columns. `label` is display text ("month"); pi's router and the widget
# read the canonical `slot`.
SLOTS = ("5h", "7d", "30d")
CURRENCY_SYMBOLS = {"EUR": "€", "USD": "$", "GBP": "£"}
# The AI Ultra plan's allowance for third-party apps.
GOOGLE_PLAN_USAGE_URL = "https://generativelanguage.googleapis.com/v1alpha:getUsagePerUserQuota"
# agy starts up and asks Google, so it gets longer than a plain request.
AGY_TIMEOUT = 30
# `agy usage` bucket windows: (label, length).
ANTIGRAVITY_WINDOWS = {"5h": ("5h", timedelta(hours=5)), "weekly": ("7d", timedelta(days=7))}
# Base monthly grants, used only when the credits response omits its grant total.
# Promotional model allowances draw from these pools; they do not increase the grant.
COMMAND_CODE_MONTHLY_GRANTS = {
    "individual-go": 10,
    "individual-go-v1": 10,
    "individual-goat": 70,
    "individual-pro": 30,
    "individual-pro-v1": 80,
    "individual-max": 150,
    "individual-ultra": 300,
    "teams-pro": 40,
}

# A decoded JSON object from a server, a credential file or the cache.
type Json = dict[str, Any]
# A provider's entry in config.json, as the home-manager leaf writes it.
type Provider = dict[str, Any]
# A timedelta, or "month" for a calendar month.
type Length = timedelta | Literal["month"]
type Pace = Literal["under", "over", "exhausted"]


class Window(TypedDict):
    label: str
    usedPct: float
    startsAt: str
    resetsAt: str
    slot: str | None
    scope: str | None
    detail: str | None


class PacedWindow(Window):
    elapsedPct: float
    projectedPct: int | None
    runsOutAt: str | None
    pace: Pace


class Note(TypedDict):
    text: str
    detail: str
    warn: bool


class Fetched(TypedDict):
    """What a fetcher returns for one provider."""

    windows: list[Window]
    absent: NotRequired[dict[str, str]]
    notes: NotRequired[list[Note]]
    extraSpent: NotRequired[bool]


class Entry(TypedDict, total=False):
    """A provider's cache entry: the last fetch's result, plus when and how it went."""

    attemptedAt: str
    fetchedAt: str | None
    error: str | None
    retryAt: str
    version: int
    windows: list[Window]
    absent: dict[str, str]
    notes: list[Note]
    extraSpent: bool


class Shaped(TypedDict):
    """A provider's entry in the output."""

    id: str
    name: str
    short: str
    icon: str | None
    badge: str | None
    fetchedAt: str | None
    stale: bool
    error: str | None
    windows: list[PacedWindow]
    absent: dict[str, str]
    notes: list[Note]
    extraSpent: bool


class Result(TypedDict):
    generatedAt: str
    providers: list[Shaped]


class FetchError(Exception):
    """A provider fetch that failed; `retry_after` is the wait the server asked for."""

    def __init__(self, message: str, retry_after: float | None = None) -> None:
        super().__init__(message)
        self.retry_after = retry_after


def now() -> datetime:
    return datetime.now(UTC)


def parse_time(value: str) -> datetime:
    return datetime.fromisoformat(value)


def month_before(t: datetime) -> datetime:
    year, month = (t.year, t.month - 1) if t.month > 1 else (t.year - 1, 12)
    # Clamp to the shorter month (e.g. 31 Mar -> 28/29 Feb).
    return t.replace(year=year, month=month, day=min(t.day, calendar.monthrange(year, month)[1]))


def month_after(t: datetime) -> datetime:
    year, month = (t.year, t.month + 1) if t.month < 12 else (t.year + 1, 1)
    return t.replace(year=year, month=month, day=min(t.day, calendar.monthrange(year, month)[1]))


def money(amount: float, currency: str) -> str:
    text = f"{amount:.2f}".removesuffix(".00")
    symbol = CURRENCY_SYMBOLS.get(currency)
    return f"{symbol}{text}" if symbol else f"{text} {currency}".rstrip()


def keeps(p: Provider, key: str) -> bool:
    """A provider's `windows` list, when present, is the allowlist of raw window keys."""
    wanted = p.get("windows")
    return not wanted or key in wanted


def slot_for(seconds: float) -> str:
    """The widget column a window of this length goes in: short, weekly or monthly."""
    if seconds <= 86400:
        return "5h"
    return "7d" if seconds < 28 * 86400 else "30d"


def window(
    label: str,
    used_pct: float,
    resets_at: str | datetime,
    length: Length,
    detail: str | None = None,
    starts: datetime | None = None,
    scope: str | None = None,
    slot: str | None = "length",
) -> Window:
    """A quota window; `length` is a timedelta, or "month" for a calendar month.

    `scope` names the model a limit is for, None when it covers the whole plan. `slot`
    follows from the length; None keeps money that merely renews out of the columns.
    """
    resets = parse_time(resets_at) if isinstance(resets_at, str) else resets_at
    if starts is None:
        starts = month_before(resets) if length == "month" else resets - length
    if slot == "length":
        slot = "30d" if length == "month" else slot_for(length.total_seconds())
    return {
        "label": label,
        "usedPct": round(float(used_pct), 1),
        "startsAt": starts.isoformat(),
        "resetsAt": resets.isoformat(),
        "slot": slot,
        "scope": scope,
        "detail": detail,
    }


def note(text: str, detail: str | None = None, warn: bool = False) -> Note:
    """A line about money or a partial failure, short enough to sit under the account's name."""
    return {"text": text, "detail": detail or text, "warn": warn}


def retry_after(error: urllib.error.HTTPError) -> float | None:
    """Seconds from a Retry-After header, which is either a count or an HTTP date."""
    value = error.headers.get("Retry-After") if error.headers else None
    if not value:
        return None
    try:
        return max(0.0, float(value))
    except ValueError:
        pass
    try:
        when = email.utils.parsedate_to_datetime(value)
    except TypeError, ValueError:
        return None
    return max(0.0, (when - now()).total_seconds())


def http_json(url: str, headers: dict[str, str], timeout: float = TIMEOUT) -> Json:
    req = urllib.request.Request(url, headers=headers)
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            return json.load(resp)
    except urllib.error.HTTPError as e:
        raise FetchError(f"HTTP {e.code}", retry_after=retry_after(e)) from e
    except (urllib.error.URLError, TimeoutError) as e:
        raise FetchError(f"network: {getattr(e, 'reason', e)}") from e
    except json.JSONDecodeError as e:
        raise FetchError("response is not JSON") from e


def claude_credentials(config_dir: str) -> Json:
    if sys.platform == "darwin":
        default = Path.home() / ".claude"
        service = "Claude Code-credentials"
        # Claude Code suffixes the Keychain item for a non-default CLAUDE_CONFIG_DIR.
        if Path(config_dir) != default:
            service += "-" + hashlib.sha256(config_dir.encode()).hexdigest()[:8]
        found = subprocess.run(
            ["security", "find-generic-password", "-s", service, "-w"],
            capture_output=True,
            text=True,
            check=False,
        )
        if found.returncode == 0:
            return json.loads(found.stdout)
    path = Path(config_dir) / ".credentials.json"
    try:
        return json.loads(path.read_text())
    except FileNotFoundError as e:
        raise FetchError("not logged in") from e


def claude_model_limits(data: Json) -> Iterator[tuple[str, float, str]]:
    """Weekly limits on one model: (model, percent, resets_at).

    Newer answers carry them only in the `limits` list, which has no documentation;
    Claude Code's own /usage is the reference to compare with.
    """
    weekly_reset = (data.get("seven_day") or {}).get("resets_at")
    for limit in data.get("limits") or []:
        model = ((limit.get("scope") or {}).get("model") or {}).get("display_name")
        # An untouched one has no reset of its own; it shares the week's.
        resets = limit.get("resets_at") or weekly_reset
        if model and limit.get("group", "weekly") == "weekly" and limit.get("percent") is not None and resets:
            yield model, limit["percent"], resets


def fetch_claude(p: Provider) -> Fetched:
    oauth = claude_credentials(p["configDir"]).get("claudeAiOauth") or {}
    token = oauth.get("accessToken")
    if not token:
        raise FetchError("not logged in")
    # Refreshing would rotate Claude Code's refresh token; wait for it to refresh instead.
    if oauth.get("expiresAt", 0) / 1000 < now().timestamp():
        raise FetchError("token expired; run claude to refresh it")
    data = http_json(
        "https://api.anthropic.com/api/oauth/usage",
        {
            "Authorization": f"Bearer {token}",
            "anthropic-beta": "oauth-2025-04-20",
            "User-Agent": f"claude-code/{p.get('clientVersion', '2.1.0')}",
        },
    )
    windows: list[Window] = []
    absent: dict[str, str] = {}
    for key, label, length in [
        ("five_hour", "5h", timedelta(hours=5)),
        ("seven_day", "7d", timedelta(days=7)),
    ]:
        if not keeps(p, key):
            continue
        w = data.get(key) or {}
        if w.get("utilization") is not None and w.get("resets_at"):
            windows.append(window(label, w["utilization"], w["resets_at"], length))
        elif w.get("utilization") is not None:
            # A window opens with its first message: until then it has no reset time.
            absent[label] = "idle"
        elif not data.get("seven_day"):
            absent[label] = "unreported"
        # Else null beside a weekly limit: the plan has none, and /usage leaves it out too.
    for model, percent, resets in claude_model_limits(data):
        windows.append(window(f"7d {model}", percent, resets, timedelta(days=7), scope=model))
    notes: list[Note] = []
    extra = data.get("extra_usage") or {}
    if extra.get("is_enabled"):
        # Amounts are in minor currency units.
        used = (extra.get("used_credits") or 0) / 100
        limit = (extra.get("monthly_limit") or 0) / 100
        currency = extra.get("currency") or ""
        spent = 0 < limit <= used
        notes.append(
            note(
                f"Extra {money(limit, currency)} spent"
                if spent
                else f"{money(used, currency)} of {money(limit, currency)} extra",
                f"{money(used, currency)} of {money(limit, currency)} extra usage this month",
                warn=spent,
            )
        )
    return {"windows": windows, "absent": absent, "notes": notes, "extraSpent": bool(notes and notes[0]["warn"])}


def fetch_opencode_go(p: Provider) -> Fetched:
    token = Path(p["keyFile"]).read_text().strip()
    data = http_json(
        "https://opencode.ai/zen/go/v1/usage",
        {"Authorization": f"Bearer {token}", "User-Agent": "ai-usage"},
    )
    usage = data.get("usage") or {}
    windows: list[Window] = []
    absent: dict[str, str] = {}
    spans: list[tuple[str, str, Length, str]] = [
        ("rolling", "5h", timedelta(hours=5), "5h"),
        ("weekly", "7d", timedelta(days=7), "7d"),
        ("monthly", "month", "month", "30d"),
    ]
    for key, label, length, slot in spans:
        if not keeps(p, key):
            continue
        w = usage.get(key)
        if not w or w.get("percent") is None or not w.get("resetsAt"):
            absent[slot] = "unreported"
        elif (
            key == "rolling"
            and not w["percent"]
            and parse_time(w["resetsAt"]) - now() > timedelta(hours=5) - timedelta(minutes=1)
        ):
            # Untouched, its reset is always five hours from the request: no window is open.
            absent[slot] = "idle"
        else:
            windows.append(window(label, w["percent"], w["resetsAt"], length))
    return {"windows": windows, "absent": absent}


def fetch_anthropic_credits(p: Provider) -> Fetched:
    """Live balance of the Console's promotional credit grants (the Max plan's API credit).

    Anthropic has no API-key route to the balance, so this reads the Console's own
    undocumented endpoint with the browser `sessionKey` cookie. The Admin cost report
    is no substitute: it only covers finished UTC days.
    """
    session = Path(p["sessionKeyFile"]).read_text().strip()
    try:
        data = http_json(
            f"https://platform.claude.com/api/organizations/{p['orgId']}/prepaid/credits",
            {"Cookie": f"sessionKey={session}", "User-Agent": "ai-usage"},
        )
    except FetchError as e:
        if str(e) in ("HTTP 401", "HTTP 403"):
            raise FetchError(f"console session rejected ({e}); refresh the sessionKey secret") from e
        raise
    grants = [g for g in data.get("promo_tranches") or [] if parse_time(g["expires_at"]) > now()]
    if not grants:
        raise FetchError("no credit grant")
    # Each renewal grants a month's credit, and the last grant lives a few days into
    # the next. The newest is this month's allowance; summing them would double it.
    current = max(grants, key=lambda g: parse_time(g["granted_at"]))
    # Minor units, like the top-level `amount`.
    allowance = current["granted_amount_minor_units"] / 100
    spent = allowance - current["remaining_amount_minor_units"] / 100
    remaining = sum(g["remaining_amount_minor_units"] for g in grants) / 100
    currency = current.get("currency") or "USD"
    starts = parse_time(current["granted_at"])
    # The next grant lands a month after this one. `expires_at` is days later, and
    # `shown_expires_at` an hour early.
    resets = min(month_after(starts), parse_time(current["expires_at"]))
    used = spent / allowance * 100 if allowance else 0
    detail = f"{money(spent, currency)} of {money(allowance, currency)} spent"
    # What an older grant still holds is spent first, on top of the allowance.
    left_over = remaining - (allowance - spent)
    if left_over > 0:
        detail += f", {money(left_over, currency)} left over"
    return {
        "windows": [window("credit", used, resets, "month", detail, starts, slot=None)],
        "notes": [
            note(
                f"{money(remaining, currency)} API credit",
                f"API credit: {detail}, renews {resets.astimezone():%d %b}",
                warn=remaining <= 0,
            )
        ],
    }


def number(value: object) -> float | None:
    """A quota amount, some of which a server writes as dollars ("$2.10")."""
    try:
        return float(str(value).lstrip("$").strip())
    except TypeError, ValueError:
        return None


def command_code_time(value: object) -> datetime | None:
    """Command Code writes timestamps as ISO strings, seconds, or milliseconds."""
    numeric = number(value)
    if numeric is not None:
        if numeric <= 0:
            return None
        return datetime.fromtimestamp(numeric / 1000 if numeric > 10_000_000_000 else numeric, UTC)
    try:
        return parse_time(str(value))
    except ValueError, AttributeError:
        return None


def fetch_command_code(p: Provider) -> Fetched:
    """The plan's rolling limits and monthly grant from the CLI's billing routes.

    The credits response is required. The subscription response only adds the
    billing period, so a failure there must not hide the rolling limits.
    """
    key = Path(p["keyFile"]).read_text().strip()
    headers = {"Authorization": f"Bearer {key}", "Accept": "application/json", "User-Agent": "ai-usage"}
    base = "https://api.commandcode.ai/alpha/billing"
    # These routes can each take several seconds; keep the widget's total wait bounded.
    with ThreadPoolExecutor(max_workers=2) as pool:
        credits_request = pool.submit(http_json, f"{base}/credits", headers, 15)
        subscription_request = pool.submit(http_json, f"{base}/subscriptions", headers, 15)
        data = credits_request.result()
        try:
            subscription = subscription_request.result()
        except FetchError:
            subscription = None

    credits = data.get("credits")
    if not isinstance(credits, dict):
        raise FetchError("credits response has no credits object")
    remaining = number(credits.get("monthlyCredits"))
    if remaining is None:
        raise FetchError("credits response has no monthly balance")

    limits = data.get("windowLimits") or credits.get("windowLimits") or {}
    windows: list[Window] = []
    absent: dict[str, str] = {}
    for key, label, length in (
        ("fiveHour", "5h", timedelta(hours=5)),
        ("weekly", "7d", timedelta(days=7)),
    ):
        limit = limits.get(key) if isinstance(limits, dict) else None
        if not isinstance(limit, dict):
            continue
        cap = number(limit.get("cap"))
        used = number(limit.get("used"))
        resets = command_code_time(limit.get("resetAt"))
        # An untouched rolling window reports resetAt: 0, not a real reset time.
        if not cap or used is None:
            continue
        if resets is None:
            absent[label] = "idle"
            continue
        detail = f"{money(used, 'USD')} of {money(cap, 'USD')} used"
        windows.append(window(label, used / cap * 100, resets, length, detail))

    sub = (subscription or {}).get("data") or {}
    grant = number(credits.get("monthlyCreditsGranted")) or COMMAND_CODE_MONTHLY_GRANTS.get(sub.get("planId"))
    resets = command_code_time(sub.get("currentPeriodEnd"))
    has_monthly = bool(grant and 0 <= remaining <= grant and resets)
    if has_monthly:
        starts = command_code_time(sub.get("currentPeriodStart"))
        used = grant - remaining
        detail = f"{money(used, 'USD')} of {money(grant, 'USD')} used"
        windows.append(window("month", used / grant * 100, resets, "month", detail, starts))
        notes = [note(detail)]
    else:
        # A money-only balance is still useful when the API omits the grant or period.
        absent["30d"] = "unreported"
        notes = [
            note(f"{money(remaining, 'USD')} credits left", f"{money(remaining, 'USD')} monthly credits remaining")
        ]

    purchased = number(credits.get("purchasedCredits")) or 0
    if purchased > 0:
        notes.append(
            note(f"{money(purchased, 'USD')} on-demand", f"{money(purchased, 'USD')} on-demand credits available")
        )
    return {"windows": windows, "absent": absent, "notes": notes}


def pi_credentials(p: Provider, provider: str) -> Json:
    """An OAuth credential pi stored with `/login`.

    Reading only, like fetch_claude: pi refreshes the token itself, and refreshing
    here would rotate the refresh token out from under it.
    """
    try:
        auth = json.loads(Path(p["authFile"]).read_text())
    except FileNotFoundError:
        auth = {}
    except json.JSONDecodeError:
        raise FetchError("auth.json is not JSON") from None
    cred = auth.get(provider) or {}
    if cred.get("type") != "oauth" or not cred.get("access"):
        raise FetchError(f"not logged in (run /login {provider} in pi)")
    if cred.get("expires", 0) / 1000 < now().timestamp():
        raise FetchError("token expired; run pi to refresh it")
    return cred


def fetch_google_ai_ultra(p: Provider) -> Fetched:
    """The AI Ultra plan's monthly allowance for third-party apps, which pi spends.

    Separate from Antigravity's quota, and shared with any other app on the plan.
    Google documents no endpoint; this is the one its eligible apps read.
    """
    cred = pi_credentials(p, "google-ai-ultra")
    try:
        data = http_json(GOOGLE_PLAN_USAGE_URL, {"Authorization": f"Bearer {cred['access']}", "User-Agent": "ai-usage"})
    except FetchError as e:
        if str(e) == "HTTP 401":
            raise FetchError("login rejected; run /login google-ai-ultra in pi") from e
        raise
    if not data.get("resetTime"):
        raise FetchError("no allowance in the answer")
    # The server leaves out zeros, so a missing percentage is an empty allowance.
    remaining = number(data.get("remainingPercentage", 0))
    if remaining is None:
        raise FetchError("unreadable allowance in the answer")
    shares = [(number(m.get("usedPercentage")) or 0, m.get("modelId")) for m in data.get("modelUsages") or []]
    # Each model's share of what was used, not of the allowance.
    detail = ", ".join(f"{model} {share:.0f}%" for share, model in sorted(shares, reverse=True) if share and model)
    used = window("month", 100 - remaining, data["resetTime"], "month", f"of it {detail}" if detail else None)
    return {"windows": [used]}


def agy_usage(p: Provider) -> Json:
    """What `agy usage --json` prints: agy reads its own login, which its terms keep other programs from using."""
    try:
        run = subprocess.run(
            [p.get("agy", "agy"), "--log-file", os.devnull, "usage", "--json"],
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
            check=False,
            timeout=AGY_TIMEOUT,
            env={**os.environ, "AGY_CLI_DISABLE_AUTO_UPDATE": "true"},
        )
    except FileNotFoundError as e:
        raise FetchError("agy is not installed") from e
    except subprocess.TimeoutExpired as e:
        raise FetchError(f"agy usage took over {AGY_TIMEOUT}s") from e
    if "sign in" in run.stderr.lower():
        raise FetchError("not logged in (run agy)")
    if run.returncode:
        raise FetchError(f"agy usage failed (exit {run.returncode})")
    try:
        return json.loads(run.stdout)
    except json.JSONDecodeError as e:
        raise FetchError("agy usage did not print JSON") from e


def fetch_antigravity(p: Provider) -> Fetched:
    """Antigravity's 5-hour and weekly limits, kept per group of models.

    The Gemini group is the plan's own; the others (Claude) are limits on those models.
    """
    groups = ((agy_usage(p).get("command") or {}).get("data") or {}).get("groups")
    if not isinstance(groups, list):
        raise FetchError("no quota groups in the answer")
    windows: list[Window] = []
    absent: dict[str, str] = {}
    for group in groups:
        for bucket in group.get("buckets") or []:
            known = ANTIGRAVITY_WINDOWS.get(bucket.get("window"))
            if not known or bucket.get("disabled"):
                continue
            label, length = known
            scope = (
                None if bucket.get("id") in ("gemini-5h", "gemini-weekly") else group["name"].removesuffix(" models")
            )
            left = number(bucket.get("remaining_fraction"))
            resets = bucket.get("reset_time")
            # Untouched, its reset is absent or always a whole window from the request: none is open.
            idle = left == 1 and (not resets or parse_time(resets) - now() > length - timedelta(minutes=1))
            if left is not None and resets and not idle:
                name = f"{label} {scope}" if scope else label
                windows.append(window(name, (1 - left) * 100, resets, length, scope=scope))
            elif not scope:
                absent[label] = "idle" if idle else "unreported"
    if not windows and not absent:
        raise FetchError("no quota windows in the answer")
    return {"windows": windows, "absent": absent}


def fetch_copilot(p: Provider) -> Fetched:
    token = subprocess.run(
        [p.get("gh", "gh"), "auth", "token"], capture_output=True, text=True, check=False
    ).stdout.strip()
    if not token:
        raise FetchError("gh not logged in")
    data = http_json(
        "https://api.github.com/copilot_internal/user",
        {
            "Authorization": f"token {token}",
            "Accept": "application/json",
            # copilot_internal answers only editor clients.
            "Editor-Version": "vscode/1.105.0",
            "User-Agent": "GitHubCopilotChat/0.32.0",
        },
    )
    premium = (data.get("quota_snapshots") or {}).get("premium_interactions") or {}
    reset = data.get("quota_reset_date_utc") or data.get("quota_reset_date")
    windows: list[Window] = []
    notes: list[Note] = []
    if premium and not premium.get("unlimited") and reset:
        used = 100 - float(premium.get("percent_remaining", 100))
        total = premium.get("entitlement", 0)
        detail = f"{total - premium.get('remaining', 0):g} / {total:g} premium requests"
        windows.append(window("month", used, reset, "month", detail))
        count = premium.get("overage_count") or 0
        if count:
            notes.append(note(f"{count:g} over quota", f"{count:g} overage requests this month", warn=True))
    return {"windows": windows, "notes": notes}


def kimi_reset(data: Json, t: datetime) -> datetime | None:
    """A pool's turnover: an absolute timestamp, or a number of seconds from now.

    A value that is neither leaves the pool unreadable, so the caller skips that
    window rather than failing the whole fetch.
    """
    for key in ("reset_time", "resetTime", "reset_at", "resetAt"):
        value = data.get(key)
        if value is None:
            continue
        try:
            return parse_time(str(value))
        except ValueError:
            continue
    for key in ("reset_in", "resetIn", "ttl"):
        seconds = number(data.get(key))
        if seconds and seconds > 0:
            return t + timedelta(seconds=seconds)
    return None


def kimi_pool(pool: object, t: datetime) -> tuple[float, datetime] | None:
    """(used_pct, resets_at) from a `usages` entry, whose `used_ratio` is 0-1."""
    if not isinstance(pool, dict):
        return None
    ratio = number(pool.get("used_ratio"))
    resets = kimi_reset(pool, t)
    if ratio is None or resets is None:
        return None
    # 1.0 is 100% used; a payload that spells the ratio as a percent is tolerated.
    return (ratio if ratio <= 1 else ratio / 100) * 100, resets


# (seconds, label, used_pct, resets_at, length, text): see kimi_window.
type KimiRow = tuple[float, str, float, datetime, Length, str]


def kimi_window(entry: Json, detail: Json, t: datetime) -> KimiRow | None:
    """A `limits` entry as (seconds, label, used_pct, resets_at, length, text).

    `seconds` orders windows from shortest to longest and `text` is the "used of
    limit" line. The window names its own size
    (`{"duration": 300, "timeUnit": "TIME_UNIT_MINUTE"}`), so a plan that adds or
    drops one needs no change here.
    """
    span = entry.get("window")
    if not isinstance(span, dict):
        span = {}
    duration = number(span.get("duration"))
    unit = str(span.get("timeUnit") or span.get("unit") or "").upper()
    if duration:
        if "MINUTE" in unit:
            length, seconds = timedelta(minutes=duration), duration * 60
            label = f"{duration / 60:g}h"
        elif "HOUR" in unit:
            length, seconds = timedelta(hours=duration), duration * 3600
            label = f"{duration:g}h"
        elif "DAY" in unit:
            length, seconds = timedelta(days=duration), duration * 86_400
            label = f"{duration:g}d"
        elif "MONTH" in unit:
            length, seconds, label = "month", duration * 30 * 86_400, "month"
        else:
            return None
    else:
        return None

    limit = number(detail.get("limit"))
    used = number(detail.get("used"))
    if used is None and limit is not None:
        remaining = number(detail.get("remaining"))
        used = None if remaining is None else limit - remaining
    resets = kimi_reset(detail, t) or kimi_reset(entry, t)
    if used is None or not limit or resets is None:
        return None
    text = f"{used:g} of {limit:g} used"
    return seconds, label, used / limit * 100, resets, length, text


def kimi_limits(entries: list[Json] | None, t: datetime) -> list[Window]:
    rows: list[KimiRow] = []
    for entry in entries or []:
        if not isinstance(entry, dict):
            continue
        detail = entry.get("detail")
        if not isinstance(detail, dict):
            detail = entry
        row = kimi_window(entry, detail, t)
        if row:
            rows.append(row)
    rows.sort(key=lambda row: row[0])
    return [window(label, used, resets, length, text) for _, label, used, resets, length, text in rows]


def fetch_kimi_coding(p: Provider) -> Fetched:
    """The Kimi Code plan's quota on /coding/v1/usages: the rolling five-hour
    rate window and the monthly pool every membership feature shares.

    Both are `usages` entries, a 0-1 `used_ratio` plus an absolute `reset_time`.
    The `limits` array beside them repeats the five-hour window in
    used/remaining form, so it is only the fallback for an older payload.
    """
    key = Path(p["keyFile"]).read_text().strip()
    data = http_json(
        "https://api.kimi.com/coding/v1/usages",
        {"Authorization": f"Bearer {key}", "User-Agent": "ai-usage"},
    )
    t = now()
    pools = data.get("usages")
    if not isinstance(pools, dict):
        pools = {}
    windows: list[Window] = []
    absent: dict[str, str] = {}
    for name, label, length, slot in (
        ("limit_5h", "5h", timedelta(hours=5), "5h"),
        ("limit_month_total", "month", "month", "30d"),
    ):
        pool = kimi_pool(pools.get(name), t)
        if pool is None:
            # Everything shares the monthly pool; the Code-only counter is the
            # same quota under another name, so either one will do.
            pool = kimi_pool(pools.get("limit_month_code"), t) if length == "month" else None
        if pool is None:
            absent[slot] = "unreported"
            continue
        used, resets = pool
        windows.append(window(label, used, resets, length))
    if not windows:
        windows = kimi_limits(data.get("limits"), t)
    if not windows:
        raise FetchError("no quota windows in the answer")
    return {"windows": windows, "absent": absent}


MISTRAL_WINDOWS: dict[str, tuple[str, Length]] = {
    "5h": ("5h", timedelta(hours=5)),
    "week": ("7d", timedelta(days=7)),
    "month": ("month", "month"),
    "seat_month": ("month", "month"),
}


def mistral_detail(entry: Json, currency: str) -> str | None:
    used, amount = number(entry.get("used")), number(entry.get("amount"))
    if used is None or not amount:
        return None
    return f"{money(used, currency)} of {money(amount, currency)} used"


def fetch_mistral(p: Provider) -> Fetched:
    """The plan's API allowance, which pi spends, from the beta billing route.

    The budget's own `windows` carry the 5h, weekly and monthly limits; the budget's
    top-level percentage is the month alone, the fallback when none are listed. The
    Vibe allowance is a separate pool, so it is only a note.
    """
    key = Path(p["keyFile"]).read_text().strip()
    try:
        data = http_json(
            "https://api.mistral.ai/v1/billing/budget",
            {"x-api-key": key, "Accept": "application/json", "User-Agent": "ai-usage"},
        )
    except FetchError as e:
        if str(e) == "HTTP 403":
            raise FetchError("HTTP 403: the key's user has no seat with a budget") from e
        raise
    api = data.get("api_budget")
    if not isinstance(api, dict):
        raise FetchError("budget response has no api_budget")
    currency = api.get("currency") or ""
    windows: list[Window] = []
    absent: dict[str, str] = {}
    for entry in api.get("windows") or []:
        known = MISTRAL_WINDOWS.get(entry.get("name"))
        used = number(entry.get("usage_percentage"))
        if not known or used is None:
            continue
        label, length = known
        slot = "30d" if isinstance(length, str) else slot_for(length.total_seconds())
        if not entry.get("resets_at"):
            # A per-user window opens with that user's next request.
            absent[slot] = "idle"
            continue
        windows.append(window(label, used, entry["resets_at"], length, mistral_detail(entry, currency)))
    used = number(api.get("usage_percentage"))
    if not any(w["slot"] == "30d" for w in windows) and used is not None and api.get("reset_at"):
        initial = number(api.get("initial_budget"))
        detail = f"{money(initial, currency)} allowance" if initial else None
        windows.append(window("month", used, api["reset_at"], "month", detail))
    if not windows:
        raise FetchError("no budget windows in the answer")

    notes: list[Note] = []
    vibe = data.get("vibe_budget")
    vibe_used = number((vibe or {}).get("usage_percentage"))
    if vibe_used is not None:
        notes.append(note(f"Vibe {vibe_used:.0f}%", f"Vibe allowance {vibe_used:.1f}% used this month"))
    return {"windows": windows, "absent": absent, "notes": notes}


FETCHERS: dict[str, Callable[[Provider], Fetched]] = {
    "mistral": fetch_mistral,
    "claude": fetch_claude,
    "anthropic-credits": fetch_anthropic_credits,
    "antigravity": fetch_antigravity,
    "google-ai-ultra": fetch_google_ai_ultra,
    "opencode-go": fetch_opencode_go,
    "command-code": fetch_command_code,
    "kimi-coding": fetch_kimi_coding,
    "copilot": fetch_copilot,
}


def cache_dir() -> Path:
    base = os.environ.get("XDG_CACHE_HOME") or Path.home() / ".cache"
    return Path(base) / "ai-usage"


def read_cache(pid: str) -> Entry | None:
    try:
        entry = json.loads((cache_dir() / f"{pid}.json").read_text())
    except FileNotFoundError, json.JSONDecodeError:
        return None
    return entry if entry.get("version") == CACHE_VERSION else None


def write_cache(pid: str, entry: Entry) -> None:
    d = cache_dir()
    d.mkdir(parents=True, exist_ok=True)
    tmp = d / f".{pid}.{os.getpid()}.tmp"
    tmp.write_text(json.dumps({**entry, "version": CACHE_VERSION}))
    tmp.replace(d / f"{pid}.json")


def resolve(p: Provider, refresh: bool) -> Entry:
    """Cached or freshly fetched data for provider `p`, never raising.

    The TTL runs from the last attempt, so a failing provider isn't retried on
    every call; a failure keeps the last good windows and records the error. A
    server that answered with Retry-After is left alone until then even by a
    forced refresh, because asking again is only another 429.
    """
    cached = read_cache(p["id"])
    t = now()
    if cached and cached.get("retryAt") and parse_time(cached["retryAt"]) > t:
        return cached
    if cached and not refresh and t - parse_time(cached["attemptedAt"]) < CACHE_TTL:
        return cached
    try:
        entry: Entry = {
            "attemptedAt": t.isoformat(),
            "fetchedAt": t.isoformat(),
            "error": None,
            **FETCHERS[p["kind"]](p),
        }
    except Exception as e:  # noqa: BLE001 One provider's failure must not hide the others.
        msg = str(e) if isinstance(e, FetchError) else f"{type(e).__name__}: {e}"
        last: Entry = cached or {"fetchedAt": None, "windows": []}
        entry = last.copy()
        entry.pop("retryAt", None)
        entry.pop("version", None)
        entry.update({"attemptedAt": t.isoformat(), "error": msg})
        wait = getattr(e, "retry_after", None)
        if wait:
            entry["retryAt"] = (t + timedelta(seconds=wait)).isoformat()
            entry["error"] = f"{msg}, retrying in {human_delta(wait)}"
    write_cache(p["id"], entry)
    return entry


def pace(w: Window, t: datetime) -> PacedWindow:
    """Add the elapsed share, the linear projection to reset, and the pace status.

    Over pace means the projection passes 100%; `runsOutAt` is then when the
    current rate hits 100%.
    """
    start, end = parse_time(w["startsAt"]), parse_time(w["resetsAt"])
    total = (end - start).total_seconds()
    since = max(0.0, (t - start).total_seconds())
    elapsed = min(100.0, since / total * 100) if total > 0 else 100.0
    used = w["usedPct"]
    projected = used / elapsed * 100 if elapsed >= MIN_ELAPSED_PCT else None
    runs_out = None
    if used >= 100:
        status = "exhausted"
    elif projected is not None and projected > 100 and used >= MIN_USED_PCT:
        status = "over"
        runs_out = (start + timedelta(seconds=since * 100 / used)).isoformat()
    else:
        status = "under"
    return {
        **w,
        "elapsedPct": round(elapsed, 1),
        "projectedPct": None if projected is None else round(projected),
        "runsOutAt": runs_out,
        "pace": status,
    }


def shape(p: Provider, e: Entry, t: datetime) -> Shaped:
    """Provider `p`'s output entry from its cache entry `e`.

    `absent` says why a column has no window: "none" (the plan has no such limit), "idle"
    (it opens on first use) or "unreported".
    """
    windows = [pace(w, t) for w in e.get("windows", [])]
    error = e.get("error")
    filled = {w["slot"] for w in windows if not w["scope"]}
    return {
        "id": p["id"],
        "name": p["name"],
        "short": p.get("short", p["name"][:2]),
        "icon": p.get("icon"),
        "badge": p.get("badge"),
        "fetchedAt": e.get("fetchedAt"),
        # Stale: last good data served because the latest fetch failed.
        "stale": bool(error) and bool(windows),
        "error": error,
        "windows": windows,
        "absent": {slot: (e.get("absent") or {}).get(slot, "none") for slot in SLOTS if slot not in filled},
        "notes": e.get("notes") or [],
        "extraSpent": bool(e.get("extraSpent")),
    }


def fold(host: Shaped, part: Shaped) -> None:
    """Merge a `partOf` provider into its host: one entry, its windows after the host's.

    The two are fetched and cached apart, so a part that fails is only a note: the host's
    own numbers are still fresh.
    """
    host["windows"] += part["windows"]
    if part["error"]:
        host["notes"].append(note(f"{part['name']} not updated", f"{part['name']}: {part['error']}", warn=True))
    else:
        host["notes"] += part["notes"]


def collect(config: Json, refresh: bool) -> Result:
    providers = config.get("providers", [])
    with ThreadPoolExecutor(max_workers=max(1, len(providers))) as pool:
        entries = list(pool.map(lambda p: resolve(p, refresh), providers))
    t = now()
    out = {p["id"]: shape(p, e, t) for p, e in zip(providers, entries)}
    for p in providers:
        # Without its host in this run (`--provider <part>`), a part stands alone.
        if p.get("partOf") in out:
            fold(out[p["partOf"]], out.pop(p["id"]))
    return {"generatedAt": t.isoformat(), "providers": list(out.values())}


def human_delta(seconds: float) -> str:
    seconds = max(0, int(seconds))
    d, rem = divmod(seconds, 86400)
    h, rem = divmod(rem, 3600)
    m = rem // 60
    if d:
        return f"{d}d{h}h"
    if h:
        return f"{h}h{m:02d}m"
    return f"{m}m"


def render(result: Result, color: bool) -> str:
    def c(code: str, s: str) -> str:
        return f"\033[{code}m{s}\033[0m" if color else s

    pace_color: dict[Pace, str] = {"under": "32", "over": "33", "exhausted": "31"}
    t = parse_time(result["generatedAt"])
    lines: list[str] = []
    for p in result["providers"]:
        status = ""
        if p["error"]:
            status = c("33" if p["stale"] else "31", f"  {'stale: ' if p['stale'] else ''}{p['error']}")
        lines.append(c("1", p["name"]) + status)
        for w in p["windows"]:
            if w["slot"] is None:
                continue  # Its note below says the same.
            filled = round(min(100, w["usedPct"]) / 10)
            bar = c(pace_color[w["pace"]], "█" * filled) + c("2", "░" * (10 - filled))
            resets = parse_time(w["resetsAt"])
            left = human_delta((resets - t).total_seconds())
            when = resets.astimezone().strftime("%a %H:%M")
            projection = f"→{w['projectedPct']}%" if w["projectedPct"] is not None else ""
            if w["runsOutAt"]:
                projection += " out " + parse_time(w["runsOutAt"]).astimezone().strftime("%a %H:%M")
            lines.append(
                f"  {w['label']:<9} {bar} {w['usedPct']:5.1f}% "
                + c(pace_color[w["pace"]] if w["pace"] != "under" else "2", f"{projection:<20}")
                + c("2", f"{w.get('detail') or '':<12} resets {when} (in {left})")
            )
        for slot, why in p["absent"].items():
            if why != "none" and not p["error"]:
                lines.append(c("2", f"  {slot:<9} {'starts on first use' if why == 'idle' else 'not reported'}"))
        for n in p["notes"]:
            lines.append("  " + c("33" if n["warn"] else "2", n["detail"]))
    return "\n".join(lines)


def main() -> None:
    default_config = Path(os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config") / "ai-usage" / "config.json"
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--json", action="store_true", help="print JSON instead of a table")
    parser.add_argument("--refresh", action="store_true", help="ignore the cache TTL")
    parser.add_argument("--provider", action="append", help="fetch only this provider id (repeatable)")
    parser.add_argument("--config", type=Path, default=default_config)
    args = parser.parse_args()
    try:
        config = json.loads(args.config.read_text())
    except FileNotFoundError:
        sys.exit(f"ai-usage: no config at {args.config}")
    if args.provider:
        wanted = set(args.provider)
        config["providers"] = [p for p in config.get("providers", []) if p["id"] in wanted or p.get("partOf") in wanted]
    result = collect(config, args.refresh)
    if args.json:
        json.dump(result, sys.stdout)
        print()
    else:
        print(render(result, sys.stdout.isatty()))


if __name__ == "__main__":
    main()
