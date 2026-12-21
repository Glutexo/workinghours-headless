"""Read-only inspection and verified backups. Never print Settings contents."""

import os
import sqlite3
import sys
import tempfile
from contextlib import closing, contextmanager
from pathlib import Path

from . import engine as E
from . import offline
from .engine import digest, no_sidecars, require


@contextmanager
def reader(path):
    no_sidecars(path)
    with closing(sqlite3.connect(path.as_uri() + "?mode=ro", uri=True, timeout=1)) as db:
        db.execute("PRAGMA query_only=ON")
        db.execute("BEGIN")
        db.row_factory = sqlite3.Row
        E.schema_guard(db)
        yield db
    no_sidecars(path)


def backup(output):
    live = offline.LIVE
    require(sys.platform == "darwin", "Live backups require macOS")
    require(
        live.is_file() and live.resolve() == live and live.stat().st_nlink == 1,
        "Expected a regular WorkingHours database",
    )
    E.ROOT.mkdir(mode=0o700, exist_ok=True)
    dest = E.guarded_path(output, False)
    no_sidecars(dest)
    no_sidecars(live)
    offline.check_stopped(live)
    identity = live.stat()
    with tempfile.TemporaryDirectory(dir=dest.parent) as tmp:
        stage = Path(tmp) / "snapshot.db"
        stage.touch(mode=0o600, exist_ok=False)
        with reader(live) as db, closing(sqlite3.connect(stage)) as out:
            state = E.snapshot(db)
            db.backup(out)
        with reader(stage) as db:
            require(E.snapshot(db) == state, "Backup readback failed")
        with stage.open("rb") as f:
            os.fsync(f.fileno())
        offline.check_stopped(live)
        no_sidecars(live)
        no_sidecars(dest)
        now = live.stat()
        require(
            os.path.samestat(identity, now) and identity.st_mtime_ns == now.st_mtime_ns,
            "Source changed during backup",
        )
        os.link(stage, dest)
    return {
        "backup": str(dest),
        "source_sha256": digest(dest.read_bytes()),
        "authority_written": False,
    }


def inspect(source, ident=None, last=None, catalog=False):
    path = E.guarded_path(source, True)
    with reader(path) as db:
        info = {
            "source_sha256": digest(path.read_bytes()),
            "counts": {
                t: db.execute(f'SELECT count(*) FROM "{t}"').fetchone()[0] for t in E.TABLES
            },
        }
        if ident is not None:
            require(0 < ident < 2**63, "Invalid ID")
            row = db.execute("SELECT * FROM WorkUnits WHERE WorkUnitId=?", (ident,)).fetchone()
            require(row is not None, "No such record")
            info.update(
                before=dict(row),
                tags_before=[
                    dict(r)
                    for r in db.execute(
                        "SELECT * FROM WorkUnitTags WHERE WorkUnitId=? ORDER BY TagId", (ident,)
                    )
                ],
            )
        if last is not None:
            require(1 <= last <= 1000, "Request 1–1000 records")
            info["records"] = [
                dict(r)
                for r in db.execute(
                    "SELECT * FROM WorkUnits ORDER BY Start DESC, WorkUnitId DESC LIMIT ?", (last,)
                )
            ]
        if catalog:
            info["projects"] = [
                dict(r)
                for r in db.execute("SELECT ProjectId,Name FROM Projects ORDER BY ProjectId")
            ]
            info["tags"] = [
                dict(r) for r in db.execute("SELECT TagId,Value FROM Tags ORDER BY TagId")
            ]
    return info


def draft(source: Path, ident: int, description: str | None, details: str | None) -> dict:
    """Produce a reviewable format-1 edit without writing a database."""
    info = inspect(source, ident=ident)
    row = info["before"]
    require(row["End"] != 0, "Cannot edit a running timer")
    fields = {"Description": description, "Details": details}
    changes = {k: v for k, v in fields.items() if v is not None and v != row[k]}
    require(changes, "Specify an actual change")
    E.validate_row({**row, **changes}, {row["ProjectId"]})
    return {
        "format": 1,
        "source_sha256": info["source_sha256"],
        "updates": [{"before": row, "tags_before": info["tags_before"], "set": changes}],
        "inserts": [],
        "deletes": [],
    }
