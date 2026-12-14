"""Publish subtitle coverage from Jellyfin's library database.

Counts, per wanted language, videos whose subtitles are usable text,
image-only, a broken external file, or missing. Titles, file names and user
data stay in the process: only counts leave it.
"""

import os
import sqlite3
import stat
import sys
import time
from collections import Counter

METRIC = "homelab_media_subtitle_videos"

# Only the languages Bazarr's Default profile asks for are reported, so the
# label set stays fixed. Jellyfin stores whichever code its files carry: the
# ISO 639-2 form (dan, eng) or sometimes 639-1. Everything else is ignored.
WANTED = ("da", "en")
CODES = {"dan": "da", "da": "da", "eng": "en", "en": "en"}
STATUSES = ("ok", "image_only", "invalid", "missing")

# Codecs a viewer cannot read as text. Any other codec Jellyfin names is
# treated as text; a stream with no codec at all is left out rather than
# guessed at.
IMAGE_CODECS = frozenset(
    {
        "dvb_subtitle",
        "dvb_teletext",
        "dvbsub",
        "dvd_subtitle",
        "dvdsub",
        "hdmv_pgs_subtitle",
        "pgs",
        "pgssub",
        "teletext",
        "vobsub",
        "xsub",
    }
)


def is_file(path):
    """Whether an external subtitle sidecar is there and not empty."""
    if not path:
        return False
    try:
        info = os.stat(path)
    except OSError:
        return False
    return stat.S_ISREG(info.st_mode) and info.st_size > 0


def statuses(streams):
    """The subtitle status of each wanted language of one video.

    A usable text track wins over a broken download, which wins over a picture
    track: the first is what a viewer reads, the second only looks present, and
    the last is what Bazarr's da/en profile cannot satisfy.
    """
    text = set()
    image = set()
    broken = set()
    for code, codec, external, path in streams:
        name = CODES.get((code or "").lower())
        if not name or not codec:
            continue
        if codec.lower() in IMAGE_CODECS:
            image.add(name)
        # An embedded track cannot be checked on disk; an external one can.
        elif not external or is_file(path):
            text.add(name)
        else:
            broken.add(name)
    for name in WANTED:
        yield (
            name,
            (
                "ok"
                if name in text
                else "invalid"
                if name in broken
                else "image_only"
                if name in image
                else "missing"
            ),
        )


def main():
    db = sys.argv[1]
    counts = Counter()

    # The nightly jellyfin-db-backup copy: immutable means SQLite reads that
    # file alone, so no -wal/-shm appears beside it and nothing is locked.
    connection = sqlite3.connect(f"file:{db}?immutable=1", uri=True)
    try:
        # A video is an item with a video stream; music, folders and people can
        # carry no subtitle worth counting.
        videos = {
            item
            for (item,) in connection.execute(
                "SELECT DISTINCT ItemId FROM MediaStreamInfos WHERE StreamType = 1"
            )
        }
        streams = {}
        for item, code, codec, external, path in connection.execute(
            """SELECT ItemId, Language, Codec, IsExternal, Path
               FROM MediaStreamInfos WHERE StreamType = 2 AND IsForced = 0"""
        ):
            if item in videos:
                streams.setdefault(item, []).append((code, codec, external, path))
    finally:
        connection.close()

    for item in videos:
        for name, status in statuses(streams.get(item, ())):
            counts[name, status] += 1

    # Every series is always present, at 0 when nothing matches, so a dashboard
    # does not lose a language when it becomes fully covered.
    for name in WANTED:
        for status in STATUSES:
            print(
                f'{METRIC}{{language="{name}",status="{status}"}} {counts[name, status]}'
            )
    print(f"homelab_media_subtitle_scan_timestamp_seconds {int(time.time())}")


if __name__ == "__main__":
    main()
