"""What the checker decides from a library, two small Arr databases and a Jellyfin copy.

Nothing here runs ffprobe or ffmpeg: stand-ins answer from a JSON table, so a
test states a verdict per file instead of shipping a damaged video.
"""

import io
import json
import sqlite3
import stat
import sys
from contextlib import redirect_stdout
from pathlib import Path

import media_integrity
import pytest

# The stand-ins take the path they are asked about from their last argument and
# look the answer up here; the checker passes a path, never a title.
ANSWERS_ENV = "MEDIA_INTEGRITY_FAKE_ANSWERS"


def executable(path, body):
    path.write_text(body)
    path.chmod(path.stat().st_mode | stat.S_IXUSR)
    return str(path)


@pytest.fixture
def tools(tmp_path, monkeypatch):
    """A fake ffprobe reading a verdict table, and a fake ffmpeg reading another."""
    table = tmp_path / "answers.json"
    table.write_text(json.dumps({}))
    ffprobe = executable(
        tmp_path / "ffprobe",
        f"""#!{sys.executable}
import json, os, sys
table = json.load(open(os.environ[{ANSWERS_ENV!r}]))
verdict = table.get(os.path.basename(sys.argv[-1]), "ok")
if verdict == "corrupt":
    print("moov atom not found", file=sys.stderr)
    raise SystemExit(1)
streams = [{{"codec_type": "video"}}]
if verdict == "no_audio":
    pass
elif verdict == "no_video":
    streams = [{{"codec_type": "audio"}}]
else:
    streams.append({{"codec_type": "audio"}})
print(json.dumps({{"format": {{"duration": "3600.0"}}, "streams": streams}}))
""",
    )
    ffmpeg = executable(
        tmp_path / "ffmpeg",
        f"""#!{sys.executable}
import json, os, sys
table = json.load(open(os.environ[{ANSWERS_ENV!r}]))
path = sys.argv[sys.argv.index("-i") + 1]
if table.get("deep:" + os.path.basename(path)) == "corrupt":
    print("Invalid data found when processing input", file=sys.stderr)
    raise SystemExit(1)
""",
    )
    monkeypatch.setenv(ANSWERS_ENV, str(table))

    def answer(path, verdict, deep=False):
        current = json.loads(table.read_text())
        current[("deep:" if deep else "") + Path(path).name] = verdict
        table.write_text(json.dumps(current))

    return {"ffprobe": ffprobe, "ffmpeg": ffmpeg, "answer": answer}


def media(path, size=1024):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(b"x" * size)
    return path


def radarr_db(path, roots, rows):
    """rows: (Movies.Path or "", RelativePath, MovieMetadata.Title) — as the live schema has it."""
    Path(path).unlink(missing_ok=True)
    connection = sqlite3.connect(path)
    connection.executescript(
        """
        create table RootFolders (Id integer primary key, Path text);
        create table Movies (Id integer primary key, MovieMetadataId integer, MovieFileId integer, Path text);
        create table MovieFiles (Id integer primary key, MovieId integer, RelativePath text);
        create table MovieMetadata (Id integer primary key, Title text);
        """
    )
    for index, root in enumerate(roots, start=1):
        connection.execute("insert into RootFolders values (?, ?)", (index, root))
    for index, (base, relative, title) in enumerate(rows, start=1):
        connection.execute("insert into Movies values (?, ?, ?, ?)", (index, index, index, base))
        connection.execute("insert into MovieFiles values (?, ?, ?)", (index, index, relative))
        connection.execute("insert into MovieMetadata values (?, ?)", (index, title))
    connection.commit()
    connection.close()


def sonarr_db(path, roots, rows):
    """rows: (Series.Path, RelativePath, Series.Title)."""
    Path(path).unlink(missing_ok=True)
    connection = sqlite3.connect(path)
    connection.executescript(
        """
        create table RootFolders (Id integer primary key, Path text);
        create table Series (Id integer primary key, Title text, Path text);
        create table EpisodeFiles (Id integer primary key, SeriesId integer, RelativePath text);
        """
    )
    for index, root in enumerate(roots, start=1):
        connection.execute("insert into RootFolders values (?, ?)", (index, root))
    for index, (base, relative, title) in enumerate(rows, start=1):
        connection.execute("insert into Series values (?, ?, ?)", (index, title, base))
        connection.execute("insert into EpisodeFiles values (?, ?, ?)", (index, index, relative))
    connection.commit()
    connection.close()


def jellyfin_db(path, videos):
    path.write_text(json.dumps(list(map(str, videos))))


