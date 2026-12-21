import hashlib
import json
import os
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from contextlib import closing
from pathlib import Path
from unittest.mock import patch

from fixtures import START, TICK, seed


def snapshot(path):
    with closing(sqlite3.connect(path.as_uri() + "?mode=ro", uri=True)) as c:
        c.row_factory = sqlite3.Row
        return {
            table: sorted(
                [dict(r) for r in c.execute('SELECT * FROM "' + table + '"')],
                key=lambda x: json.dumps(x, sort_keys=True),
            )
            for table in [
                "WorkUnits",
                "WorkUnitTags",
                "Projects",
                "Tags",
                "ProjectTags",
                "Settings",
                "sqlite_sequence",
            ]
        }


class CopyWriteTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.home = Path(self.tmp.name).resolve()
        self.directory = self.home / ".workinghours-headless"
        self.directory.mkdir(mode=0o700)
        self.src = self.directory / "input.db"
        seed(self.src)
        self.before = snapshot(self.src)
        self.sha = hashlib.sha256(self.src.read_bytes()).hexdigest()
        self.out = self.directory / "output.db"

    def tearDown(self):
        self.tmp.cleanup()

    def plan(self):
        row = next(r for r in self.before["WorkUnits"] if r["WorkUnitId"] == 1)
        tags = [r for r in self.before["WorkUnitTags"] if r["WorkUnitId"] == 1]
        return {
            "format": 1,
            "source_sha256": self.sha,
            "updates": [
                {
                    "before": row,
                    "tags_before": tags,
                    "set": {
                        "End": row["Start"] + 3600 * 10_000_000,
                        "Duration": 3600 * 10_000_000,
                        "Details": "Corrected interval.",
                    },
                }
            ],
            "deletes": [],
            "inserts": [],
        }

    def run_plan(self, plan=None, out=None):
        f = self.directory / "plan.json"
        f.write_text(json.dumps(plan or self.plan()))
        return subprocess.run(
            [
                sys.executable,
                "-I",
                "-m",
                "workinghours_headless",
                "preview",
                str(self.src),
                str(out or self.out),
                "--plan",
                str(f),
            ],
            text=True,
            capture_output=True,
            timeout=15,
            env={**os.environ, "HOME": str(self.home)},
        )

    def test_completed_interval_edit_preserves_every_other_row(self):
        p = self.run_plan()
        self.assertEqual(p.returncode, 0, p.stderr)
        after = snapshot(self.out)
        expected = self.before
        row = next(r for r in expected["WorkUnits"] if r["WorkUnitId"] == 1)
        row.update(
            End=row["Start"] + 3600 * 10_000_000,
            Duration=3600 * 10_000_000,
            Details="Corrected interval.",
        )
        expected["WorkUnits"].sort(key=lambda x: json.dumps(x, sort_keys=True))
        self.assertEqual(after, expected)
        self.assertEqual(hashlib.sha256(self.src.read_bytes()).hexdigest(), self.sha)
        with closing(sqlite3.connect(self.out)) as c:
            self.assertEqual(c.execute("PRAGMA integrity_check").fetchone()[0], "ok")
        self.assertFalse(json.loads(p.stdout)["authority_written"])

    def test_create_completed_record_and_explicit_tags(self):
        plan = self.plan()
        plan["updates"] = []
        start = START + 60 * TICK
        row = {
            "ProjectId": 1,
            "Start": start,
            "End": start + 32 * 60 * 10_000_000,
            "Duration": 32 * 60 * 10_000_000,
            "Description": "Sample block",
            "Details": "Approved estimated morning block.",
        }
        plan["inserts"] = [
            {
                "key": "morning",
                "row": row,
                "tags": [{"TagId": 1, "CustomValue": None}, {"TagId": 2, "CustomValue": None}],
            }
        ]
        p = self.run_plan(plan)
        self.assertEqual(p.returncode, 0, p.stderr)
        result = json.loads(p.stdout)
        ident = result["added_ids"][0]
        expected = self.before
        expected["WorkUnits"].append({"WorkUnitId": ident, **row})
        expected["WorkUnitTags"] += [{"WorkUnitId": ident, **t} for t in plan["inserts"][0]["tags"]]
        next(r for r in expected["sqlite_sequence"] if r["name"] == "WorkUnits")["seq"] = ident
        for table in expected:
            expected[table].sort(key=lambda x: json.dumps(x, sort_keys=True))
        self.assertEqual(snapshot(self.out), expected)
        self.assertEqual(result["inserted_keys"], {"morning": ident})
        self.assertEqual(hashlib.sha256(self.src.read_bytes()).hexdigest(), self.sha)

    def test_classification_plan_moves_completed_record_without_changing_times_or_tags(self):
        import copy

        plan = self.plan()
        plan["format"] = 2
        row = plan["updates"][0]["before"]
        self.assertNotEqual(row["ProjectId"], 2)
        changed = {"ProjectId": 2, "Details": "Confirmed transfer classification."}
        plan["updates"][0]["set"] = changed
        p = self.run_plan(plan)
        self.assertEqual(p.returncode, 0, p.stderr)
        expected = copy.deepcopy(self.before)
        next(r for r in expected["WorkUnits"] if r["WorkUnitId"] == row["WorkUnitId"]).update(
            changed
        )
        expected["WorkUnits"].sort(key=lambda r: json.dumps(r, sort_keys=True))
        self.assertEqual(snapshot(self.out), expected)
        self.assertEqual(snapshot(self.src), self.before)
        self.assertEqual(json.loads(p.stdout)["changed_ids"], [row["WorkUnitId"]])

    def test_confirmed_work_tag_on_reused_record_preserves_other_associations(self):
        import copy

        plan = self.plan()
        plan["format"] = 3
        row = next(r for r in self.before["WorkUnits"] if r["WorkUnitId"] == 3)
        tags = [r for r in self.before["WorkUnitTags"] if r["WorkUnitId"] == 3]
        self.assertNotIn(1, [r["TagId"] for r in tags])
        plan["updates"] = [
            {
                "before": row,
                "tags_before": tags,
                "set": {"Description": "Start"},
                "add_punches_tag": 1,
            }
        ]
        p = self.run_plan(plan)
        self.assertEqual(p.returncode, 0, p.stderr)
        expected = copy.deepcopy(self.before)
        next(r for r in expected["WorkUnits"] if r["WorkUnitId"] == 3)["Description"] = "Start"
        expected["WorkUnitTags"].append({"WorkUnitId": 3, "TagId": 1, "CustomValue": None})
        for table in expected:
            expected[table].sort(key=lambda r: json.dumps(r, sort_keys=True))
        self.assertEqual(snapshot(self.out), expected)
        self.assertEqual(snapshot(self.src), self.before)

    def test_confirmed_work_tag_refuses_wrong_tag_or_adding_duplicate(self):
        plan = self.plan()
        plan["format"] = 3
        op = plan["updates"][0]
        op["set"] = {"Details": "confirmed"}
        self.assertIn(1, [x["TagId"] for x in op["tags_before"]])
        for tag in (1, 2, True, 999999):
            with self.subTest(tag=tag):
                op["add_punches_tag"] = tag
                self.assert_refused(plan)

    def test_classification_plan_refuses_time_edits_unknown_projects_and_deletes(self):
        plan = self.plan()
        plan["format"] = 2
        op = plan["updates"][0]
        row = op["before"]
        op["set"] = {
            "ProjectId": 2,
            "End": row["End"] + 10_000_000,
            "Duration": row["Duration"] + 10_000_000,
        }
        self.assert_refused(plan)
        op["set"] = {"ProjectId": 999999}
        self.assert_refused(plan)
        op["set"] = {"ProjectId": True}
        self.assert_refused(plan)
        op["set"] = {"ProjectId": 2}
        plan["deletes"] = [{"before": row, "tags_before": op["tags_before"]}]
        self.assert_refused(plan)

    def test_delete_exact_finished_entry_and_its_tags_only(self):
        plan = self.plan()
        plan["updates"] = []
        row = next(r for r in self.before["WorkUnits"] if r["WorkUnitId"] == 2)
        tags = [r for r in self.before["WorkUnitTags"] if r["WorkUnitId"] == 2]
        plan["deletes"] = [{"before": row, "tags_before": tags}]
        p = self.run_plan(plan)
        self.assertEqual(p.returncode, 0, p.stderr)
        expected = self.before
        expected["WorkUnits"] = [r for r in expected["WorkUnits"] if r["WorkUnitId"] != 2]
        expected["WorkUnitTags"] = [r for r in expected["WorkUnitTags"] if r["WorkUnitId"] != 2]
        self.assertEqual(snapshot(self.out), expected)
        self.assertEqual(json.loads(p.stdout)["deleted_ids"], [2])
        self.assertEqual(hashlib.sha256(self.src.read_bytes()).hexdigest(), self.sha)

    def assert_refused(self, plan=None, out=None):
        original = self.src.read_bytes()
        p = self.run_plan(plan, out)
        self.assertNotEqual(p.returncode, 0, p.stdout)
        self.assertEqual(self.src.read_bytes(), original)
        self.assertFalse(self.out.exists())
        self.assertFalse(list(self.directory.glob(".wh-copy-*")))

    def test_bad_payloads_refuse_without_publishing(self):
        import copy

        base = self.plan()
        variants = []
        q = copy.deepcopy(base)
        q["source_sha256"] = "0" * 64
        variants.append(q)
        q = copy.deepcopy(base)
        q["unknown"] = True
        variants.append(q)
        q = copy.deepcopy(base)
        q["updates"][0]["before"]["Details"] = "stale"
        variants.append(q)
        q = copy.deepcopy(base)
        q["updates"][0]["tags_before"] = []
        variants.append(q)
        q = copy.deepcopy(base)
        q["updates"][0]["set"]["Duration"] = True
        variants.append(q)
        q = copy.deepcopy(base)
        q["updates"][0]["set"]["Duration"] -= 1
        variants.append(q)
        q = copy.deepcopy(base)
        q["updates"][0]["set"]["Start"] = 1
        variants.append(q)
        q = copy.deepcopy(base)
        q["updates"].append(copy.deepcopy(q["updates"][0]))
        variants.append(q)
        q = copy.deepcopy(base)
        q["deletes"] = [
            {"before": q["updates"][0]["before"], "tags_before": q["updates"][0]["tags_before"]}
        ]
        variants.append(q)
        for i, q in enumerate(variants):
            with self.subTest(case=i):
                self.assert_refused(q)

    def test_existing_output_is_never_overwritten(self):
        self.out.write_bytes(b"existing")
        p = self.run_plan()
        self.assertNotEqual(p.returncode, 0)
        self.assertEqual(self.out.read_bytes(), b"existing")

    def test_output_cannot_be_authority_or_input(self):
        for out in [self.home / "Library/Containers/mac.partl.workinghours/Data/data.db", self.src]:
            with self.subTest(target=str(out)):
                self.assert_refused(out=out)

    def test_source_sidecars_refused(self):
        Path(str(self.src) + "-wal").write_bytes(b"uncommitted")
        self.assert_refused()

    def test_unknown_schema_refused_even_with_matching_hash(self):
        with closing(sqlite3.connect(self.src)) as c:
            c.execute("CREATE TABLE UnknownTable (x)")
            c.commit()
        q = self.plan()
        q["source_sha256"] = hashlib.sha256(self.src.read_bytes()).hexdigest()
        self.assert_refused(q)

    def test_running_target_refused(self):
        with closing(sqlite3.connect(self.src)) as c:
            c.execute("UPDATE WorkUnits SET End=0 WHERE WorkUnitId=1")
            c.commit()
        self.before = snapshot(self.src)
        self.sha = hashlib.sha256(self.src.read_bytes()).hexdigest()
        self.assert_refused()

    def test_second_invalid_operation_rolls_back_whole_batch(self):
        q = self.plan()
        q["deletes"] = [
            {
                "before": next(r for r in self.before["WorkUnits"] if r["WorkUnitId"] == 2),
                "tags_before": [],
            }
        ]
        self.assert_refused(q)

    def test_no_app_launch_network_or_source_write(self):
        file = self.directory / "audit-plan.json"
        file.write_text(json.dumps(self.plan()))
        code = """import sys,json,os
from pathlib import Path
from workinghours_headless.engine import edit_copy
source=Path(sys.argv[2]);output=Path(sys.argv[3]);plan=json.loads(Path(sys.argv[4]).read_text())
def audit(event,args):
 if event in ('subprocess.Popen','os.system','os.posix_spawn','socket.connect'):raise RuntimeError('Forbidden external action')
 if event=='open' and isinstance(args[0],(str,bytes)) and Path(args[0])==source and args[2] & (os.O_WRONLY|os.O_RDWR):raise RuntimeError('Source write')
sys.addaudithook(audit)
print(json.dumps(edit_copy(source,output,plan)))
"""
        p = subprocess.run(
            [sys.executable, "-I", "-c", code, "probe", str(self.src), str(self.out), str(file)],
            capture_output=True,
            text=True,
            timeout=15,
            env={**os.environ, "HOME": str(self.home)},
        )
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertTrue(self.out.exists())
        self.assertEqual(hashlib.sha256(self.src.read_bytes()).hexdigest(), self.sha)

    def test_existing_valid_destination_wal_is_refused(self):
        stage = self.directory / "stage.db"
        stage.write_bytes(self.src.read_bytes())
        with closing(sqlite3.connect(stage)) as c:
            c.execute("PRAGMA journal_mode=WAL")
            c.execute("PRAGMA wal_autocheckpoint=0")
            c.execute("UPDATE WorkUnits SET Details='STALE_WAL_REPLAY_SENTINEL' WHERE WorkUnitId=1")
            c.commit()
            for suffix in ("-wal", "-shm"):
                Path(str(self.out) + suffix).write_bytes(Path(str(stage) + suffix).read_bytes())
        sidecar_bytes = {
            suffix: Path(str(self.out) + suffix).read_bytes() for suffix in ("-wal", "-shm")
        }
        p = self.run_plan()
        observed = None
        if self.out.exists():
            with closing(sqlite3.connect(self.out.as_uri() + "?mode=ro", uri=True)) as c:
                observed = c.execute("SELECT Details FROM WorkUnits WHERE WorkUnitId=1").fetchone()[
                    0
                ]
        self.assertNotEqual(p.returncode, 0, f"Published target replays stale WAL: {observed}")
        self.assertFalse(self.out.exists())
        self.assertEqual(hashlib.sha256(self.src.read_bytes()).hexdigest(), self.sha)
        for suffix, data in sidecar_bytes.items():
            self.assertEqual(Path(str(self.out) + suffix).read_bytes(), data)

    def test_dangling_sidecar_symlinks_are_refused(self):
        for target in (self.src, self.out):
            for suffix in ("-wal", "-shm", "-journal"):
                with self.subTest(target=target.name, suffix=suffix):
                    side = Path(str(target) + suffix)
                    side.symlink_to(self.directory / "nonexistent")
                    try:
                        self.assert_refused()
                    finally:
                        side.unlink()
                        self.out.unlink(missing_ok=True)

    def test_sidecar_arriving_before_publication_is_refused(self):
        from workinghours_headless import engine

        original = engine.no_sidecars
        hits = []

        def hook(path):
            if path.name.startswith(".wh-copy-"):
                Path(str(self.out) + "-journal").write_bytes(b"new foreign sidecar")
                hits.append(True)
            return original(path)

        with (
            patch.object(engine, "no_sidecars", hook),
            patch.object(engine, "ROOT", self.directory),
        ):
            with self.assertRaisesRegex(ValueError, "sidecars"):
                engine.edit_copy(self.src, self.out, self.plan())
        self.assertTrue(hits)
        self.assertFalse(self.out.exists())
        self.assertEqual(Path(str(self.out) + "-journal").read_bytes(), b"new foreign sidecar")

    def test_refuse_new_overlap_and_zero_span(self):
        for dt in (0, 10):
            plan = self.plan()
            op = plan["updates"].pop()
            row = op["before"].copy()
            row.pop("WorkUnitId")
            row.update(Description="New activity", Duration=dt, End=row["Start"] + dt)
            plan["inserts"] = [{"key": "draft", "row": row, "tags": []}]
            self.assert_refused(plan)

    def test_refuse_update_extending_into_next_record(self):
        plan = self.plan()
        op = plan["updates"][0]
        op["set"].update(Duration=7500 * TICK, End=op["before"]["Start"] + 7500 * TICK)
        self.assert_refused(plan)

    def test_before_boolean_is_not_an_integer(self):
        plan = self.plan()
        plan["updates"][0]["tags_before"][0]["TagId"] = True
        self.assert_refused(plan)

    def test_duplicate_json_key(self):
        raw = json.dumps(self.plan()).replace('"format": 1', '"format": 2, "format": 1')
        from workinghours_headless.cli import load_plan

        f = self.directory / "dup.json"
        f.write_text(raw)
        with self.assertRaisesRegex(ValueError, "Duplicate"):
            load_plan(f)

    def test_symlinked_workspace_is_not_a_private_root(self):
        self.directory.rename(self.home / "external")
        self.directory.symlink_to(self.home / "external")
        self.assert_refused()
