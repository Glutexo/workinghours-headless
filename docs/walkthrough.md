# Correct a finished timer

[Overview](../README.md) · [Plan formats](plans.md) · [Safety and recovery](safety.md)

Try `make demo` first. The steps below use **your own database**. Run one step at a time and stop on the first failure. The backup contains all your data, not just the timer you select. Use a private, local, non-synced workspace. Avoid shared terminals and command tracing.

## 1. Capture the baseline

Quit WorkingHours and any widgets that hold the file. Do not start them during this procedure. The tool will not quit anything for you. Use a fresh directory for each change. These commands create private local files, **not** a live edit:

```sh
umask 077
mkdir -p "$HOME/.workinghours-headless"
work=$(mktemp -d "$HOME/.workinghours-headless/edit.XXXXXXXX")
whctl snapshot "$work/before.db"
whctl inspect "$work/before.db" --last 5 --catalog
```

## 2. Draft and preview

Choose a finished record from the output. Replace `42` with its ID. To avoid exposing private text in shell history or the process list, use `-` for either `--description` or `--details`. Enter the text on standard input and finish with Ctrl-D on an empty line, or redirect a private text file. The JSON plan includes the original row and all tag associations.

```sh
id=42
whctl plan "$work/before.db" --id "$id" --description - > "$work/edit.json"
whctl preview "$work/before.db" "$work/after.db" --plan "$work/edit.json"
whctl inspect "$work/before.db" --id "$id"
whctl inspect "$work/after.db" --id "$id"
```

## 3. Decide whether to write

Review the complete plan, the resulting records and the affected IDs. **Stop here** unless the change is intended. To commit it, replace the placeholder below with the `plan_sha256` from the reviewed preview (not the file hash). Use a fresh receipt path. Keep `before.db`, the plan, the preview and the receipt. An empty receipt does **not** prove the operation failed before commit.

> **Live write.** Run only if you intend to change the app database.

```sh
whctl apply "$work/before.db" --plan "$work/edit.json" \
  --preview "$work/after.db" --approve 'REVIEWED_PLAN_SHA256' > "$work/receipt.json"
```

`apply` targets only `~/Library/Containers/mac.partl.workinghours/Data/data.db`. It rehearses again in isolation, checks for other processes and file handles, compares all seven tables under an exclusive transaction, verifies the proposed state before committing, and reopens the store afterwards. The digest identifies a plan; it is not authentication.

## 4. Verify the result

On success, check `authority_written`, `inode_preserved` and the exact changed IDs. Take a separate snapshot and compare the record **and its tag links** to the preview:

```sh
whctl snapshot "$work/readback.db"
whctl inspect "$work/readback.db" --id "$id"
```

Compare row contents, not file hashes: a new SQLite backup can be logically identical but bytewise different. If any step after `apply` fails, follow [recovery](safety.md#if-anything-fails) before considering another write. The app and its sync service may behave differently from SQLite.
