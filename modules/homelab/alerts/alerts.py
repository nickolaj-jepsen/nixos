"""Compare the alert rules in _rules.nix with Grafana Cloud, or make Grafana match them.

Usage: grafana-alerts [diff|push]

diff prints what push would change and exits 1 when that is anything. push replaces the
whole rule group, so a rule that only exists in Grafana is deleted.
Needs GRAFANA_URL and GRAFANA_SERVICE_ACCOUNT_TOKEN (or the older GRAFANA_API_KEY), as mcp-grafana
does; `just alerts` sets them.
"""

import argparse
import difflib
import json
import os
import sys
import urllib.error
import urllib.request
from pathlib import Path
from typing import Any

# The database id and what Grafana fills in by itself.
IGNORED = {
    "id",
    "updated",
    "provenance",
    "record",
    "notification_settings",
    "missingSeriesEvalsToResolve",
    "editorMode",
}


def request(path: str, body: dict[str, Any] | None = None) -> dict[str, Any]:
    token = os.environ.get("GRAFANA_SERVICE_ACCOUNT_TOKEN") or os.environ["GRAFANA_API_KEY"]
    req = urllib.request.Request(
        os.environ["GRAFANA_URL"].rstrip("/") + path,
        method="GET" if body is None else "PUT",
        data=None if body is None else json.dumps(body).encode(),
        headers={
            "Authorization": f"Bearer {token}",
            "Content-Type": "application/json",
        },
    )
    try:
        with urllib.request.urlopen(req, timeout=60) as resp:
            return json.load(resp)
    except urllib.error.HTTPError as e:
        sys.exit(f"Grafana answered {e.code}: {e.read().decode(errors='replace')[:500]}")


def comparable(value: Any) -> Any:
    if isinstance(value, dict):
        return {k: comparable(v) for k, v in sorted(value.items()) if k not in IGNORED}
    if isinstance(value, list):
        return [comparable(v) for v in value]
    # Grafana returns whole numbers as ints; Nix may write them as floats.
    return int(value) if isinstance(value, float) and value.is_integer() else value


def lines(rule: dict[str, Any] | None) -> list[str]:
    return [] if rule is None else json.dumps(comparable(rule), indent=2, ensure_ascii=False).splitlines()


def diff(live: dict[str, Any], repo: dict[str, Any]) -> list[str]:
    """A unified diff per rule, matched by uid; their order in the group is not compared."""
    old = {r["uid"]: r for r in live["rules"]}
    new = {r["uid"]: r for r in repo["rules"]}
    out = []
    for uid in sorted(old.keys() | new.keys(), key=lambda u: (new.get(u) or old[u])["title"]):
        title = (new.get(uid) or old[uid])["title"]
        out += difflib.unified_diff(
            lines(old.get(uid)), lines(new.get(uid)), f"grafana/{title}", f"repo/{title}", lineterm=""
        )
    if live["interval"] != repo["interval"]:
        out.append(f"interval: {live['interval']} -> {repo['interval']}")
    return out


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("verb", nargs="?", choices=["diff", "push"], default="diff")
    verb = parser.parse_args().verb

    repo = json.loads(Path(os.environ["ALERT_RULES"]).read_text())
    path = f"/api/v1/provisioning/folder/{repo['folderUid']}/rule-groups/{repo['title']}"
    changes = diff(request(path), repo)
    print("\n".join(changes) if changes else "Grafana matches the repo.")
    if verb == "diff":
        sys.exit(bool(changes))
    if changes:
        request(path, repo)
        print(f"Pushed {len(repo['rules'])} rules.")


if __name__ == "__main__":
    main()
