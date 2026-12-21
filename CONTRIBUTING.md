# Contributing

Start with `make demo` on macOS. It exercises the real release executable without reading the app database. See the [architecture](docs/architecture.md) and [model](docs/model.md) before changing a plan format or compatibility rule.

## Local checks

```sh
swift test --filter CommandsTests.testWorkflow
make check
swift test -c release
```

`make check` runs strict Swift formatting checks, the debug tests, the release build and the synthetic demo. To format changes, run `swift format --in-place --recursive Package.swift Sources Tests`. GitHub Actions runs both test configurations and the release demo on macOS.

Tests create disposable homes using [synthetic DDL](Tests/WorkingHoursKitTests/schema.sql). Do not use a copy of a real database as a fixture. For a new operation, first add a test for a rejected input and a successful change. Check the exact projected delta, the SQLite result, rollback and stale replay. Preserve unrelated rows, duplicate links, counters and running timers. Do not weaken a guard to accommodate a different schema.

## Reporting a problem

Give the macOS and Swift versions, the command name and a minimal synthetic example. For a compatibility refusal, describe the schema difference without pasting data. For a possible live-write failure, follow [recovery](docs/safety.md#if-anything-fails) first. Do not repeat a live write to reproduce a bug.

**Keep private data out of issues, pull requests and CI logs.** Never upload a database, plan, receipt, real timer text, account path, screenshot of your history or sync settings. A plan includes old values and tag links even when changing just one word.
