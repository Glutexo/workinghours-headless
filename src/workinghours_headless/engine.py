"""Bounded, COPY-ONLY WorkingHours editor. No app calls, no authority writes.
Only accepts an offline snapshot and a new output under the private lab root.
Application acceptance and cloud synchronization are NOT certified.
"""

import copy
import hashlib
import json
import os
import sqlite3
import tempfile
from pathlib import Path

ROOT = Path.home() / ".workinghours-headless"
SCHEMA_SHA = "c00695bd5293034cdb12c2c2378c6969e5c1da32bd4f1feeaeaa87365640458b"
TABLES = (
    "WorkUnits",
    "WorkUnitTags",
    "Projects",
    "Tags",
    "ProjectTags",
    "Settings",
    "sqlite_sequence",
)
ROW_FIELDS = {"WorkUnitId", "ProjectId", "Duration", "End", "Description", "Details", "Start"}


def canon(value):
    return json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":"))


def digest(data):
    return hashlib.sha256(data).hexdigest()


def require(condition, message):
    if not condition:
        raise ValueError(message)


def exact_fields(obj, names):
    require(type(obj) is dict and set(obj) == set(names), "Unexpected payload fields")


def snapshot(c):
    c.row_factory = sqlite3.Row
    return {
        t: sorted([dict(r) for r in c.execute('SELECT * FROM "' + t + '"')], key=canon)
        for t in TABLES
    }


def schema_guard(c):
    ddl = [
        tuple(r) for r in c.execute("SELECT type,name,sql FROM sqlite_master ORDER BY type,name")
    ]
    require(
        digest(json.dumps(ddl, ensure_ascii=False, separators=(",", ":")).encode()) == SCHEMA_SHA,
        "Unsupported database schema",
    )
    require(c.execute("PRAGMA integrity_check").fetchone()[0] == "ok", "Invalid SQLite database")


def validate_row(row, projects):
    exact_fields(row, ROW_FIELDS)
    for k in ("WorkUnitId", "ProjectId", "Duration", "End", "Start"):
        require(type(row[k]) is int and 0 <= row[k] < 2**63, "Invalid integer field")
    require(row["WorkUnitId"] > 0 and row["ProjectId"] in projects, "Invalid row/project ID")
    require(
        row["End"] > 0 and row["Start"] > 0 and row["End"] > row["Start"],
        "Only completed intervals supported",
    )
    require(row["Duration"] == row["End"] - row["Start"], "Duration must equal interval span")
    for k in ("Description", "Details"):
        require(type(row[k]) is str and len(row[k]) <= 65536, "Invalid text field")


def sidecars(path):
    return [Path(str(path) + s) for s in ("-wal", "-journal", "-shm")]


def check_root():
    require(
        ROOT.resolve() == ROOT
        and ROOT.is_dir()
        and ROOT.stat().st_uid == os.getuid()
        and ROOT.stat().st_mode & 0o077 == 0,
        "Expected a private workspace (mode 0700, no symlinks)",
    )


def guarded_path(path, existing):
    check_root()
    p = Path(path).expanduser()
    require(p.suffix == ".db", "Expected .db file")
    require(p.parent.resolve().is_relative_to(ROOT.resolve()), "Only isolated lab files allowed")
    require(p.absolute() == p.resolve(), "Workspace paths cannot contain links or parent traversal")
    if existing:
        require(p.is_file() and not p.is_symlink(), "Expected regular snapshot file")
        require(p.stat().st_nlink == 1, "Hard links refused")
        require(p.resolve().is_relative_to(ROOT.resolve()), "Snapshot outside lab")
    else:
        require(not os.path.lexists(p), "Output already exists")
    return p.resolve()


def no_sidecars(path):
    require(
        not any(os.path.lexists(p) for p in sidecars(path)), "Source/output has SQLite sidecars"
    )


def validate_plan(plan):
    exact_fields(plan, ("format", "source_sha256", "updates", "deletes", "inserts"))
    require(type(plan["format"]) is int and plan["format"] in (1, 2, 3), "Unsupported plan format")
    for k in ("updates", "deletes", "inserts"):
        require(type(plan[k]) is list, "Expected operation list")
    if plan["format"] == 2:
        require(
            not plan["deletes"] and not plan["inserts"],
            "Classification plan may only update existing records",
        )
    if plan["format"] == 3:
        require(not plan["deletes"], "Confirmed-work plan may not delete records")

    require(
        0 < len(plan["updates"]) + len(plan["deletes"]) + len(plan["inserts"]) <= 100,
        "Invalid operation count",
    )


