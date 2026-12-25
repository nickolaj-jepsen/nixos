"""Read-only, incremental library checks. Only aggregate gauges go to stdout."""

import json
import os
import sqlite3
import subprocess
import sys
import time
from collections import Counter
from collections.abc import Callable, Iterable
from pathlib import Path
from typing import Any, Literal, NotRequired, TypedDict

VIDEO_EXTENSIONS = {
    ".mkv",
    ".mp4",
    ".m4v",
    ".avi",
    ".mov",
    ".wmv",
    ".ts",
    ".m2ts",
    ".webm",
    ".mpg",
    ".mpeg",
    ".flv",
    ".ogv",
}

# Recycle bins and Synology/mergerfs scratch dirs hold files someone asked to remove.
SKIP_DIRECTORIES = {".recycle", "#recycle", "@eaDir", "lost+found", ".Trash", ".stfolder"}

# Reasons a file or a database row is reported. Order is stable so the report reads the same each run.
REASONS = (
    "corrupt",
    "no_audio",
    "no_video",
    "duplicate",
    "orphaned",
    "missing_file",
    "missing_metadata",
    "jellyfin_invisible",
    "jellyfin_untracked",
)

# Bounded so a broken library cannot grow the private report without end.
MAX_DETAILS_PER_REASON = 200

# A file on disk: [size, mtime].
type Signature = list[int]
# A probed file in the state, as JSON keeps it: [size, mtime, verdict, duration].
type CachedVerdict = list[Any]
type Log = Callable[[str], None]


class Limits(TypedDict):
    run_seconds: float
    probe_files: int
    probe_seconds: float
    deep_files: int
    deep_seconds: float
    deep_timeout: float
    max_files: int


class Config(TypedDict):
    """The JSON file modules/homelab/media-integrity writes."""

    metrics: str
    directories: list[str]
    arr: dict[str, str]
    jellyfin: NotRequired[str]
    state: str
    report: str
    ffprobe: str
    ffmpeg: str
    limits: Limits


class State(TypedDict):
    files: dict[str, CachedVerdict]
    deep: dict[str, int]
    probed_total: int
    deep_total: int
    deep_cursor: int


type StateKey = Literal["files", "deep", "probed_total", "deep_total", "deep_cursor"]
STATE_KEYS: tuple[StateKey, ...] = ("files", "deep", "probed_total", "deep_total", "deep_cursor")


class Observations(TypedDict):
    truncated: int
    unchecked: int
    library: dict[str, int]
    arr: dict[str, int]
    probe_errors: int
    deep_errors: int
    jellyfin: NotRequired[int]


class Outcome(TypedDict):
    failed: list[str]
    observations: Observations


class ArrLibrary(TypedDict):
    files: dict[str, str]
    roots: list[str]


class Detail(TypedDict):
    path: str
    detail: str


class Payload(TypedDict):
    generated: int
    issues: dict[str, int]
    truncated: dict[str, int]
    details: dict[str, list[Detail]]


def escape_label(value: object) -> str:
    return str(value).replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n")


def sample(name: str, value: float, labels: dict[str, str] | None = None) -> str:
    if not labels:
        return f"{name} {value}"
    inner = ",".join(f'{key}="{escape_label(val)}"' for key, val in labels.items())
    return f"{name}{{{inner}}} {value}"


def write_atomic(path: str | Path, text: str, mode: int) -> None:
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(f".{path.name}.tmp")
    tmp.write_text(text)
    os.chmod(tmp, mode)
    tmp.replace(path)