@pytest.fixture
def library(tmp_path, tools):
    root = tmp_path / "data"
    movie = root / "movie"
    radarr_root = root / "radarr"
    sonarr_root = root / "sonarr"
    present = media(radarr_root / "Present (2020)" / "Present (2020) Bluray-1080p.mkv", 4096)
    nameless = media(radarr_root / "Nameless (2001)" / "Nameless (2001) DVD.mkv", 2048)
    orphan = media(radarr_root / "Orphan (1999)" / "Orphan (1999).mkv", 512)
    # An extension the scan does not list: Radarr tracks it and it is there.
    disc = media(radarr_root / "Disc (2003)" / "Disc (2003).iso", 512)
    # Same name and size in the manual folder: a re-import left a copy behind.
    duplicate = media(movie / "Present (2020) Bluray-1080p.mkv", 4096)
    manual = media(movie / "A Podcast.mp4", 300)
    episode = media(sonarr_root / "A Show" / "Season 1" / "A Show - S01E01.mkv", 700)
    media(radarr_root / ".recycle" / "Orphan (1999)" / "Orphan (1999).mkv", 512)
    media(radarr_root / "notes.txt", 10)

    radarr_db(
        tmp_path / "radarr.db",
        [str(radarr_root)],
        [
            (str(radarr_root / "Present (2020)"), "Present (2020) Bluray-1080p.mkv", "Present"),
            (str(radarr_root / "Nameless (2001)"), "Nameless (2001) DVD.mkv", " "),
            (str(radarr_root / "Gone (2010)"), "Gone (2010).mkv", "Gone"),
            (str(radarr_root / "Disc (2003)"), "Disc (2003).iso", "Disc"),
        ],
    )
    sonarr_db(
        tmp_path / "sonarr.db",
        [str(sonarr_root)],
        [(str(sonarr_root / "A Show"), "Season 1/A Show - S01E01.mkv", "A Show")],
    )
    jellyfin_db(
        tmp_path / "jellyfin.db",
        [present, nameless, episode, radarr_root / "Stray (2005)" / "Stray (2005).mkv"],
    )
    return {
        "tmp": tmp_path,
        "movie": movie,
        "radarr_root": radarr_root,
        "sonarr_root": sonarr_root,
        "files": {
            "present": present,
            "nameless": nameless,
            "orphan": orphan,
            "duplicate": duplicate,
            "manual": manual,
            "episode": episode,
            "disc": disc,
        },
    }


def config(library, tools, **limits):
    state = library["tmp"] / "state"
    return {
        "directories": [str(library["movie"]), str(library["radarr_root"]), str(library["sonarr_root"])],
        "arr": {
            "radarr": str(library["tmp"] / "radarr.db"),
            "sonarr": str(library["tmp"] / "sonarr.db"),
        },
        "jellyfin": str(library["tmp"] / "jellyfin.db"),
        "state": str(state / "state.json"),
        "report": str(state / "report.json"),
        "metrics": str(state / "media-integrity.prom"),
        "ffprobe": tools["ffprobe"],
        "ffmpeg": tools["ffmpeg"],
        "limits": {
            "run_seconds": 600,
            "probe_files": 200,
            "probe_seconds": 30,
            "deep_files": 2,
            "deep_seconds": 5,
            "deep_timeout": 30,
            "max_files": 50000,
            **limits,
        },
    }


def run(cfg):
    path = Path(cfg["state"]).parent / "config.json"
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(cfg))
    output = io.StringIO()
    with redirect_stdout(output):
        status = media_integrity.main(["media-integrity", str(path)])
    Path(cfg["metrics"]).write_text(output.getvalue())
    return status


def metric(cfg, name):
    for line in Path(cfg["metrics"]).read_text().splitlines():
        if line.startswith(name + " "):
            return float(line.split()[-1])
    return None


def test_scan_takes_only_video_and_skips_recycle(tmp_path):
    media(tmp_path / "movie" / "a.mkv")
    media(tmp_path / "movie" / "b.MP4")
    media(tmp_path / "movie" / "notes.txt")
    media(tmp_path / "movie" / ".recycle" / "old.mkv")

    files, counts, truncated = media_integrity.scan_library([str(tmp_path / "movie")], 100)

    assert sorted(Path(path).name for path in files) == ["a.mkv", "b.MP4"]
    assert counts == {str(tmp_path / "movie"): 2}
    assert truncated is False


def test_scan_stops_at_the_file_cap(tmp_path):
    for index in range(5):
        media(tmp_path / "movie" / f"{index}.mkv")

    files, _counts, truncated = media_integrity.scan_library([str(tmp_path / "movie")], 3)

    assert len(files) == 3
    assert truncated is True


