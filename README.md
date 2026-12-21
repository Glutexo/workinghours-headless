# WorkingHours Headless

`whctl` reads snapshots and edits **completed** WorkingHours timers on macOS without opening the app. It is an independent SQLite tool, not a synchronization client. There is no network code and there are no runtime dependencies beyond Python 3.11+, SQLite and the system `ps` and `lsof` utilities.

**Default to a preview.** Only `apply` writes to the app database. It requires the retained backup, the reviewed plan, a matching preview and an explicit approval digest. Neither native reload nor cloud propagation is guaranteed.

## Install

From this checkout, on the Mac that owns the database:

```sh
python3.11 -m venv .venv
. .venv/bin/activate
python -m pip install .
whctl --help
```

## First edit

Quit WorkingHours and any widgets that hold the file. Do not start them during this procedure. The tool will not quit anything for you. Use a fresh directory for each change. These commands create private local files, **not** a live edit:

```sh
umask 077
mkdir -p "$HOME/.workinghours-headless"
work=$(mktemp -d "$HOME/.workinghours-headless/edit.XXXXXXXX")
whctl snapshot "$work/before.db"
whctl inspect "$work/before.db" --last 5 --catalog
```

Choose a finished record from the output. Replace `42` with its ID. To avoid exposing private text in shell history or the process list, use `-` for either `--description` or `--details`. Enter the text on standard input and finish with Ctrl-D on an empty line, or redirect a private text file. The JSON plan includes the original row and all tag associations.

```sh
id=42
whctl plan "$work/before.db" --id "$id" --description - > "$work/edit.json"
whctl preview "$work/before.db" "$work/after.db" --plan "$work/edit.json"
whctl inspect "$work/before.db" --id "$id"
whctl inspect "$work/after.db" --id "$id"
```

Review the complete plan, the resulting records and the affected IDs. **Stop here** unless the change is intended. To commit it, replace the placeholder below with the `plan_sha256` from the reviewed preview (not the file hash). Keep `before.db` and the receipt.

```sh
whctl apply "$work/before.db" --plan "$work/edit.json" \
  --preview "$work/after.db" --approve 'REVIEWED_PLAN_SHA256' > "$work/receipt.json"
```

`apply` targets only `~/Library/Containers/mac.partl.workinghours/Data/data.db`. It rehearses again in isolation, checks for other processes and file handles, compares all seven tables under an exclusive transaction, verifies the proposed state before committing, and reopens the store afterwards. The digest identifies a plan; it is not authentication.

- [Plan formats](docs/plans.md): inserts, deletes, project changes and tags.
- [Safety and recovery](docs/safety.md): refusal conditions, privacy, troubleshooting and recovery.

## Development

```sh
python -m pip install -e . -r requirements-dev.txt
make check PYTHON=python
```

Tests create small synthetic SQLite stores in temporary directories. The schema is pinned, but no real data, plans, credentials or application installation are required. Linux CI simulates the macOS location in a temporary home; it tests real SQLite transactions, not the native app or its cloud service. The command-line interface is the supported interface; internal modules are not a stable API.