def scan_library(directories: Iterable[str], max_files: int) -> tuple[dict[str, Signature], dict[str, int], bool]:
    """Every video file on disk, keyed by path (size and mtime), plus a per-directory count."""
    files: dict[str, Signature] = {}
    counts: dict[str, int] = {}
    truncated = False
    for directory in directories:
        root = Path(directory)
        counts[os.path.normpath(str(root))] = 0
        if not root.is_dir():
            continue
        stack = [str(root)]
        while stack:
            current = stack.pop()
            try:
                entries = list(os.scandir(current))
            except OSError:
                continue
            for entry in entries:
                if entry.is_dir(follow_symlinks=False):
                    if entry.name not in SKIP_DIRECTORIES:
                        stack.append(entry.path)
                    continue
                if not entry.is_file(follow_symlinks=False):
                    continue
                if Path(entry.name).suffix.lower() not in VIDEO_EXTENSIONS:
                    continue
                try:
                    stat = entry.stat(follow_symlinks=False)
                except OSError:
                    continue
                files[os.path.normpath(entry.path)] = [stat.st_size, int(stat.st_mtime)]
                counts[os.path.normpath(str(root))] += 1
                if len(files) >= max_files:
                    return files, counts, True
    return files, counts, truncated


def run_tool(argv: list[str], timeout: float) -> tuple[subprocess.CompletedProcess[str] | None, str]:
    try:
        # stdin closed: ffmpeg and ffprobe otherwise sit waiting on a terminal's input.
        done = subprocess.run(
            argv,
            capture_output=True,
            text=True,
            errors="replace",
            timeout=timeout,
            stdin=subprocess.DEVNULL,
            check=False,
        )
    except subprocess.TimeoutExpired:
        return None, "timed out"
    except OSError as exc:
        return None, type(exc).__name__
    return done, ""


def first_line(text: str | None) -> str:
    lines = [line.strip() for line in (text or "").splitlines() if line.strip()]
    return lines[0][:200] if lines else "no message"


def probe(ffprobe: str, path: str, timeout: float) -> tuple[str, str, float]:
    """Header-only pass: is the container readable, and does it carry picture and sound?"""
    done, error = run_tool(
        [
            ffprobe,
            "-v",
            "error",
            "-print_format",
            "json",
            "-show_entries",
            "stream=codec_type:format=duration",
            "-protocol_whitelist",
            "file",
            path,
        ],
        timeout,
    )
    if done is None:
        return ("error", error, 0.0)
    if done.returncode != 0:
        return ("corrupt", first_line(done.stderr), 0.0)
    try:
        info = json.loads(done.stdout)
    except ValueError:
        return ("corrupt", "unreadable ffprobe output", 0.0)
    streams = info.get("streams") or []
    try:
        duration = float((info.get("format") or {}).get("duration") or 0.0)
    except TypeError, ValueError:
        duration = 0.0
    if not any(s.get("codec_type") == "video" for s in streams):
        return ("no_video", "no video stream", duration)
    if not any(s.get("codec_type") == "audio" for s in streams):
        return ("no_audio", "no audio stream", duration)
    if duration <= 0:
        return ("corrupt", "no duration in container", duration)
    return ("ok", "", duration)


def deep_check(ffmpeg: str, path: str, offset: float, seconds: float, timeout: float) -> tuple[str, str]:
    """Decode a slice from the middle: a header can be intact over dead bytes."""
    done, error = run_tool(
        [
            ffmpeg,
            "-nostdin",
            "-v",
            "error",
            "-xerror",
            "-protocol_whitelist",
            "file",
            "-ss",
            f"{offset:.0f}",
            "-i",
            path,
            "-t",
            str(int(seconds)),
            # The frame-rate time base rounds two frames of some files onto one timestamp,
            # and any message counts as damage.
            "-enc_time_base:v",
            "demux",
            "-f",
            "null",
            "-",
        ],
        timeout,
    )
    if done is None:
        return ("error", error)
    if done.returncode != 0 or done.stderr.strip():
        return ("corrupt", first_line(done.stderr))
    return ("ok", "")


def open_readonly(path: str) -> sqlite3.Connection:
    return sqlite3.connect(f"file:{path}?mode=ro", uri=True, timeout=5)


