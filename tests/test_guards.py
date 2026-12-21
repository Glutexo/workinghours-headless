import io
import json
import sqlite3
import subprocess
import tempfile
import unittest
from contextlib import closing, redirect_stdout
from pathlib import Path
from unittest.mock import patch

from fixtures import START, TICK, sample_plan, seed

from workinghours_headless import cli, engine, offline


class GuardTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.folder = Path(tmp.name).resolve()
        self.enterContext(patch.object(engine, "ROOT", self.folder))
        self.base = self.folder / "base.db"
        self.target = self.folder / "target.db"
        seed(self.base)
        self.target.write_bytes(self.base.read_bytes())

    def test_inconclusive_handle_check_rolls_back(self):
        ps = subprocess.CompletedProcess([], 0, "", "")
        absent = subprocess.CompletedProcess([], 1, "", "")
        with (
            patch.object(subprocess, "run", side_effect=[ps, absent, ps, absent]),
            self.assertRaisesRegex(ValueError, "own handle"),
        ):
            offline.apply_offline(self.target, self.base, sample_plan(self.base))
        self.assertEqual(self.target.read_bytes(), self.base.read_bytes())

    def test_sidecar_appearing_during_check_prevents_read_write_open(self):
        side = Path(str(self.target) + "-journal")
        original = sqlite3.connect

        def connect(database, *args, **kwargs):
            self.assertNotIn("mode=rw", str(database))
            return original(database, *args, **kwargs)

        with (
            patch.object(offline, "check_stopped", side_effect=lambda _: side.write_bytes(b"new")),
            patch.object(sqlite3, "connect", connect),
            self.assertRaisesRegex(ValueError, "sidecars"),
        ):
            offline.apply_offline(self.target, self.base, sample_plan(self.base))
        self.assertEqual(side.read_bytes(), b"new")

    def test_orphan_tag_must_not_be_inherited(self):
        with closing(sqlite3.connect(self.base)) as db:
            db.execute("INSERT INTO WorkUnitTags VALUES (5, 2, NULL)")
            db.commit()
        plan = sample_plan(self.base)
        row = plan["updates"].pop()["before"]
        del row["WorkUnitId"]
        row.update(Start=START, End=START + 1800 * TICK)
        plan["inserts"] = [{"key": "early", "row": row, "tags": []}]
        dest = self.folder / "new.db"
        with self.assertRaisesRegex(ValueError, "orphan"):
            engine.edit_copy(self.base, dest, plan)
        self.assertFalse(dest.exists())

    def test_private_details_on_stdin(self):
        out = io.StringIO()
        with patch("sys.stdin", io.StringIO("Notes\nsecond line\n")), redirect_stdout(out):
            self.assertEqual(cli.main(["plan", str(self.base), "--id", "1", "--details", "-"]), 0)
        edit = json.loads(out.getvalue())["updates"][0]
        self.assertEqual(edit["set"], {"Details": "Notes\nsecond line"})
