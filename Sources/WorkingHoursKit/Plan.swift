import Foundation

struct Plan {
  let source: String
  let digest: String
  let format: Int64
  let updates: [Row]
  let deletes: [Row]
  let inserts: [Row]
  static let unit: Set<String> = [
    "WorkUnitId", "ProjectId", "Start", "End", "Duration", "Description", "Details",
  ]

  init(file: URL) throws {
    let handle = try FileHandle(forReadingFrom: file)
    defer { try? handle.close() }
    var data = Data()
    while let chunk = try handle.read(upToCount: 65536), !chunk.isEmpty {
      data.append(chunk)
      try require(data.count <= 2_000_000, "Plan too large")
    }
    let payload = try Value.parse(data)
    let row = try payload.objectValue()
    try row.exact(["format", "source_sha256", "updates", "deletes", "inserts"])
    digest = sha(payload.encoded)
    source = try row.text("source_sha256")
    format = try row.int("format")
    updates = try row.rows("updates")
    deletes = try row.rows("deletes")
    inserts = try row.rows("inserts")
    try require(
      (1...100).contains(updates.count + deletes.count + inserts.count), "Invalid operation count")
    switch format {
    case 1: break
    case 2: try require(deletes.isEmpty && inserts.isEmpty, "Classification updates only")
    case 3: try require(deletes.isEmpty, "Format 3 cannot delete")
    default: throw Failure("Unsupported plan format")
    }
  }

