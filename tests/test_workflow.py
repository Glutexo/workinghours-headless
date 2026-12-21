"""Exercise the installed commands against an isolated synthetic home."""

import json
import os
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from contextlib import closing
from pathlib import Path

from fixtures import sample_plan, seed


class WorkflowTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name).resolve()
        self.root = self.home / ".workinghours-headless"
        self.store = self.home / "Library/Containers/mac.partl.workinghours/Data/data.db"
        self.store.parent.mkdir(parents=True)
        seed(self.store)
        self.original = self.store.read_bytes()
        self.base = self.root / "base.db"
        self.plan = self.home / "plan.json"
        self.copy = self.root / "preview.db"

    def call(self, *args, ok=True):
        code = "from workinghours_headless.cli import main; import sys; sys.platform='darwin'; raise SystemExit(main())"
        p = subprocess.run(
            [sys.executable, "-I", "-c", code, *args],
            text=True,
            capture_output=True,
            timeout=20,
            env={**os.environ, "HOME": str(self.home)},
        )
        self.assertEqual(p.returncode, 0 if ok else 2, p.stderr)
        if ok:
            return json.loads(p.stdout)
        self.assertFalse(p.stdout)
        return json.loads(p.stderr)["error"]

    def test_backup_inspect_and_show(self):
        backup = self.call("snapshot", self.base)
        self.assertEqual(self.base.stat().st_mode & 0o777, 0o600)
        self.assertEqual(self.root.stat().st_mode & 0o777, 0o700)
        self.assertEqual(backup["source_sha256"], sample_plan(self.base)["source_sha256"])
        info = self.call("inspect", self.base)
        self.assertEqual(info["counts"]["WorkUnits"], 4)
        self.assertNotIn("Task 1", str(info))
        self.assertNotIn("unchanged", str(info))
        detail = self.call("inspect", self.base, "--id", "1")
        op = sample_plan(self.base)["updates"][0]
        for k in ("before", "tags_before"):
            self.assertEqual(detail[k], op[k])
        self.assertIn("already exists", self.call("snapshot", self.base, ok=False))
        self.assertEqual(self.original, self.store.read_bytes())

    def test_snapshot_refuses_live_sidecars(self):
        wal = Path(str(self.store) + "-wal")
        wal.write_bytes(b"foreign")
        self.assertIn("sidecars", self.call("snapshot", self.base, ok=False))
        self.assertFalse(self.base.exists())
        self.assertEqual(wal.read_bytes(), b"foreign")

    def test_inspect_paged_records_and_catalog(self):
        self.root.mkdir(mode=0o700)
        seed(self.base)
        info = self.call("inspect", self.base, "--last", "2", "--catalog")
        self.assertEqual([x["WorkUnitId"] for x in info["records"]], [4, 3])
        self.assertEqual(info["tags"][0], {"TagId": 1, "Value": "Píchačky"})
        self.assertEqual(info["projects"][1], {"ProjectId": 2, "Name": "Travel"})

    def prepare(self):
        self.call("snapshot", self.base)
        self.plan.write_text(json.dumps(sample_plan(self.base)))
        receipt = self.call("preview", self.base, self.copy, "--plan", self.plan)
        self.assertEqual(self.original, self.store.read_bytes())
        return [
            "apply",
            self.base,
            "--plan",
            self.plan,
            "--preview",
            self.copy,
            "--approve",
            receipt["plan_sha256"],
        ]

    def test_apply_and_replay(self):
        args = self.prepare()
        inode = self.store.stat().st_ino
        res = self.call(*args)
        self.assertTrue(res["authority_written"])
        self.assertFalse(res["cloud_sync_verified"])
        self.assertEqual(res["changed_ids"], [1])
        self.assertEqual(inode, self.store.stat().st_ino)
        with closing(sqlite3.connect(self.store)) as c:
            self.assertEqual(
                c.execute("select Description from WorkUnits where WorkUnitId=1").fetchone()[0],
                "Correction",
            )
        saved = self.store.read_bytes()
        self.assertIn("differs", self.call(*args, ok=False))
        self.assertEqual(saved, self.store.read_bytes())

    def test_forged_preview(self):
        args = self.prepare()
        with closing(sqlite3.connect(self.copy)) as c:
            c.execute("delete from Settings")
            c.commit()
        self.assertIn("preview", self.call(*args, ok=False).lower())
        self.assertEqual(self.store.read_bytes(), self.original)

    def test_plan_changed_since_preview(self):
        args = self.prepare()
        self.plan.write_text(self.plan.read_text().replace("Correction", "Changed"))
        self.assertIn("approval", self.call(*args, ok=False))
        self.assertEqual(self.store.read_bytes(), self.original)

    def test_draft_metadata_change(self):
        self.root.mkdir(mode=0o700)
        seed(self.base)
        plan = self.call("plan", self.base, "--id", "1", "--description", "Correction")
        self.assertEqual(plan, sample_plan(self.base))
        self.assertEqual(self.original, self.store.read_bytes())
        self.assertIn(
            "running", self.call("plan", self.base, "--id", "4", "--details", "note", ok=False)
        )
        self.assertIn(
            "change", self.call("plan", self.base, "--id", "1", "--description", "Task 1", ok=False)
        )
