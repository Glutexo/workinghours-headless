import os
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from contextlib import closing
from pathlib import Path
from unittest.mock import patch

from fixtures import sample_plan, seed

from workinghours_headless import engine, offline


def snap(p):
    with closing(sqlite3.connect(p.as_uri() + "?mode=ro", uri=True)) as c:
        return {
            t: list(c.execute("SELECT * FROM " + t + " ORDER BY rowid"))
            for t in [
                "WorkUnits",
                "WorkUnitTags",
                "Projects",
                "Tags",
                "ProjectTags",
                "Settings",
                "sqlite_sequence",
            ]
        }


class OfflineTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name).resolve()
        self.base = self.dir / "source.db"
        seed(self.base)
        self.target = self.dir / "target.db"
        self.target.write_bytes(self.base.read_bytes())
        self.before = snap(self.target)
        self.plan = sample_plan(self.base)
        self.enterContext(patch.object(engine, "ROOT", self.dir))

    def apply(self):
        return offline.apply_offline(self.target, self.base, self.plan)

    def test_apply_exact_verified_plan_without_replacing_inode(self):
        inode = self.target.stat().st_ino
        res = self.apply()
        expected = self.before
        row = list(expected["WorkUnits"][0])
        row[4] = "Correction"
        expected["WorkUnits"][0] = tuple(row)
        self.assertEqual(snap(self.target), expected)
        self.assertEqual(self.target.stat().st_ino, inode)
        self.assertTrue(res["target_written"])
        self.assertFalse(res["authority_written"])

    def test_busy_before_write_refuses(self):
        with (
            patch.object(offline, "check_stopped", side_effect=ValueError("busy")),
            self.assertRaisesRegex(ValueError, "busy"),
        ):
            self.apply()
        self.assertEqual(snap(self.target), self.before)

    def test_busy_before_commit_rolls_back(self):
        with (
            patch.object(offline, "check_stopped", side_effect=[None, ValueError("appeared")]),
            self.assertRaisesRegex(ValueError, "appeared"),
        ):
            self.apply()
        self.assertEqual(snap(self.target), self.before)

    def test_stale_baseline_does_not_erase_newer_data(self):
        with closing(sqlite3.connect(self.target)) as c:
            c.execute("UPDATE WorkUnits SET Details='NEWER_USER_EDIT' WHERE WorkUnitId=3")
            c.commit()
        current = snap(self.target)
        with self.assertRaisesRegex(ValueError, "differs"):
            self.apply()
        self.assertEqual(snap(self.target), current)

    def test_existing_target_sidecar_refused(self):
        side = Path(str(self.target) + "-wal")
        side.write_bytes(b"foreign sidecar")
        with self.assertRaisesRegex(ValueError, "sidecars"):
            self.apply()
        self.assertEqual(side.read_bytes(), b"foreign sidecar")
        side.unlink()
        self.assertEqual(snap(self.target), self.before)

    def test_real_other_process_holding_target_refused(self):
        import select

        code = "import sqlite3,sys; c=sqlite3.connect(sys.argv[1]);c.execute('SELECT COUNT(*) FROM WorkUnits').fetchone();print('READY',flush=True);sys.stdin.readline();c.close()"
        p = subprocess.Popen(
            [sys.executable, "-I", "-c", code, str(self.target)],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        try:
            self.assertTrue(select.select([p.stdout], [], [], 5)[0])
            self.assertEqual(p.stdout.readline().strip(), "READY")
            with self.assertRaisesRegex(ValueError, "holds"):
                self.apply()
        finally:
            p.communicate("stop\n", timeout=5)
        self.assertEqual(snap(self.target), self.before)

    def test_hardlinked_target_cannot_mutate_another_store(self):
        other = self.dir / "other.db"
        os.link(self.target, other)
        with self.assertRaisesRegex(ValueError, "link"):
            self.apply()
        self.assertEqual(self.before, snap(other))

    def test_unconfirmed_live_operation_refused(self):
        with (
            patch.object(offline, "LIVE", self.target),
            self.assertRaisesRegex(ValueError, "approval"),
        ):
            self.apply()
        self.assertEqual(snap(self.target), self.before)

    def test_cannot_replay_against_changed_target(self):
        self.apply()
        after = snap(self.target)
        with self.assertRaisesRegex(ValueError, "differs"):
            self.apply()
        self.assertEqual(snap(self.target), after)
