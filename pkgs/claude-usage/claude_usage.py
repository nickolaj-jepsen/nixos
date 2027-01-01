#!/usr/bin/env python3
"""Token totals from this machine's Claude Code transcripts, as CSV on stdout.

One row per hour, session, repository, model and agent kind. It reads the transcripts, so it decides
here what may leave the machine: numbers, a model name, the last 12 characters of a session id, and
a repository name only for the user's own repositories. No prompt, title, path or branch.

The homelab side is modules/homelab/facts.
"""

import argparse
import csv
import json
import re
import socket
import subprocess
import sys
from collections.abc import Iterable, Iterator
from dataclasses import dataclass
from datetime import UTC, datetime, timedelta
from pathlib import Path
from typing import Any, TextIO

HOUR = timedelta(hours=1)
# facts.claude_usage has the same patterns as CHECKs; one row that fails them stops the whole load.
HOST = re.compile(r"[a-z0-9][a-z0-9._-]{0,39}")
MODEL = re.compile(r"[a-z0-9][a-z0-9./-]{1,59}")
REPO = re.compile(r"[a-z0-9][a-z0-9._-]{0,39}")
SESSION_TAIL = re.compile(r"[0-9a-f]{12}")
REMOTE = re.compile(r"[:/]([^/:]+)/([^/]+?)(?:\.git)?/?$")
KEY = ["host", "hour", "source", "session_tail", "repo", "model", "subagent"]
SUMS = [
    "calls",
    "input_tokens",
    "cache_read_tokens",
    "cache_write_5m_tokens",
    "cache_write_1h_tokens",
    "output_tokens",
]
COLUMNS = [*KEY, *SUMS, "max_context_tokens"]


@dataclass
class Call:
    """One answer from the API."""

    at: datetime
    source: str
    session: str
    cwd: str
    model: str
    subagent: bool
    # In the order of SUMS, without the count.
    tokens: tuple[int, int, int, int, int]

    @property
    def context(self) -> int:
        return sum(self.tokens[:4])


def tokens_of(usage: dict[str, Any]) -> tuple[int, int, int, int, int]:
    def number(value: Any) -> int:
        return value if isinstance(value, int) else 0

    written = number(usage.get("cache_creation_input_tokens"))
    # An hour-long cache entry costs more than a five-minute one, so the two stay apart.
    hour = min(written, number((usage.get("cache_creation") or {}).get("ephemeral_1h_input_tokens")))
    return (
        number(usage.get("input_tokens")),
        number(usage.get("cache_read_input_tokens")),
        written - hour,
        hour,
        number(usage.get("output_tokens")),
    )


def read_calls(source: str, file: Path, since: datetime) -> Iterator[tuple[str, Call]]:
    """The answers in one transcript with their ids. An answer is a line per content block, so ids repeat."""
    subagent = "subagents" in file.parts
    with file.open("rb") as lines:
        for line in lines:
            # Most lines are tool output, some of them megabytes: skip those before parsing.
            if b'"usage"' not in line or b'"assistant"' not in line:
                continue
            try:
                entry = json.loads(line)
            except ValueError:
                continue  # the last line of a session that is being written
            message = entry.get("message") if isinstance(entry, dict) and entry.get("type") == "assistant" else None
            if not isinstance(message, dict) or not isinstance(message.get("usage"), dict):
                continue
            try:
                at = datetime.fromisoformat(entry["timestamp"])
            except KeyError, TypeError, ValueError:
                continue
            if at < since or not message.get("id"):
                continue
            usage = message["usage"]
            common = (at, source, str(entry.get("sessionId") or ""), str(entry.get("cwd") or ""))
            # Synthetic messages (errors the client made up) have a model like <synthetic> and no tokens.
            if MODEL.fullmatch(model := str(message.get("model"))):
                yield message["id"], Call(*common, model, subagent, tokens_of(usage))
            # The advisor's tokens are billed at its own model's price and are not in the totals above.
            for index, part in enumerate(usage.get("iterations") or []):
                if part.get("type") == "advisor_message" and MODEL.fullmatch(advisor := str(part.get("model"))):
                    yield f"{message['id']}/{index}", Call(*common, advisor, True, tokens_of(part))


def collect(profiles: Iterable[tuple[str, Path]], since: datetime) -> list[Call]:
    """Every answer since then, once, although resumed and forked sessions repeat older answers."""
    calls: dict[str, Call] = {}
    # An answer counts in the hour of its first line, which may come before `since`.
    start = since - HOUR if since > datetime.min.replace(tzinfo=UTC) + HOUR else since
    for source, folder in profiles:
        for file in sorted(folder.rglob("*.jsonl")):
            try:
                if file.stat().st_mtime < start.timestamp():
                    continue
                for key, call in read_calls(source, file, start):
                    seen = calls.get(key)
                    if seen is None:
                        calls[key] = call
                        continue
                    first = min(seen, call, key=lambda c: (c.at, c.subagent))
                    # The output count grows while the answer is streamed.
                    first.tokens = max(seen.tokens, call.tokens, key=lambda t: (t[4], sum(t)))
                    calls[key] = first
            except FileNotFoundError:
                continue  # deleted since the listing
    return [call for call in calls.values() if call.at >= since]


