# Command reference

[Overview](../README.md) · [First correction](walkthrough.md) · [Plan contract](plans.md)

```text
whctl snapshot OUTPUT.db
whctl inspect SOURCE.db [--id ID | --last N] [--catalog]
whctl plan SOURCE.db --id ID [--description TEXT] [--details TEXT]
whctl preview SOURCE.db OUTPUT.db --plan FILE
whctl apply SOURCE.db --plan FILE --preview OUTPUT.db --approve PLAN_SHA256
```

`whctl --help` prints human-readable usage. Successful commands print one JSON object on stdout and exit 0. Handled errors print JSON with `error` on stderr and exit 2. `apply` errors include a `warning`: verify the target before retrying. Do not treat an empty or truncated output file as a receipt.

Use a new private directory under `~/.workinghours-headless` for each operation. `snapshot` can create that root but not missing intermediate directories. Database paths must end in `.db` and stay inside the workspace. Output files must not exist. Keep the plan and all redirected output there as well (`umask 077`). The plan is a separate input file, not a database path. Never post raw output in a public issue.

### `snapshot`

Reads only `~/Library/Containers/mac.partl.workinghours/Data/data.db`, with WorkingHours and widgets stopped. Returns `backup`, `source_sha256` and `authority_written: false`. Retain the backup unchanged.

### `inspect`

Always returns `counts` and `source_sha256`. The summary omits settings values.

- `--id ID` adds `before` and `tags_before` for one positive timer ID. A missing ID is an error.
- `--last N` adds `records` ordered by descending start and then descending ID. Accepts 1–1000, including running timers. Use `--id` for each timer's links.
- `--catalog` adds `projects` and `tags` in ID order, alone or with either selector.

### `plan`

Drafts a format-1 edit to a finished timer. Specify one or both fields; at least one must change. `-` reads one field from standard input as UTF-8 and strips one trailing line feed. Use it for sensitive text instead of passing text on the command line. The result is a **plan**, not a receipt. Redirect it to a new private file. Review it before use.

### `preview` and `apply`

Both return `changed_ids`, `deleted_ids`, `added_ids`, `inserted_keys`, `all_other_rows_preserved`, `plan_sha256` and `source_sha256`. The IDs describe the operations; inspect the rows to verify exact values. `native_app_acceptance_verified` and `cloud_sync_verified` are always false.

- `preview` adds `output`, `output_sha256` and `authority_written: false`. It does not open the app database.
- `apply` requires a distinct preview and an explicit digest. It adds `target`, `backup`, `target_sha256`, `target_written`, `authority_written` and `inode_preserved`. It cannot target an arbitrary database.

| Digest | Identifies |
| --- | --- |
| `source_sha256` | Exact bytes of the inspected file or input snapshot |
| `plan_sha256` | Canonical parsed plan, **not** the JSON file's raw bytes; used for `--approve` |
| `output_sha256` | Published preview file bytes |
| `target_sha256` | Live file bytes after commit and readback |

Approval identifies the plan, not the person. Do not pipe a digest directly from a preview into `apply` without review.