def apply_plan(c, plan):
    require(c.in_transaction, "Explicit transaction required")
    validate_plan(plan)
    before = snapshot(c)
    expected = copy.deepcopy(before)
    projects = {r["ProjectId"] for r in before["Projects"]}
    seen = set()
    changed = []
    added = []
    deleted = []
    inserted_keys = {}
    allowed_fields = (
        {"ProjectId", "Details"}
        if plan["format"] == 2
        else {"End", "Duration", "Details", "Description"}
    )
    for op in plan["updates"]:
        fields = {"before", "tags_before", "set"}
        add_punches = plan["format"] == 3 and type(op) is dict and "add_punches_tag" in op
        if add_punches:
            fields.add("add_punches_tag")
        exact_fields(op, fields)
        old = op["before"]
        exact_fields(old, ROW_FIELDS)
        ident = old["WorkUnitId"]
        require(type(ident) is int and ident not in seen, "Duplicate/invalid target")
        seen.add(ident)
        matches = [r for r in expected["WorkUnits"] if r["WorkUnitId"] == ident]
        require(len(matches) == 1 and canon(matches[0]) == canon(old), "Original row mismatch")
        require(old["End"] != 0, "Running entry cannot be edited")
        require(
            type(op["tags_before"]) is list
            and canon(sorted(op["tags_before"], key=canon))
            == canon([r for r in before["WorkUnitTags"] if r["WorkUnitId"] == ident]),
            "Original tags mismatch",
        )
        changes = op["set"]
        require(
            type(changes) is dict and changes and set(changes) <= allowed_fields,
            "Unsupported update fields",
        )
        new = {**old, **changes}
        validate_row(new, projects)
        matches[0].update(changes)
        cols = sorted(changes)
        c.execute(
            "UPDATE WorkUnits SET "
            + ",".join('"' + k + '"=?' for k in cols)
            + " WHERE WorkUnitId=?",
            [changes[k] for k in cols] + [ident],
        )
        changed.append(ident)
        if add_punches:
            tid = op["add_punches_tag"]
            require(
                type(tid) is int
                and [r["TagId"] for r in before["Tags"] if r["Value"] == "Píchačky"] == [tid],
                "Expected the unique Píchačky tag ID",
            )
            require(
                not any(
                    r["WorkUnitId"] == ident and r["TagId"] == tid for r in expected["WorkUnitTags"]
                ),
                "Píchačky already present",
            )
            association = {"WorkUnitId": ident, "TagId": tid, "CustomValue": None}
            c.execute(
                "INSERT INTO WorkUnitTags (WorkUnitId,TagId,CustomValue) VALUES (?,?,?)",
                (ident, tid, None),
            )
            expected["WorkUnitTags"].append(association)
    for op in plan["deletes"]:
        exact_fields(op, ("before", "tags_before"))
        old = op["before"]
        exact_fields(old, ROW_FIELDS)
        ident = old["WorkUnitId"]
        require(type(ident) is int and ident not in seen, "Duplicate/invalid target")
        seen.add(ident)
        matches = [r for r in expected["WorkUnits"] if r["WorkUnitId"] == ident]
        require(len(matches) == 1 and canon(matches[0]) == canon(old), "Original row mismatch")
        require(old["End"] != 0, "Running entry cannot be deleted")
        require(
            type(op["tags_before"]) is list
            and canon(sorted(op["tags_before"], key=canon))
            == canon([r for r in before["WorkUnitTags"] if r["WorkUnitId"] == ident]),
            "Original tags mismatch",
        )
        c.execute("DELETE FROM WorkUnitTags WHERE WorkUnitId=?", (ident,))
        c.execute("DELETE FROM WorkUnits WHERE WorkUnitId=?", (ident,))
        expected["WorkUnits"] = [r for r in expected["WorkUnits"] if r["WorkUnitId"] != ident]
        expected["WorkUnitTags"] = [r for r in expected["WorkUnitTags"] if r["WorkUnitId"] != ident]
        deleted.append(ident)
    tag_ids = {r["TagId"] for r in before["Tags"]}
    for op in plan["inserts"]:
        exact_fields(op, ("key", "row", "tags"))
        key = op["key"]
        require(
            type(key) is str and 0 < len(key) <= 100 and key not in inserted_keys,
            "Invalid/duplicate insertion key",
        )
        row = op["row"]
        exact_fields(row, ROW_FIELDS - {"WorkUnitId"})
        validate_row({"WorkUnitId": 1, **row}, projects)
        signature = ("ProjectId", "Start", "End", "Description")
        require(
            not any(all(r[k] == row[k] for k in signature) for r in expected["WorkUnits"]),
            "Duplicate interval",
        )
        require(type(op["tags"]) is list, "Expected explicit tag list")
        used_tags = set()
        for tag in op["tags"]:
            exact_fields(tag, ("TagId", "CustomValue"))
            tid = tag["TagId"]
            require(
                type(tid) is int and tid in tag_ids and tid not in used_tags,
                "Invalid/duplicate tag ID",
            )
            used_tags.add(tid)
            require(
                tag["CustomValue"] is None
                or (type(tag["CustomValue"]) is str and len(tag["CustomValue"]) <= 65536),
                "Invalid tag value",
            )
        cols = sorted(row)
        cursor = c.execute(
            "INSERT INTO WorkUnits ("
            + ",".join('"' + k + '"' for k in cols)
            + ") VALUES ("
            + ",".join("?" for _ in cols)
            + ")",
            [row[k] for k in cols],
        )
        ident = cursor.lastrowid
        require(
            not any(link["WorkUnitId"] == ident for link in expected["WorkUnitTags"]),
            "New ID would inherit orphan tag associations",
        )
        expected["WorkUnits"].append({"WorkUnitId": ident, **row})
        added.append(ident)
        inserted_keys[key] = ident
        for tag in op["tags"]:
            c.execute(
                "INSERT INTO WorkUnitTags (WorkUnitId,TagId,CustomValue) VALUES (?,?,?)",
                (ident, tag["TagId"], tag["CustomValue"]),
            )
            expected["WorkUnitTags"].append({"WorkUnitId": ident, **tag})
        sequence = next((r for r in expected["sqlite_sequence"] if r["name"] == "WorkUnits"), None)
        if sequence is None:
            expected["sqlite_sequence"].append({"name": "WorkUnits", "seq": ident})
        else:
            sequence["seq"] = ident
    # Validate the final state, not the order of operations: a split can
    # shorten a row and insert the remainder in a single transaction.
    old_ends = {r["WorkUnitId"]: r["End"] for r in before["WorkUnits"]}
    for row in expected["WorkUnits"]:
        ident = row["WorkUnitId"]
        if ident not in added and (ident not in changed or row["End"] <= old_ends[ident]):
            continue
        start = old_ends.get(ident, row["Start"])
        for other in expected["WorkUnits"]:
            if other["WorkUnitId"] == ident:
                continue
            require(
                other["Start"] >= row["End"] or (other["End"] and other["End"] <= start),
                "New interval overlaps another timer",
            )
    for t in TABLES:
        expected[t].sort(key=canon)
    require(snapshot(c) == expected, "Unintended database changes")
    return {
        "changed_ids": changed,
        "added_ids": added,
        "inserted_keys": inserted_keys,
        "deleted_ids": deleted,
    }