class Repositories:
    """Folder to label: the name of one of the user's own repositories, else `work` or `other`."""

    def __init__(self, home: Path, own: str, work: str, work_sources: set[str]) -> None:
        self.home = home
        self.own = own.lower()
        self.work = work.lower()
        self.work_sources = work_sources
        self.labels: dict[str, str | None] = {}

    def checkout(self, cwd: str) -> Path | None:
        """The main checkout a folder belongs to: worktrees and the agents' notes are often gone by now."""
        try:
            parts = Path(cwd).relative_to(self.home).parts
        except ValueError:
            return None
        match parts:
            case ("dev" | "worktrees", name, *_):
                pass
            # ~/.local/share/agents/store/<name>-<hash> and ~/.local/state/agents/tmp/<name>-<hash>
            case (".local", _, "agents", _, slug, *_) if "-" in slug:
                name = slug.rpartition("-")[0]
            case (name, *_) if not name.startswith("."):
                pass
            case _:
                return None
        return next((path for path in (self.home / "dev" / name, self.home / name) if path.is_dir()), None)

    def owned(self, checkout: Path) -> str | None:
        """What the checkout's remotes say; None when they say nothing."""
        found = subprocess.run(
            # --local: outside a repository, git would answer from the user's own config.
            ["git", "-C", str(checkout), "config", "--local", "--get-regexp", r"^remote\..*\.url$"],
            capture_output=True,
            text=True,
            check=False,
        )
        remotes = [m.groups() for line in found.stdout.lower().splitlines() if (m := REMOTE.search(line))]
        if any(owner == self.work for owner, _ in remotes):
            return "work"
        names = [name for owner, name in remotes if owner == self.own]
        return names[0] if names and REPO.fullmatch(names[0]) else None

    def label(self, cwd: str, source: str) -> str:
        if cwd not in self.labels:
            checkout = self.checkout(cwd)
            self.labels[cwd] = self.owned(checkout) if checkout else None
        return self.labels[cwd] or ("work" if source in self.work_sources else "other")


def total(calls: Iterable[Call], repositories: Repositories, host: str = "desktop") -> list[dict[str, Any]]:
    if not HOST.fullmatch(host):
        raise ValueError(f"invalid host name: {host!r}")
    rows: dict[tuple[Any, ...], dict[str, Any]] = {}
    for call in calls:
        tail = call.session[-12:]
        if not SESSION_TAIL.fullmatch(tail):
            continue
        hour = call.at.astimezone(UTC).replace(minute=0, second=0, microsecond=0)
        key = (
            host,
            hour.isoformat(),
            call.source,
            tail,
            repositories.label(call.cwd, call.source),
            call.model,
            call.subagent,
        )
        row = rows.setdefault(key, dict(zip(KEY, key, strict=True)) | dict.fromkeys([*SUMS, "max_context_tokens"], 0))
        for name, value in zip(SUMS, (1, *call.tokens), strict=True):
            row[name] += value
        row["max_context_tokens"] = max(row["max_context_tokens"], call.context)
    return [rows[key] for key in sorted(rows)]


def write(rows: Iterable[dict[str, Any]], out: TextIO) -> None:
    writer = csv.DictWriter(out, COLUMNS, lineterminator="\n")
    writer.writeheader()
    writer.writerows(rows)


def moment(text: str) -> datetime:
    """An ISO time cut to the hour; the empty string is the beginning of time."""
    if not text:
        return datetime.min.replace(tzinfo=UTC)
    at = datetime.fromisoformat(text)
    if at.tzinfo is None:
        raise argparse.ArgumentTypeError("the time needs an offset")
    return at.astimezone(UTC).replace(minute=0, second=0, microsecond=0)


def host_name(text: str) -> str:
    value = text.lower()
    if not HOST.fullmatch(value):
        raise argparse.ArgumentTypeError(f"invalid host name: {text!r}")
    return value


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument(
        "--host",
        type=host_name,
        default=socket.gethostname().split(".")[0].lower(),
        help="machine name to tag rows with (default: short hostname)",
    )
    parser.add_argument("--since", type=moment, default="", help="leave out what is older; empty for everything")
    parser.add_argument("--own", required=True, help="GitHub account whose repositories go by name")
    parser.add_argument("--work", required=True, help="GitHub organization whose repositories all go as `work`")
    args = parser.parse_args()

    home = Path.home()
    profiles = [("claude-code", home / ".claude/projects"), ("claude-work", home / ".claude-work/projects")]
    calls = collect([(source, folder) for source, folder in profiles if folder.is_dir()], args.since)
    write(total(calls, Repositories(home, args.own, args.work, {"claude-work"}), args.host), sys.stdout)


if __name__ == "__main__":
    main()
