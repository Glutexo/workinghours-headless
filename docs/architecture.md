# From a plan to a verified transaction

[Overview](../README.md) · [Data model](model.md) · [Safety](safety.md)

There are two separate questions: **What should the data look like?** and **Did SQLite produce exactly that state?** The first does not require a database connection. The second runs under an exclusive transaction and again after reopening the file.

```mermaid
flowchart TD
  J[Strict JSON] --> P[Typed plan]
  P --> M[Pure Swift projection]
  B[Original seven tables] --> M
  M --> R[Receipt fields]
  M --> E[Expected seven tables]
  M --> W[Ordered mutations]
  W --> S[Bound SQLite statements]
  S --> V{All rows match?}
  E --> V
  V -->|No| X[Roll back]
  V -->|Yes| C[Commit]
  C --> A[Reopen and compare again]
```

## Boundaries

| Source | Responsibility |
| --- | --- |
| [Commands](../Sources/WorkingHoursKit/Commands.swift) and [Tool](../Sources/WorkingHoursKit/Tool.swift) | Check CLI options, capture backups, inspect a snapshot and draft a text edit. The executable supplies the current home directory. Tests supply a disposable home. |
| [Value](../Sources/WorkingHoursKit/Value.swift) and [Plan](../Sources/WorkingHoursKit/Plan.swift) | Parse bounded JSON, compute a canonical digest, check exact keys, and decode `Update`, `Target` and `Insertion` with format-specific field permissions. |
| [Domain](../Sources/WorkingHoursKit/Domain.swift) and [Projection](../Sources/WorkingHoursKit/Projection.swift) | Model IDs, catalogs, intervals, links and counters. `Plan.project` produces the expected `State`, ordered `Mutation` values and receipt fields without SQL. |
| [Writer](../Sources/WorkingHoursKit/Writer.swift) and [Database](../Sources/WorkingHoursKit/Database.swift) | Bind values, restrict dynamic column names to `Field`, verify generated IDs and compare full snapshots including duplicate rows. |
| [Paths](../Sources/WorkingHoursKit/Paths.swift) and [Transactions](../Sources/WorkingHoursKit/Transactions.swift) | Enforce workspace, file identity, process and handle checks. Coordinate staging, exclusive transactions, readback and publication. |

## Why rehearse twice?

1. `preview` binds a plan to the backup's bytes. In a private staging directory it computes the projection, writes a copy, checks the whole result before commit and checks it again after reopening. Only then is the result published at a new path.
2. `apply` verifies the approval digest, reads the backup and preview, and independently repeats that rehearsal. It compares the **logical rows** of the supplied preview to this fresh result. A file with the right name is not evidence.
3. With the app stopped and the target identity checked, `apply` obtains `BEGIN EXCLUSIVE`. It compares the current store with the backup, recomputes the projection, checks its state and receipt against the rehearsal, then executes the bounded mutations. The live store is not replaced with the preview.
4. After the write, it checks all seven tables, backup digest, process and handle status and target identity before commit. After commit, it closes and reopens the store, verifies the expected rows and returns a receipt. A failure at this last stage cannot undo the commit.

The model and writer share domain values, so agreement is not a proof of user intent. Review the actual text, intervals and associations. All tables are materialized in memory; this favors whole-store verification over streaming or large-scale import. Plans are bounded, but a large database can still require substantial memory.