def arr_library(path: str, app: str, on_disk: dict[str, Signature]) -> ArrLibrary:
    """Files an Arr app believes it owns.

    RelativePath is relative to the row's own folder (Movies.Path, Series.Path),
    never to a RootFolder — the root only answers when that folder is empty.
    A row counts as present if it exists under any candidate, so a library
    reachable by two paths is not a pile of missing files.
    """
    connection = open_readonly(path)
    try:
        if app == "radarr":
            rows = connection.execute(
                "select m.Path, f.RelativePath, mm.Title from MovieFiles f"
                " join Movies m on m.Id = f.MovieId"
                " left join MovieMetadata mm on mm.Id = m.MovieMetadataId"
            ).fetchall()
        elif app == "sonarr":
            rows = connection.execute(
                "select s.Path, f.RelativePath, s.Title from EpisodeFiles f join Series s on s.Id = f.SeriesId"
            ).fetchall()
        else:
            raise ValueError("unknown Arr database")
        roots = [os.path.normpath(row[0]) for row in connection.execute("select Path from RootFolders") if row[0]]
        files: dict[str, str] = {}
        for base, relative, title in rows:
            if not relative:
                continue
            bases = [base] if base else roots
            candidates = [os.path.normpath(os.path.join(one, relative)) for one in bases]
            if not candidates:
                continue
            existing = [candidate for candidate in candidates if candidate in on_disk]
            files[existing[0] if existing else candidates[0]] = title or ""
        return {"files": files, "roots": roots}
    finally:
        connection.close()


def jellyfin_paths(source: str) -> set[str]:
    paths = json.load(sys.stdin) if source == "stdin" else json.loads(Path(source).read_text())
    if not paths or not isinstance(paths, list):
        raise ValueError("No Jellyfin video paths")
    return {os.path.normpath(path) for path in paths}


def under(path: str, roots: Iterable[str]) -> bool:
    return any(path == root or path.startswith(root.rstrip(os.sep) + os.sep) for root in roots)


def duplicates(files: dict[str, Signature]) -> list[str]:
    """Same size under the same name in two places: a re-import or a stray copy."""
    groups: dict[tuple[int, str], list[str]] = {}
    for path, (size, _mtime) in files.items():
        if size > 0:
            groups.setdefault((size, Path(path).name.lower()), []).append(path)
    return [path for paths in groups.values() if len(paths) > 1 for path in sorted(paths)]


def load_state(path: str) -> State:
    state: State = {"files": {}, "deep": {}, "probed_total": 0, "deep_total": 0, "deep_cursor": 0}
    try:
        loaded = json.loads(Path(path).read_text())
    except OSError, ValueError:
        return state
    if isinstance(loaded, dict):
        for key in STATE_KEYS:
            if isinstance(loaded.get(key), type(state[key])):
                # Any fits every key's type; ty rejects it through a union of literal keys.
                state[key] = loaded[key]  # ty: ignore[invalid-assignment]
    return state


def previous_success(metrics_path: str) -> int:
    try:
        lines = Path(metrics_path).read_text().splitlines()
    except OSError:
        return 0
    for line in lines:
        if line.startswith("homelab_media_integrity_last_success_timestamp_seconds"):
            try:
                return int(float(line.split()[-1]))
            except IndexError, ValueError:
                return 0
    return 0


class Report:
    def __init__(self) -> None:
        self.counts: Counter[str] = Counter()
        self.details: dict[str, list[Detail]] = {reason: [] for reason in REASONS}

    def add(self, reason: str, path: str, detail: str = "", cached: bool = False) -> None:
        self.counts[reason] += 1
        bucket = self.details[reason]
        if len(bucket) < MAX_DETAILS_PER_REASON:
            bucket.append({"path": path, "detail": "cached from an earlier run" if cached else detail})

    def payload(self) -> Payload:
        return {
            "generated": int(time.time()),
            "issues": {reason: self.counts[reason] for reason in REASONS},
            "truncated": {
                reason: self.counts[reason] - len(items)
                for reason, items in self.details.items()
                if self.counts[reason] > len(items)
            },
            "details": {reason: items for reason, items in self.details.items() if items},
        }