def edit_copy(source, output, plan):
    source = guarded_path(source, True)
    output = guarded_path(output, False)
    no_sidecars(output)
    validate_plan(plan)

    no_sidecars(source)
    before_stat = source.stat()
    raw = source.read_bytes()
    after_stat = source.stat()
    require(
        (before_stat.st_ino, before_stat.st_size, before_stat.st_mtime_ns)
        == (after_stat.st_ino, after_stat.st_size, after_stat.st_mtime_ns),
        "Source changed during read",
    )
    require(digest(raw) == plan["source_sha256"], "Source digest mismatch")
    fd, tmpname = tempfile.mkstemp(prefix=".wh-copy-", suffix=".db", dir=output.parent)
    tmp = Path(tmpname)
    os.close(fd)
    c = None
    try:
        tmp.write_bytes(raw)
        c = sqlite3.connect(tmp)
        schema_guard(c)
        c.execute("BEGIN IMMEDIATE")
        changes = apply_plan(c, plan)
        c.commit()
        schema_guard(c)
        c.close()
        c = None
        no_sidecars(source)
        require(
            digest(source.read_bytes()) == plan["source_sha256"],
            "Source changed before publication",
        )
        no_sidecars(tmp)
        with tmp.open("rb") as stream:
            os.fsync(stream.fileno())
        no_sidecars(output)
        os.link(tmp, output)
        return {
            "authority_written": False,
            "plan_sha256": digest(canon(plan).encode()),
            "output": str(output),
            "source_sha256": plan["source_sha256"],
            "output_sha256": digest(output.read_bytes()),
            **changes,
            "all_other_rows_preserved": True,
            "native_app_acceptance_verified": False,
            "cloud_sync_verified": False,
        }
    finally:
        if c is not None:
            c.close()
        tmp.unlink(missing_ok=True)
        for p in sidecars(tmp):
            p.unlink(missing_ok=True)


def unique_json(pairs):
    result = {}
    for key, value in pairs:
        require(key not in result, "Duplicate JSON key")
        result[key] = value
    return result
