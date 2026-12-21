# JSON plan contract

Use `whctl inspect SNAPSHOT --catalog` for IDs, `--last N` for recent timers and `--id ID` for `before` and `tags_before`. Overview mode shows counts, not setting values. The `plan` command drafts description/details changes. Other operations use hand-reviewed JSON of the same shape.

All top-level fields are required. `source_sha256` is the snapshot byte digest from `snapshot` or `inspect`. There must be 1–100 operations in total. Plans are UTF-8, at most 2,000,000 bytes. Duplicate object keys and unknown fields are rejected. Never reuse IDs or a digest from another store.

Example of a **synthetic** format-1 insertion (replace the digest, project ID, timestamps and tags). Times are stored as integer ticks of 100 ns from 0001-01-01. Use the same wall-clock convention as the surrounding records; the tool does not infer a time zone. Do not convert through floating point or a JavaScript number.

```json
{
  "format": 1,
  "source_sha256": "REPLACE_WITH_SNAPSHOT_SHA256",
  "updates": [],
  "deletes": [],
  "inserts": [{
    "key": "sample",
    "row": {
      "ProjectId": 1,
      "Start": 630822816000000000,
      "End": 630822834000000000,
      "Duration": 18000000000,
      "Description": "Design review",
      "Details": "Retrospective estimate, not measured"
    },
    "tags": [{"TagId": 2, "CustomValue": null}]
  }]
}
```

| Format | Allowed changes |
| --- | --- |
| 1 | Update `Description`, `Details`, `End` and/or `Duration`; insert or delete completed records. |
| 2 | Update only `ProjectId` and/or `Details`. No inserts or deletes. |
| 3 | Format-1 updates and inserts, no deletes. An update may additionally specify `add_punches_tag` with the integer ID of the unique existing `Píchačky` tag. No general retagging. |

- Update objects require `before` (all seven fields, including `WorkUnitId`), `tags_before` (all links including `WorkUnitId`, `TagId`, `CustomValue`) and a nonempty `set` object with the changed fields. A delete has only `before` and `tags_before`. Copy both guards verbatim from inspection. Guard rows are compared against the database, not just against their IDs.
- Insert objects require a distinct `key`, a full `row` without `WorkUnitId`, and an explicit `tags` array, possibly empty. SQLite assigns the ID; `inserted_keys` in the receipt maps keys to new IDs. IDs must refer to existing projects and tags.
- Inserted and resulting edited intervals must have positive `Start`, `End > Start` and `Duration == End - Start`. Do not normalize paused timers to make them pass. Running timers cannot be edited or deleted. New spans and extensions into occupied time are rejected. Split an interval by shortening and inserting in one plan.
- `preview` prints IDs and a SHA-256 digest of the parsed plan serialized as sorted, compact, non-ASCII-escaped UTF-8 JSON. Review the actual JSON and inspect result rows. A change to plan content requires another preview and approval.