def test_probe_reports_what_is_missing(tmp_path, tools):
    good = media(tmp_path / "good.mkv")
    silent = media(tmp_path / "silent.mkv")
    blind = media(tmp_path / "blind.mkv")
    broken = media(tmp_path / "broken.mkv")
    tools["answer"](silent, "no_audio")
    tools["answer"](blind, "no_video")
    tools["answer"](broken, "corrupt")

    verdicts = {
        path: media_integrity.probe(tools["ffprobe"], str(path), 10)[0]
        for path in (good, silent, blind, broken)
    }

    assert verdicts == {good: "ok", silent: "no_audio", blind: "no_video", broken: "corrupt"}


def test_findings_across_disk_arr_and_jellyfin(library, tools):
    cfg = config(library, tools)

    assert run(cfg) == 0

    report = json.loads(Path(cfg["report"]).read_text())
    assert report["issues"] == {
        "corrupt": 0,
        "no_audio": 0,
        "no_video": 0,
        "duplicate": 2,
        "orphaned": 1,
        "missing_file": 1,
        "missing_metadata": 1,
        "jellyfin_invisible": 0,
        "jellyfin_untracked": 1,
    }
    assert [Path(item["path"]).name for item in report["details"]["orphaned"]] == ["Orphan (1999).mkv"]
    assert [Path(item["path"]).name for item in report["details"]["missing_file"]] == ["Gone (2010).mkv"]
    assert [Path(item["path"]).name for item in report["details"]["missing_metadata"]] == [
        "Nameless (2001) DVD.mkv"
    ]
    assert [Path(item["path"]).name for item in report["details"]["jellyfin_untracked"]] == [
        "Stray (2005).mkv"
    ]
    assert report["details"]["duplicate"][0]["path"].startswith(str(library["movie"]))
    # A tracked file with an extension the scan skips is present, not missing.
    assert "Disc (2003).iso" not in json.dumps(report["details"]["missing_file"])
    # RelativePath hangs off the series folder, not the root: the episode is not missing.
    assert "A Show - S01E01.mkv" not in json.dumps(report["details"]["missing_file"])


def test_report_is_private_and_metrics_carry_no_names(library, tools):
    cfg = config(library, tools)

    assert run(cfg) == 0

    assert oct(Path(cfg["report"]).stat().st_mode & 0o777) == oct(0o600)
    assert oct(Path(cfg["state"]).stat().st_mode & 0o777) == oct(0o600)
    text = Path(cfg["metrics"]).read_text()
    for needle in ("Present", "Orphan", "Stray", "Nameless", "A Show"):
        assert needle not in text
    assert 'homelab_media_integrity_issues{reason="orphaned"} 1' in text
    assert 'homelab_media_integrity_issues{reason="jellyfin_untracked"} 1' in text
    assert "homelab_media_integrity_last_success_timestamp_seconds " in text
    assert metric(cfg, 'homelab_media_integrity_library_files{directory="movie"}') == 2


def test_second_run_reuses_cached_verdicts_and_does_not_reprobe(library, tools, monkeypatch):
    cfg = config(library, tools)
    calls = []
    original = media_integrity.probe

    def counting(ffprobe, path, timeout):
        calls.append(path)
        return original(ffprobe, path, timeout)

    monkeypatch.setattr(media_integrity, "probe", counting)

    assert run(cfg) == 0
    assert len(calls) == len(library["files"]) - 1  # the .iso is not a scanned extension

    assert run(cfg) == 0

    assert len(calls) == len(library["files"]) - 1  # the .iso is not a scanned extension
    assert metric(cfg, "homelab_media_integrity_files_unchecked") == 0
    assert metric(cfg, "homelab_media_integrity_scans_total") == len(library["files"]) - 1


def test_a_changed_file_is_probed_again(library, tools):
    cfg = config(library, tools)
    assert run(cfg) == 0
    present = library["files"]["present"]
    present.write_bytes(b"y" * 9999)
    tools["answer"](present, "corrupt")

    assert run(cfg) == 0

    report = json.loads(Path(cfg["report"]).read_text())
    assert report["issues"]["corrupt"] == 1
    assert [item["path"] for item in report["details"]["corrupt"]] == [str(present)]


