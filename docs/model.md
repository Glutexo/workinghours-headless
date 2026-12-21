# Data model

[Overview](../README.md) · [Architecture](architecture.md) · [Plans](plans.md)

A **work unit** is one timer. It names a project and can have several tag links. A link can carry its own custom value. Changing a project does not recompute the timer's tags.

```mermaid
erDiagram
    Projects ||--o{ WorkUnits : groups
    WorkUnits ||--o{ WorkUnitTags : has
    Tags ||--o{ WorkUnitTags : labels
    Projects ||--o{ ProjectTags : has
    Tags ||--o{ ProjectTags : labels
    Projects {
        int ProjectId PK
        string Name
    }
    WorkUnits {
        int WorkUnitId PK
        int ProjectId
        bigint Start
        bigint End
        bigint Duration
        string Description
        string Details
    }
    Tags {
        int TagId PK
        string Value
    }
    WorkUnitTags {
        int WorkUnitId
        int TagId
        string CustomValue
    }
    ProjectTags {
        int ProjectId
        int TagId
    }
    Settings {
        string SettingId PK
        string Value
    }
    sqlite_sequence {
        string name
        int seq
    }
```

This is a **logical** view with selected catalog columns. Relationships are expectations, not SQL foreign keys. A store can contain orphan links. The [fixture DDL](../Tests/WorkingHoursKitTests/schema.sql) lists every declared column; SQLite creates `sqlite_sequence` for the autoincrement tables.

| Table | Policy |
| --- | --- |
| `WorkUnits` | Only the exact rows authorized by a plan. Running entries are out of scope. |
| `WorkUnitTags` | Preserve all links unless explicitly adding a supported link, attaching tags to an insert, or deleting a timer with its links. |
| `Projects`, `Tags` | Read-only catalogs. Project and tag IDs are different Swift types. |
| `ProjectTags`, `Settings` | Preserve every row. Do not copy project defaults onto a timer or update sync state. |
| `sqlite_sequence` | Only the `WorkUnits` counter may advance, and only on insertion. |

## Time and occupancy

A tick is 100 ns. The model uses signed 64-bit integers, not floating-point dates. It performs no time zone conversion. An open timer (`End = 0`) occupies time from `Start` onward. A supported **result** is a closed timer with `0 < Start < End` and `Duration = End − Start`. Historical records with pauses need not obey that equality; reading a record does not repair it. Never pad a duration to make a text edit pass.

Intervals are half-open. For example, split `[100, 200)` into `[100, 150)` and `[150, 200)` in the same plan. Both pieces can touch at tick 150. Starting the second piece at 149 would overlap the first by one tick. Only inserts and the newly occupied tails of extensions are tested against the **final** timeline. An unrelated old overlap does not prevent a correction elsewhere.

## Identity and preservation

`RecordID<Entity>` prevents mixing identifiers. `CompletedUnit` validates resulting rows; `Target` retains the exact original row and its links. A link with an empty `CustomValue` is not a link with SQL `NULL`. Links have no primary key, so comparing sets would miss lost duplicates. The model compares the **number of occurrences of each row** in all seven tables, independent of row order, including unrelated columns and settings.

`UnitSequence` starts from the original high-water mark, not the number of records or the last surviving ID. It predicts one new ID per insert. An empty table with no counter starts at 1. A missing counter on a nonempty table, duplicate or regressed counter, overflow or an orphan link at the predicted ID stops the plan. SQLite still generates the actual ID. The writer checks it against the prediction and never assigns it directly.

## Supported schema

`DB.verify()` hashes the ordered `(type, name, sql)` entries from `sqlite_master` as a compact JSON array of arrays and requires `PRAGMA integrity_check` to return `ok`. The pinned SHA-256 is `c00695bd5293034cdb12c2c2378c6969e5c1da32bd4f1feeaeaa87365640458b`. Even a new index or a changed DDL spelling can cause a refusal. This is a compatibility check, not a guarantee about a particular app version. Do not patch the fingerprint to force a match.
