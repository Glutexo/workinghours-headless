"""Explicitly authorized offline WorkingHours transaction. Never launches apps.
Requires a complete matching backup and WorkingHours stopped. Preserves inode,
untargeted data and timer settings. Native reload/cloud propagation unverified.
"""

import os
import sqlite3
import subprocess
import sys
from contextlib import closing
from pathlib import Path

from . import engine as E
from .engine import digest, no_sidecars, require, snapshot

LIVE = Path.home() / "Library/Containers/mac.partl.workinghours/Data/data.db"


def check_stopped(target, *, in_transaction=False):
    p = subprocess.run(
        ["/bin/ps", "-axo", "pid=,comm="], capture_output=True, text=True, timeout=10
    )
    require(p.returncode == 0, "Cannot verify process state")
    require(
        not any("/WorkingHours.app/" in line for line in p.stdout.splitlines()),
        "WorkingHours is running",
    )
    p = subprocess.run(
        [
            "/usr/sbin/lsof" if Path("/usr/sbin/lsof").is_file() else "/usr/bin/lsof",
            "-n",
            "-t",
            str(target),
        ],
        capture_output=True,
        text=True,
        timeout=10,
    )
    require(p.returncode in (0, 1) and not p.stderr.strip(), "Cannot verify open database handles")
    holders = set(p.stdout.split())
    if in_transaction:
        require(p.returncode == 0 and str(os.getpid()) in holders, "Cannot verify own handle")
        holders.remove(str(os.getpid()))
    require(not holders, "Other process holds the database")
    require(in_transaction or p.returncode == 1, "Inconclusive handle check")


def apply_offline(target, baseline, plan, *, approval=None, preview=None):
    target = Path(target).expanduser()
    baseline = E.guarded_path(baseline, True)
    require(target.is_file() and not target.is_symlink(), "Expected existing regular target")
    require(target.stat().st_nlink == 1 and target.resolve() == target, "Target must not use links")
    if target == LIVE:
        require(approval == digest(E.canon(plan).encode()), "Explicit plan approval required")
        require(sys.platform == "darwin", "Live writes require macOS")
        require(preview is not None, "A verified preview is required")
        preview = E.guarded_path(preview, True)
        require(preview != baseline, "Preview must be distinct from baseline")
        no_sidecars(preview)
    else:
        E.guarded_path(target, True)
    require(target.resolve() != baseline.resolve(), "Backup and target must differ")
    E.validate_plan(plan)
    no_sidecars(target)
    no_sidecars(baseline)
    require(digest(baseline.read_bytes()) == plan["source_sha256"], "Backup digest mismatch")
    with closing(sqlite3.connect(baseline.as_uri() + "?mode=ro", uri=True)) as b:
        E.schema_guard(b)
        before = snapshot(b)
    if target == LIVE:
        with closing(sqlite3.connect(preview.as_uri() + "?mode=ro", uri=True)) as p:
            E.schema_guard(p)
            approved_state = snapshot(p)
        no_sidecars(preview)
        # Rehearse on an isolated database, not on the authority. Require
        # the user's preview to match all tables, not only the edited IDs.
        import tempfile

        with tempfile.TemporaryDirectory(dir=E.ROOT) as folder:
            rehearsal = Path(folder) / "rehearsal.db"
            E.edit_copy(baseline, rehearsal, plan)
            with closing(sqlite3.connect(rehearsal.as_uri() + "?mode=ro", uri=True)) as test:
                require(snapshot(test) == approved_state, "Preview does not match approved plan")
    check_stopped(target)
    current = target.stat()
    require(current.st_nlink == 1 and target.resolve() == target, "Target must not use links")
    identity = (current.st_dev, current.st_ino)
    no_sidecars(target)
    with closing(sqlite3.connect(target.as_uri() + "?mode=rw", uri=True, timeout=1)) as c:
        c.execute("BEGIN EXCLUSIVE")
        try:
            E.schema_guard(c)
            require(snapshot(c) == before, "Live database differs from verified backup")
            changes = E.apply_plan(c, plan)
            expected = snapshot(c)
            E.schema_guard(c)
            if target == LIVE:
                require(expected == approved_state, "Preview differs from transaction")
            check_stopped(target, in_transaction=True)
            require(
                (target.stat().st_dev, target.stat().st_ino) == identity, "Target identity changed"
            )
            no_sidecars(baseline)
            require(digest(baseline.read_bytes()) == plan["source_sha256"], "Backup changed")
            c.commit()
        except BaseException:
            c.rollback()
            raise
    no_sidecars(target)
    with closing(sqlite3.connect(target.as_uri() + "?mode=ro", uri=True)) as c:
        c.execute("PRAGMA query_only=ON")
        c.execute("BEGIN")
        E.schema_guard(c)
        require(snapshot(c) == expected, "Post-commit verification failed; inspect before retrying")
    require(
        (target.stat().st_dev, target.stat().st_ino) == identity,
        "Post-commit target identity changed",
    )
    return {
        "target_written": True,
        "authority_written": target == LIVE,
        "target": str(target),
        "backup": str(baseline),
        "source_sha256": plan["source_sha256"],
        "target_sha256": digest(target.read_bytes()),
        "plan_sha256": digest(E.canon(plan).encode()),
        **changes,
        "inode_preserved": True,
        "all_other_rows_preserved": True,
        "native_app_acceptance_verified": False,
        "cloud_sync_verified": False,
    }