  /// Advance an independent model of the expected seven tables as each
  /// bounded statement executes. Caller compares it under the same lock.
  func execute(on db: DB, before: State) throws -> (State, Row) {
    var state = before
    var seen = Set<Int64>()
    var changed = [Value]()
    var deleted = [Value]()
    var keys = Row()
    var added = [Value]()
    var spans = [(Int64, Int64, Int64)]()
    let projects = try Set(before["Projects"].map { try $0.int("ProjectId") })
    let tags = try Set(before["Tags"].map { try $0.int("TagId") })
    func valid(_ row: Row) throws {
      try row.exact(Self.unit)
      let start = try row.int("Start")
      let end = try row.int("End")
      let project = try row.int("ProjectId")
      try require(
        try row.int("WorkUnitId") > 0 && projects.contains(project), "Invalid unit/project ID")
      try require(
        start > 0 && end > start && row["Duration"] == .int(end - start),
        "Invalid completed interval")
      for k in ["Description", "Details"] {
        try require(try row.text(k).unicodeScalars.count <= 65536, "Text too long")
      }
    }
    func match(_ op: Row) throws -> (Int64, Int, Row) {
      let original = try op.obj("before")
      let id = try original.int("WorkUnitId")
      try require(seen.insert(id).inserted, "Duplicate target")
      guard let index = state["WorkUnits"].firstIndex(of: original) else {
        throw Failure("Original row mismatch")
      }
      try require(try original.int("End") > 0, "Running entry cannot be modified")
      let links = before["WorkUnitTags"].filter { $0["WorkUnitId"] == .int(id) }
      try require(try bag(op.rows("tags_before")) == bag(links), "Original tags mismatch")
      return (id, index, original)
    }
    func link(_ id: Int64, _ tag: Int64, _ custom: Value) throws {
      try require(tags.contains(tag), "Unknown tag")
      if custom != .null {
        guard case .str(let text) = custom, text.unicodeScalars.count <= 65536 else {
          throw Failure("Invalid custom value")
        }
      }
      try require(
        !state["WorkUnitTags"].contains {
          $0["WorkUnitId"] == .int(id) && $0["TagId"] == .int(tag)
        }, "Duplicate tag")
      try db.execute(
        "INSERT INTO WorkUnitTags (WorkUnitId, TagId, CustomValue) VALUES (?,?,?)",
        [.int(id), .int(tag), custom])
      state["WorkUnitTags"].append([
        "WorkUnitId": .int(id), "TagId": .int(tag), "CustomValue": custom,
      ])
    }
    for op in updates {
      let add = format == 3 && op["add_punches_tag"] != nil
      try op.exact(
        add
          ? ["before", "tags_before", "set", "add_punches_tag"] : ["before", "tags_before", "set"])
      let (id, index, old) = try match(op)
      let fields = try op.obj("set")
      let allowed: Set<String> =
        format == 2 ? ["ProjectId", "Details"] : ["End", "Duration", "Details", "Description"]
      try require(
        !fields.isEmpty && Set(fields.keys).isSubset(of: allowed), "Unsupported update fields")
      let row = old.merging(fields) { _, new in new }
      try valid(row)
      let oldEnd = try old.int("End")
      let end = try row.int("End")
      if end > oldEnd { spans.append((id, oldEnd, end)) }
      let columns = fields.keys.sorted()
      let setters = columns.map { "\"\($0)\"=?" }.joined(separator: ",")
      try db.execute(
        "UPDATE WorkUnits SET \(setters) WHERE WorkUnitId=?",
        columns.map { fields[$0]! } + [.int(id)])
      state["WorkUnits"][index] = row
      changed.append(.int(id))
      if add {
        let tid = try op.int("add_punches_tag")
        let matches = before["Tags"].filter { $0["Value"] == .str("Píchačky") }
        try require(
          matches.count == 1 && matches[0]["TagId"] == .int(tid), "Expected unique Píchačky ID")
        try link(id, tid, .null)
      }
    }
    for op in deletes {
      try op.exact(["before", "tags_before"])
      let (id, index, _) = try match(op)
      try db.execute("DELETE FROM WorkUnitTags WHERE WorkUnitId=?", [.int(id)])
      try db.execute("DELETE FROM WorkUnits WHERE WorkUnitId=?", [.int(id)])
      state["WorkUnitTags"].removeAll { $0["WorkUnitId"] == .int(id) }
      state["WorkUnits"].remove(at: index)
      deleted.append(.int(id))
    }
    let columns = ["ProjectId", "Start", "End", "Duration", "Description", "Details"]
    for op in inserts {
      try op.exact(["key", "row", "tags"])
      let key = try op.text("key")
      try require(
        (1...100).contains(key.unicodeScalars.count) && keys[key] == nil,
        "Invalid or duplicate insertion key")
      var row = try op.obj("row")
      try row.exact(Set(columns))
      row["WorkUnitId"] = .int(1)
      try valid(row)
      try db.execute(
        "INSERT INTO WorkUnits (ProjectId,Start,End,Duration,Description,Details) VALUES (?,?,?,?,?,?)",
        columns.map { row[$0]! })
      let id = db.lastID
      try require(
        !state["WorkUnitTags"].contains { $0["WorkUnitId"] == .int(id) },
        "Would inherit orphan tag links")
      row["WorkUnitId"] = .int(id)
      state["WorkUnits"].append(row)
      keys[key] = .int(id)
      added.append(.int(id))
      spans.append((id, try row.int("Start"), try row.int("End")))
      for tag in try op.rows("tags") {
        try tag.exact(["TagId", "CustomValue"])
        try link(id, tag.int("TagId"), tag["CustomValue"]!)
      }
      state["sqlite_sequence"].removeAll { $0["name"] == .str("WorkUnits") }
      state["sqlite_sequence"].append(["name": .str("WorkUnits"), "seq": .int(id)])
    }
    // Evaluate new coverage after splits/deletions, not against obsolete bounds.
    for (id, start, end) in spans {
      for other in state["WorkUnits"] where other["WorkUnitId"] != .int(id) {
        let a = try other.int("Start")
        let b = try other.int("End")
        try require(a >= end || (b > 0 && b <= start), "New interval overlaps another timer")
      }
    }
    return (
      state,
      [
        "changed_ids": .array(changed), "deleted_ids": .array(deleted), "added_ids": .array(added),
        "inserted_keys": .object(keys), "plan_sha256": .str(digest), "source_sha256": .str(source),
        "all_other_rows_preserved": .bool(true), "native_app_acceptance_verified": .bool(false),
        "cloud_sync_verified": .bool(false),
      ]
    )
  }
}
