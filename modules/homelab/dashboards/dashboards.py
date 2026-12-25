"""Keep the homelab's Grafana dashboards in this folder, one <uid>.json each.

Usage: grafana-dashboards [diff|pull|push] FOLDER

diff prints what push would change and exits 1 when that is anything. pull overwrites the files
with what Grafana has, and is how an edit made in Grafana gets here. push overwrites Grafana with
the files. Neither deletes a dashboard. In Grafana they are found by their tag.
Needs GRAFANA_URL and GRAFANA_SERVICE_ACCOUNT_TOKEN (or the older GRAFANA_API_KEY), as mcp-grafana
does; `just dashboards` sets them.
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

TAG = "hl"
FOLDER = "homelab"


def request(path: str, body: dict[str, Any] | None = None, method: str = "GET") -> Any:
    """The answer, or None when there is no such thing."""
    token = os.environ.get("GRAFANA_SERVICE_ACCOUNT_TOKEN") or os.environ["GRAFANA_API_KEY"]
    req = urllib.request.Request(
        os.environ["GRAFANA_URL"].rstrip("/") + path,
        method=method,
        data=None if body is None else json.dumps(body).encode(),
        headers={"Authorization": f"Bearer {token}", "Content-Type": "application/json"},
    )
    try:
        with urllib.request.urlopen(req, timeout=60) as resp:
            return json.load(resp)
    except urllib.error.HTTPError as e:
        if e.code == 404:
            return None
        sys.exit(f"Grafana answered {e.code}: {e.read().decode(errors='replace')[:500]}")


def text(spec: dict[str, Any]) -> str:
    return json.dumps(spec, indent=2, ensure_ascii=False, sort_keys=True) + "\n"


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("verb", choices=["diff", "pull", "push"])
    parser.add_argument("folder", type=Path)
    args = parser.parse_args()

    api = f"/apis/dashboard.grafana.app/v2/namespaces/{request('/api/frontend/settings')['namespace']}/dashboards"
    tagged = {found["uid"] for found in request(f"/api/search?type=dash-db&tag={TAG}")}
    files = {file.stem: file for file in args.folder.glob("*.json")}

    changed = False
    for uid in sorted(tagged | files.keys()):
        file = args.folder / f"{uid}.json"
        live = request(f"{api}/{uid}")
        old = text(live["spec"]) if live else ""
        # Parsed first: `just fmt` lays the files out in its own way.
        new = text(json.loads(file.read_text())) if file.exists() else ""
        if old == new:
            continue
        changed = True
        if args.verb == "diff":
            names = (f"grafana/{uid}", f"repo/{uid}")
            print("\n".join(difflib.unified_diff(old.splitlines(), new.splitlines(), *names, lineterm="")))
        elif args.verb == "pull" and old:
            file.write_text(old)
            print(f"Pulled {uid}")
        elif args.verb == "push" and new:
            # With the version just read, Grafana refuses the write if somebody saved in between.
            metadata = live["metadata"] if live else {"name": uid, "annotations": {"grafana.app/folder": FOLDER}}
            body = {
                "apiVersion": "dashboard.grafana.app/v2",
                "kind": "Dashboard",
                "metadata": metadata,
                "spec": json.loads(new),
            }
            request(f"{api}/{uid}" if live else api, body, "PUT" if live else "POST")
            print(f"Pushed {uid}")
    if not changed:
        print("Grafana matches the repo.")
    sys.exit(args.verb == "diff" and changed)


if __name__ == "__main__":
    main()
