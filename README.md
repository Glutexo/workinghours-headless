# WorkingHours Headless

[![macOS checks](https://github.com/Glutexo/workinghours-headless/actions/workflows/checks.yml/badge.svg?branch=main)](https://github.com/Glutexo/workinghours-headless/actions/workflows/checks.yml)

Inspect time entries and preview corrections to **finished** WorkingHours timers on macOS, without opening the app. `whctl` is a native Swift command-line tool. It uses system SQLite and CryptoKit, with no external packages or network service.

**Start with a copy.** Only `apply` writes to the app database. It requires a retained backup, a reviewed plan, a matching preview and explicit approval. This independent project supports [one database layout](docs/model.md). It cannot verify that WorkingHours will reload a change or sync it to another device.

## Try it without WorkingHours

On macOS 13 or later, use a Swift 6 toolchain and the macOS SDK:

```sh
git clone https://github.com/Glutexo/workinghours-headless.git
cd workinghours-headless
make demo
```

The [demo](Examples/preview.sh) builds `whctl`, creates a synthetic half-hour timer and renames it **in a preview only**. It checks the source file byte for byte, verifies the duration and tag, then removes its temporary files. No app installation or real time records are needed.

```text
Verified: Draft → Design review. Source unchanged; duration and tag preserved.
```

To use the executable in your current shell:

```sh
swift build -c release
export PATH="$(swift build -c release --show-bin-path):$PATH"
whctl --help
```

## How a correction works

```mermaid
flowchart LR
    A[(Stopped app store)] -->|snapshot| B[Private backup]
    B -->|inspect| C[Timer and tags]
    C -->|plan| D[JSON change]
    B --> E[Preview on a copy]
    D --> E
    E --> F{Review}
    F -->|Stop here| G[No live change]
    F -->|Approve exact plan| H[Rehearse and apply]
    H -->|Reopen and verify| A
```

| Command | What it does | App database |
| --- | --- | --- |
| `snapshot` | Make and verify a private backup | Read only; app must be stopped |
| `inspect` | Show counts, recent records, tag links or catalogs | Not opened |
| `plan` | Draft a description or notes change as JSON | Not opened |
| `preview` | Rehearse a plan and publish a new database file | Not opened |
| `apply` | Recheck the plan, commit under an exclusive lock and verify | Writes; app must be stopped |

For your own data, follow the [step-by-step correction](docs/walkthrough.md). For inserts, splits, deletions or project changes, see the [plan contract](docs/plans.md). Running timers cannot be edited. If a write reports an error, **read back before retrying**: the commit may have succeeded. See [safety and recovery](docs/safety.md).

## Behind the commands

- [Data model](docs/model.md) — table relationships, ticks, intervals and generated IDs.
- [Architecture](docs/architecture.md) — how a pure Swift model predicts the result before SQLite writes anything.
- [Command reference](docs/cli.md) — arguments, JSON output, digests and exit status.
- [Contributing](CONTRIBUTING.md) — build, test and report a problem using synthetic data only.

The CLI is the supported interface. `WorkingHoursKit` is an internal SwiftPM target, not a stable library API. This project is not affiliated with WorkingHours.

## License

[MIT](LICENSE) © 2026 Glutexo.