def test_an_empty_file_is_corrupt_without_a_probe(library, tools, monkeypatch):
    empty = media(library["movie"] / "empty.mkv", size=0)
    cfg = config(library, tools)
    monkeypatch.setattr(media_integrity, "probe", lambda *args: ("ok", "", 3600.0))

    assert run(cfg) == 0

    report = json.loads(Path(cfg["report"]).read_text())
    assert [item["path"] for item in report["details"]["corrupt"]] == [str(empty)]


def test_probe_budget_leaves_a_backlog(library, tools):
    cfg = config(library, tools, probe_files=1)

    assert run(cfg) == 0

    assert metric(cfg, "homelab_media_integrity_files_unchecked") == len(library["files"]) - 2


def test_deep_check_rotates_and_reports_a_dead_slice(library, tools):
    cfg = config(library, tools, deep_files=10)
    tools["answer"](library["files"]["manual"], "corrupt", deep=True)

    assert run(cfg) == 0

    report = json.loads(Path(cfg["report"]).read_text())
    assert report["issues"]["corrupt"] == 1
    assert "decode at" in report["details"]["corrupt"][0]["detail"]
    assert metric(cfg, "homelab_media_integrity_deep_checks_total") == len(library["files"]) - 1


def test_a_library_that_cannot_be_walked_does_not_flood_missing_files(library, tools):
    cfg = config(library, tools)
    cfg["directories"] = [
        str(library["tmp"] / "not-mounted"),
        str(library["movie"]),
        str(library["sonarr_root"]),
    ]

    assert run(cfg) == 1

    text = Path(cfg["metrics"]).read_text()
    # The radarr tree was not scanned, so its Arr rows are not called missing.
    assert 'homelab_media_integrity_stage_error{stage="library_not-mounted"} 1' in text
    assert 'homelab_media_integrity_issues{reason="missing_file"} 0' in text
    assert 'homelab_media_integrity_issues{reason="orphaned"} 0' in text


def test_unreadable_database_fails_the_run_but_keeps_the_last_success(library, tools):
    cfg = config(library, tools)
    assert run(cfg) == 0
    first = media_integrity.previous_success(cfg["metrics"])
    assert first > 0
    Path(cfg["jellyfin"]).write_text("not a database")

    assert run(cfg) == 1

    text = Path(cfg["metrics"]).read_text()
    assert "homelab_media_integrity_stage_failed 1" in text
    assert 'homelab_media_integrity_stage_error{stage="jellyfin"} 1' in text
    assert media_integrity.previous_success(cfg["metrics"]) == first
    # The rest of the checks still ran and still reported.
    assert 'homelab_media_integrity_issues{reason="orphaned"} 1' in text


def test_missing_jellyfin_database_only_skips_that_stage(library, tools):
    cfg = config(library, tools)
    cfg["jellyfin"] = None

    assert run(cfg) == 0

    report = json.loads(Path(cfg["report"]).read_text())
    assert report["issues"]["jellyfin_invisible"] == 0
    assert report["issues"]["orphaned"] == 1
    assert "homelab_media_integrity_jellyfin_videos" not in Path(cfg["metrics"]).read_text()


def test_arr_with_a_second_root_folder_is_not_a_pile_of_missing_files(library, tools, tmp_path):
    # Same movie tree reached through two paths; only one of them has to exist.
    other_root = tmp_path / "data-disk" / "radarr"
    media(other_root / "Present (2020)" / "Present (2020) Bluray-1080p.mkv", 4096)
    radarr_db(
        tmp_path / "radarr.db",
        ["/nonexistent/radarr", str(other_root)],
        [("", "Present (2020)/Present (2020) Bluray-1080p.mkv", "Present")],
    )
    cfg = config(library, tools)

    assert run(cfg) == 0

    report = json.loads(Path(cfg["report"]).read_text())
    assert report["issues"]["missing_file"] == 0


def test_jellyfin_snapshot_arrives_on_stdin(library, tools, monkeypatch):
    # The scanner receives only paths, not the database or account credentials.
    cfg = config(library, tools)
    snapshot = Path(cfg["jellyfin"]).read_text()
    cfg["jellyfin"] = "stdin"
    monkeypatch.setattr(media_integrity.sys, "stdin", io.StringIO(snapshot))

    assert run(cfg) == 0

    report = json.loads(Path(cfg["report"]).read_text())
    assert report["issues"]["jellyfin_untracked"] == 1
    assert metric(cfg, "homelab_media_integrity_jellyfin_videos") > 0


def test_state_survives_a_truncated_file(library, tools):
    cfg = config(library, tools)
    assert run(cfg) == 0
    Path(cfg["state"]).write_text("{")

    assert run(cfg) == 0
    assert metric(cfg, "homelab_media_integrity_files_unchecked") == 0
