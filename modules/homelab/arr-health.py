"""Collect local Arr health for node_exporter without publishing titles or IDs."""

import json
import os
import sys
import time
import xml.etree.ElementTree as ET
from datetime import datetime
from http.client import HTTPConnection, HTTPException
from pathlib import Path
from typing import Any
from urllib.parse import urlencode


def metric(name: str, app: str, value: float) -> None:
    print(f'homelab_arr_{name}{{app="{app}"}} {value}')


def request(port: int, method: str, path: str, **kwargs: Any) -> Any:
    conn = HTTPConnection("127.0.0.1", port, timeout=10)
    try:
        conn.request(method, path, **kwargs)
        response = conn.getresponse()
        if response.status != 200:
            raise RuntimeError(f"HTTP {response.status}")
        return json.load(response)
    finally:
        conn.close()


def sabnzbd(port: int, config: Path) -> None:
    # ConfigObj allows nested sections, so this isn't a configparser INI.
    key = next(
        (
            line.partition("=")[2].strip()
            for line in config.read_text().splitlines()
            if line.partition("=")[0].strip() == "api_key"
        ),
        "",
    )
    if not key:
        raise ValueError("Missing SABnzbd key")

    def get(mode: str) -> Any:
        # POST keeps the key out of URLs and access logs.
        return request(
            port,
            "POST",
            "/api",
            body=urlencode(
                {
                    "mode": mode,
                    "output": "json",
                    "apikey": key,
                    "limit": 1,
                    "failed_only": 1,
                }
            ),
            headers={"Content-Type": "application/x-www-form-urlencoded"},
        )[mode]

    queue = get("queue")
    metric("download_bytes_per_second", "sabnzbd", float(queue["kbpersec"]) * 1024)
    metric("remaining_bytes", "sabnzbd", float(queue["mbleft"]) * 1024**2)
    metric("queued", "sabnzbd", int(queue["noofslots"]))
    metric("failed_in_history", "sabnzbd", int(get("history")["noofslots"]))


# Queue state between runs: an indexer's first-down time, or an item's [bytes left, unchanged since].
type State = dict[str, Any]


def collect(app: str, port: int, previous: State, current: State, now: int) -> None:
    config = Path(os.environ["CREDENTIALS_DIRECTORY"]) / app
    if app == "sabnzbd":
        return sabnzbd(port, config)
    key = ET.parse(config).findtext("ApiKey")
    if not key:
        raise ValueError("Missing API key")
    version = "v3" if app in ("sonarr", "radarr") else "v1"

    def get(path: str) -> Any:
        return request(port, "GET", f"/api/{version}/{path}", headers={"X-Api-Key": key})

    if app == "prowlarr":
        enabled = {i["id"] for i in get("indexer") if i["enable"]}
        disabled = {
            i["indexerId"]
            for i in get("indexerstatus")
            if i.get("disabledTill") and datetime.fromisoformat(i["disabledTill"]).timestamp() > now
        }
        metric("available_indexers", app, len(enabled - disabled))
        metric("unavailable_indexers", app, len(enabled & disabled))
        oldest = now
        for indexer in enabled & disabled:
            ident = f"{app}:{indexer}"
            current[ident] = previous.get(ident, now)
            oldest = min(oldest, current[ident])
        metric("unavailable_seconds", app, now - oldest)
        return

    blocked = stalled = 0
    page = 1
    while True:
        queue = get(f"queue?pageSize=200&page={page}")
        for item in queue["records"]:
            if item.get("trackedDownloadState") == "importBlocked":
                kind, remaining = "blocked", 0
            elif item["status"] == "downloading" and item["sizeleft"] > 0:
                kind, remaining = "active", item["sizeleft"]
            else:
                continue
            # Timestamps track one item, not a succession of unrelated slow jobs.
            ident = f"{app}:{kind}:{item['id']}"
            last_size, since = previous.get(ident, (remaining, now))
            if remaining != last_size:
                since = now
            current[ident] = [remaining, since]
            if kind == "blocked":
                blocked = max(blocked, now - since)
            else:
                stalled = max(stalled, now - since)
        if not queue["records"] or page * 200 >= queue["totalRecords"]:
            break
        page += 1
    metric("blocked_seconds", app, blocked)
    metric("stalled_seconds", app, stalled)

    if app in ("sonarr", "radarr"):
        for kind in ("missing", "cutoff"):
            wanted = get(f"wanted/{kind}?page=1&pageSize=1&monitored=true")
            metric(kind, app, int(wanted["totalRecords"]))
    if app == "radarr":
        counts: dict[int | str, int] = {720: 0, 1080: 0, 2160: 0, "other": 0}
        for movie in get("movie"):
            if file := movie.get("movieFile"):
                resolution = file["quality"]["quality"]["resolution"]
                counts[resolution if resolution in counts else "other"] += 1
        for label, count in counts.items():
            print(f'homelab_arr_movies{{resolution="{label}"}} {count}')


def main() -> None:
    config = json.loads(Path(sys.argv[1]).read_text())
    now = int(time.time())
    state = Path(os.environ["STATE_DIRECTORY"]) / "queue.json"
    previous = json.loads(state.read_text()) if state.exists() else {}
    current: State = {}
    for app, port in config["ports"].items():
        try:
            collect(app, port, previous, current, now)
        except (
            OSError,
            HTTPException,
            RuntimeError,
            TypeError,
            ValueError,
            KeyError,
            ET.ParseError,
        ) as exc:
            # Never log a response body or a URL containing credentials.
            # A transient failure must not restart the blocked/stalled timer.
            for ident, value in previous.items():
                if ident.startswith(f"{app}:"):
                    current.setdefault(ident, value)
            print(f"{app}: {type(exc).__name__}", file=sys.stderr)
            metric("scrape_failed", app, 1)
        else:
            metric("scrape_failed", app, 0)
    tmp = state.with_suffix(".tmp")
    tmp.write_text(json.dumps(current))
    tmp.replace(state)
    for app, path in config["dumps"].items():
        dump = Path(path)
        metric(
            "dump_timestamp_seconds",
            app,
            int(dump.stat().st_mtime) if dump.exists() else 0,
        )
    success = Path("/var/lib/recyclarr/last-success")
    if success.exists():
        metric("sync_timestamp_seconds", "recyclarr", int(success.stat().st_mtime))
    metric("collection_timestamp_seconds", "collector", now)


if __name__ == "__main__":
    main()
