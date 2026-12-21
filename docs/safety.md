# Safety model

Use only with your own trusted, local WorkingHours store. This is not a general-purpose SQLite editor. The schema fingerprint covers the complete ordered `sqlite_master` definition. Unknown layouts stop the operation. Do not change the pinned digest just to bypass a rejection.

The workspace is `~/.workinghours-headless` (owner-only permissions, no symlinks). Use a private, non-synced home with no other writers. Snapshots and previews must be new `.db` paths. Keep the originals and avoid exposing plans, `inspect` output, receipts or databases in logs, tickets and Git. The tool assumes a trusted local user and filesystem; it cannot protect against malicious concurrent path swaps or unobservable processes.

1. `snapshot` opens the stopped application's store read-only, uses the SQLite backup API, checks schema and integrity and compares every table. It refuses SQLite sidecars (`-wal`, `-shm`, `-journal`), even dangling links. Never delete these to force a pass.
2. `preview` checks the baseline digest, applies the change to a private temporary copy and compares all rows including settings, unrelated timers, tag relations and sequence counters. It publishes the verified copy without overwriting an existing file.
3. `apply` never swaps the database file. It refuses a stale baseline, rejects a preview inconsistent with a fresh rehearsal, and checks processes and handles before writing and before commit. Failures before commit roll back. After commit, readback checks integrity, file identity and all tables. No editing of sync preferences or forced sync takes place.

## If anything fails

A failure **does not imply rollback**: the process may have failed during readback. Keep the app closed. Preserve the plan, original backup, preview, output and any SQLite sidecars. Do not rerun an edit blindly. Once no handles or sidecars remain, take a fresh snapshot with a new filename; compare affected records, tag links and counts with the baseline and preview. If the result already matches, do not apply again. If the baseline diverged, investigate and start over from fresh data. For an unintended committed edit, review a compensating plan against the new snapshot; if the database is damaged, use a verified backup and a supported recovery method. Do not overwrite an open database.

If `ps` or `lsof` fails, the check is inconclusive, not permission to proceed. Resolve any macOS privacy prompt specifically for the application data directory. Do not disable journaling or broaden access to the whole disk. Local verification does not establish that the app will reload changes or that another device will accept them.