def collect(config: Config, state: State, report: Report, log: Log) -> Outcome:
    """Every check, each isolated so one unreadable source does not hide the others."""
    limits = config["limits"]
    started = time.time()
    failed: set[str] = set()
    observations: Observations = {
        "truncated": 0,
        "unchecked": 0,
        "library": {},
        "arr": {},
        "probe_errors": 0,
        "deep_errors": 0,
    }

    try:
        visible = jellyfin_paths(config["jellyfin"]) if config.get("jellyfin") else None
    except (ValueError, OSError) as exc:
        log(f"jellyfin: {type(exc).__name__}")
        failed.add("jellyfin")
        visible = None

    files, counts, truncated = scan_library(config["directories"], limits["max_files"])
    observations["truncated"] = 1 if truncated else 0
    observations["library"] = counts
    # A directory with no video at all is a missing mount or a permission problem,
    # not 6,000 deletions: say so and compare nothing against it.
    failed.update(f"library_{Path(name).name}" for name, count in counts.items() if count == 0)
    comparable = [name for name, count in counts.items() if count > 0]
    if truncated:
        comparable = []

    known = state["files"]
    probed_now: set[str] = set()

    def budget_left() -> float:
        return started + limits["run_seconds"] - time.time()

    # Prioritize fresh imports while working through the initial backlog.
    candidates = [path for path, signature in files.items() if known.get(path, [])[:2] != signature]
    for path in sorted(candidates, key=lambda p: -files[p][1]):
        if len(probed_now) >= limits["probe_files"] or budget_left() <= 0:
            break
        size, mtime = files[path]
        if size == 0:
            verdict, detail, duration = ("corrupt", "empty file", 0.0)
        else:
            verdict, detail, duration = probe(config["ffprobe"], path, limits["probe_seconds"])
        known[path] = [size, mtime, verdict, duration]
        probed_now.add(path)
        state["probed_total"] += 1
        if verdict == "error":
            # A timeout or a file that vanished says nothing about the media itself.
            observations["probe_errors"] += 1
            known.pop(path)  # Retry next time, even if the file did not change.
        elif verdict != "ok":
            report.add(verdict, path, detail)

    # Files that left the library: drop their cached verdict so a re-import is probed again.
    for path in [path for path in known if path not in files]:
        del known[path]
        state["deep"].pop(path, None)

    observations["unchecked"] = sum(
        1 for path, (size, mtime) in files.items() if known.get(path, [None, None])[:2] != [size, mtime]
    )

    # A cached verdict is still a fact about the file that is on disk now.
    for path, entry in known.items():
        if path not in probed_now and len(entry) >= 3 and entry[2] in ("corrupt", "no_audio", "no_video"):
            report.add(entry[2], path, cached=True)

    # Deep checks rotate: least recently decoded first, a few per run, never the whole library.
    rotatable = sorted(
        (state["deep"].get(path, 0), path)
        for path, entry in known.items()
        if len(entry) >= 4 and entry[2] == "ok" and entry[3] > 0
    )
    for _last, path in rotatable[: limits["deep_files"]]:
        if budget_left() <= limits["deep_seconds"]:
            break
        duration = known[path][3]
        offset = (state["deep_cursor"] * 11) % max(1, int(duration) - int(limits["deep_seconds"]))
        state["deep_cursor"] += 1
        state["deep_total"] += 1
        state["deep"][path] = int(started)
        verdict, detail = deep_check(config["ffmpeg"], path, offset, limits["deep_seconds"], limits["deep_timeout"])
        if verdict == "corrupt":
            known[path][2] = "corrupt"
            report.add("corrupt", path, f"decode at {offset:.0f}s: {detail}")
        elif verdict == "error":
            observations["deep_errors"] += 1

    for path in duplicates(files):
        report.add("duplicate", path, f"{files[path][0]} bytes")

    arr_files: dict[str, dict[str, str]] = {}
    arr_roots: dict[str, list[str]] = {}
    for app, path in config["arr"].items():
        try:
            library = arr_library(path, app, files)
        except (sqlite3.Error, OSError, ValueError) as exc:
            # Only the stage and the error type: no query, no row, no path.
            log(f"arr {app}: {type(exc).__name__}")
            failed.add(f"arr_{app}")
            continue
        roots = library["roots"]
        arr_files[app] = library["files"]
        arr_roots[app] = roots
        observations["arr"][app] = len(library["files"])
        managed = [root for root in roots if root in comparable]
        for path_key, title in library["files"].items():
            if not title.strip() and under(path_key, roots):
                report.add("missing_metadata", path_key, f"{app} row has no title")
        for path_key in library["files"]:
            # The scan only lists video extensions; a row that points at something else
            # (an .iso, say) is still present, so ask the file system before calling it gone.
            if under(path_key, managed) and path_key not in files and not os.path.exists(path_key):
                report.add("missing_file", path_key, f"{app} row has no file")
        for path_key in files:
            if under(path_key, managed) and path_key not in library["files"]:
                report.add("orphaned", path_key, f"{app} does not track it")

    if visible is not None:
        observations["jellyfin"] = len(visible)
        for app, library in arr_files.items():
            roots = arr_roots[app]
            for path_key in library:
                # Only a file that is really on disk can be missing from Jellyfin; a row
                # with no file is already `missing_file`.
                if path_key in files and path_key not in visible:
                    report.add("jellyfin_invisible", path_key, "in Arr, not in Jellyfin")
            for path_key in visible:
                if under(path_key, roots) and path_key not in library:
                    report.add("jellyfin_untracked", path_key, "in Jellyfin, not in Arr")

    return {"failed": sorted(failed), "observations": observations}


