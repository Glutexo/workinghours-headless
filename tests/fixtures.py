"""Synthetic rows only. Preserve schema whitespace for exact compatibility checks."""

import hashlib
import sqlite3
from contextlib import closing

DDL = 'CREATE TABLE "ProjectTags" (\n"ProjectId" integer not null ,\n"TagId" integer not null );\nCREATE TABLE "Projects" (\n"ProjectId" integer primary key autoincrement not null ,\n"Name" varchar not null ,\n"Icon" varchar ,\n"Color" varchar not null ,\n"HourlyRate" float not null ,\n"Currency" varchar not null ,\n"Details" varchar not null ,\n"SortIndex" integer not null ,\n"Hidden" integer not null ,\n"IsLumpSum" integer not null );\nCREATE TABLE "Settings" (\n"SettingId" varchar primary key not null ,\n"Value" varchar );\nCREATE TABLE "Tags" (\n"TagId" integer primary key autoincrement not null ,\n"Value" varchar not null ,\n"Type" integer not null ,\n"SortIndex" integer not null ,\n"AutoAssign" integer not null ,\n"Details" varchar not null ,\n"Icon" varchar ,\n"Color" varchar not null ,\n"AdjustmentValue" float not null , Hidden integer NOT NULL DEFAULT 0);\nCREATE TABLE "WorkUnitTags" (\n"WorkUnitId" integer not null ,\n"TagId" integer not null ,\n"CustomValue" varchar );\nCREATE TABLE "WorkUnits" (\n"WorkUnitId" integer primary key autoincrement not null ,\n"ProjectId" integer not null ,\n"Duration" bigint not null ,\n"End" bigint not null ,\n"Description" varchar not null ,\n"Details" varchar not null ,\n"Start" bigint not null );'
TICK = 10_000_000
START = 630_822_816_000_000_000


def seed(path):
    with closing(sqlite3.connect(path)) as c:
        c.executescript(DDL)
        c.executemany(
            "INSERT INTO Projects VALUES (?, ?, NULL, '', 0, '', '', 0, 0, 0)",
            [(1, "Sample"), (2, "Travel")],
        )
        c.executemany(
            "INSERT INTO Tags VALUES (?, ?, 0, 0, 0, '', NULL, '', 0, 0)",
            [(1, "Píchačky"), (2, "Other")],
        )
        c.execute("INSERT INTO ProjectTags VALUES (1,1)")
        c.execute("INSERT INTO Settings VALUES ('demo', 'unchanged')")
        for i in range(1, 5):
            at = START + i * 7200 * TICK
            c.execute(
                "INSERT INTO WorkUnits VALUES (?,1,?,?,?, ?,?)",
                (
                    i,
                    1800 * TICK if i != 4 else 0,
                    at + 1800 * TICK if i != 4 else 0,
                    "Task " + str(i),
                    "",
                    at,
                ),
            )
            c.execute("INSERT INTO WorkUnitTags VALUES (?,?,NULL)", (i, 1 if i == 1 else 2))
        c.commit()


def sample_plan(path):
    return {
        "format": 1,
        "source_sha256": hashlib.sha256(path.read_bytes()).hexdigest(),
        "updates": [
            {
                "before": {
                    "WorkUnitId": 1,
                    "ProjectId": 1,
                    "Duration": 1800 * TICK,
                    "Start": START + 7200 * TICK,
                    "End": START + 9000 * TICK,
                    "Description": "Task 1",
                    "Details": "",
                },
                "tags_before": [{"WorkUnitId": 1, "TagId": 1, "CustomValue": None}],
                "set": {"Description": "Correction"},
            }
        ],
        "inserts": [],
        "deletes": [],
    }
