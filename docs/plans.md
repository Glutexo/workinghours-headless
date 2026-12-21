# JSON plan contract

[Overview](../README.md) · [Command reference](cli.md) · [Data model](model.md)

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

## Editing a specific record

Here is the `updates` element for the synthetic timer in `make demo`. In a real plan use the snapshot's digest, `format: 1`, empty `inserts` and `deletes`, and put this kind of object **inside** the `updates` array. Use `whctl plan` to generate it rather than transcribing a live row.

```json
{
  "before": {
    "WorkUnitId": 42, "ProjectId": 1,
    "Start": 630822816000000000, "End": 630822834000000000,
    "Duration": 18000000000, "Description": "Draft", "Details": ""
  },
  "tags_before": [{"WorkUnitId": 42, "TagId": 2, "CustomValue": null}],
  "set": {"Description": "Design review"}
}
```

For a deletion, omit `set` and place that guarded object in `deletes` instead. For a project change, use format 2 and a `set` such as `{"ProjectId": 3}` only after confirming that project exists. Format 3 is a narrow compatibility rule: `Píchačky` is a literal tag label, not a built-in ID or an instruction to create a tag. Do not infer this tag for other stores.

## Validation and ordering

Updates run first, then deletes, then inserts, preserving order within each array. No two operations can target the same existing ID. An insertion key has 1–100 Unicode scalars. Descriptions, details and non-null tag custom values are limited to 65,536 scalars each. An inserted link needs a known tag and a string or `null` custom value. Duplicating the same tag on a timer is not supported.

Numbers must be signed 64-bit integer literals, never decimals or exponents. Object keys sort by UTF-8 bytes for the approval digest. Arrays retain order; string values retain their UTF-8 spelling. Formatting whitespace around JSON values is not significant. Always use the digest from the reviewed preview.
