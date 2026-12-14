"""Validate one Restic-restored DB or SQL dump on stdin inside a transient unit."""

import shutil
import sqlite3
import sys
from pathlib import Path
from tempfile import TemporaryDirectory


def load_sql(db):
    # sqlite3 -safe rejects sqlite_sequence in real AUTOINCREMENT dumps. Use
    # the SQL API (no shell commands), forbid ATTACH and stream big dumps.
    db.setlimit(sqlite3.SQLITE_LIMIT_ATTACHED, 0)
    pending = ""
    last = ""
    for line in sys.stdin.buffer:
        pending += line.decode("utf-8")
        if line.rstrip().endswith(b";") and sqlite3.complete_statement(pending):
            db.execute(pending)
            last = pending.strip()
            pending = ""
    if last != "COMMIT;" or pending.strip() or db.in_transaction:
        raise ValueError("Incomplete SQLite dump")


def verify(source, path):
    dump = source.suffix == ".sql"
    if not dump:
        with path.open("wb") as handle:
            shutil.copyfileobj(sys.stdin.buffer, handle)
    db = sqlite3.connect(path, isolation_level=None)
    try:
        if dump:
            load_sql(db)
        if db.execute("PRAGMA integrity_check(1)").fetchone() != ("ok",):
            raise ValueError("SQLite integrity check failed")
        # A newly created SQLite database also passes integrity_check.
        minimum = (
            1
            if source.name
            in {"playback_reporting.db", "introskipper-v2.db", "sabnzbd.sql"}
            else 5
        )
        if (
            db.execute(
                "SELECT count(*) FROM sqlite_schema WHERE type='table'"
            ).fetchone()[0]
            < minimum
        ):
            raise ValueError("Incomplete schema")
    finally:
        db.close()


with TemporaryDirectory() as scratch:
    verify(Path(sys.argv[1]), Path(scratch) / "restored.db")
