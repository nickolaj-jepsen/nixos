"""Collect local Arr health for node_exporter without publishing titles or IDs."""

import json
import os
import sys
import time
import xml.etree.ElementTree as ET
from datetime import datetime
from http.client import HTTPConnection, HTTPException
from pathlib import Path


def metric(name, app, value):
    print(f'homelab_arr_{name}{{app="{app}"}} {value}')


def collect(app, port, previous, current, now):
    key = ET.parse(Path(os.environ["CREDENTIALS_DIRECTORY"]) / app).findtext("ApiKey")
    if not key:
        raise ValueError("Missing API key")
    version = "v3" if app in ("sonarr", "radarr") else "v1"

    def get(path):
        conn = HTTPConnection("127.0.0.1", port, timeout=10)
        try:
            conn.request("GET", f"/api/{version}/{path}", headers={"X-Api-Key": key})
            response = conn.getresponse()
            if response.status != 200:
                raise RuntimeError(f"HTTP {response.status}")
            return json.load(response)
        finally:
            conn.close()

    if app == "prowlarr":
        enabled = {i["id"] for i in get("indexer") if i["enable"]}
        disabled = {
            i["indexerId"]
            for i in get("indexerstatus")
            if i.get("disabledTill")
            and datetime.fromisoformat(i["disabledTill"]).timestamp() > now
        }
        metric("available_indexers", app, len(enabled - disabled))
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


def main():
    config = json.loads(Path(sys.argv[1]).read_text())
    now = int(time.time())
    state = Path(os.environ["STATE_DIRECTORY"]) / "queue.json"
    previous = json.loads(state.read_text()) if state.exists() else {}
    current = {}
    for app, port in config["ports"].items():
        try:
            collect(app, port, previous, current, now)
        except (
            OSError,
            HTTPException,
            RuntimeError,
            ValueError,
            KeyError,
            ET.ParseError,
        ) as exc:
            # Never log a response body or a URL containing credentials.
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