def render_metrics(
    report: Report,
    observations: Observations,
    failed: list[str],
    duration: float,
    last_success: int,
    state: State,
) -> str:
    lines: list[str] = []

    def gauge(name: str, value: float, labels: dict[str, str] | None = None, kind: str = "gauge") -> None:
        if not any(line.startswith(f"# TYPE {name} ") for line in lines):
            lines.append(f"# TYPE {name} {kind}")
        lines.append(sample(name, value, labels))

    for reason in REASONS:
        gauge("homelab_media_integrity_issues", report.counts[reason], {"reason": reason})
    for name, count in sorted(observations["library"].items()):
        gauge("homelab_media_integrity_library_files", count, {"directory": Path(name).name})
    for app, count in sorted(observations["arr"].items()):
        gauge("homelab_media_integrity_arr_files", count, {"app": app})
    if "jellyfin" in observations:
        gauge("homelab_media_integrity_jellyfin_videos", observations["jellyfin"])
    gauge("homelab_media_integrity_files_unchecked", observations["unchecked"])
    gauge("homelab_media_integrity_probe_errors", observations["probe_errors"])
    gauge("homelab_media_integrity_deep_errors", observations["deep_errors"])
    gauge("homelab_media_integrity_scans_total", state["probed_total"], kind="counter")
    gauge("homelab_media_integrity_deep_checks_total", state["deep_total"], kind="counter")
    gauge("homelab_media_integrity_run_seconds", round(duration, 3))
    gauge("homelab_media_integrity_run_truncated", observations["truncated"])
    gauge("homelab_media_integrity_stage_failed", 1 if failed else 0)
    for stage in failed:
        gauge("homelab_media_integrity_stage_error", 1, {"stage": stage})
    gauge("homelab_media_integrity_last_success_timestamp_seconds", last_success)
    return "\n".join(lines) + "\n"


def main(argv: list[str]) -> int:
    config: Config = json.loads(Path(argv[1]).read_text())
    started = time.time()

    def log(message: str) -> None:
        print(message, file=sys.stderr)

    state = load_state(config["state"])
    report = Report()
    outcome = collect(config, state, report, log)
    last_success = previous_success(config["metrics"])
    if not outcome["failed"]:
        last_success = int(started)

    write_atomic(config["report"], json.dumps(report.payload(), indent=2, sort_keys=True) + "\n", 0o600)
    sys.stdout.write(
        render_metrics(
            report,
            outcome["observations"],
            outcome["failed"],
            time.time() - started,
            last_success,
            state,
        )
    )
    write_atomic(config["state"], json.dumps(state, sort_keys=True) + "\n", 0o600)
    for stage in outcome["failed"]:
        log(f"stage failed: {stage}")
    return 1 if outcome["failed"] else 0


def run() -> None:
    """Console entry point; its one argument is the config file."""
    sys.exit(main(sys.argv))


if __name__ == "__main__":
    run()
