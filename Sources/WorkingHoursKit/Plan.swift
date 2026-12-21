import Foundation

enum PlanFormat: Int64 {
  case general = 1
  case classification, attendance
}

enum Field: String {
  case project = "ProjectId"
  case description = "Description"
  case details = "Details"
  case end = "End"
  case duration = "Duration"
  func allowed(in format: PlanFormat) -> Bool {
    switch format {
    case .classification: return self == .project || self == .details
    case .general, .attendance: return self != .project
    }
  }
}

/// Keep original values verbatim. In particular, a paused record can have a
/// shorter stored duration than its wall-clock span.
struct Target {
  let id: CompletedUnit.ID
  let original: Row
  let links: [Row]
  init(_ op: Row) throws {
    original = try op.obj("before")
    links = try op.rows("tags_before")
    id = try CompletedUnit.ID(original.int("WorkUnitId"))
    try require(try original.int("End") > 0, "Running entry cannot be modified")
  }
}

struct Update {
  let target: Target
  let fields: [Field: Value]
  let punches: RecordID<Tag>?
  init(_ op: Row, format: PlanFormat) throws {
    let add = format == .attendance && op["add_punches_tag"] != nil
    try op.exact(
      add ? ["before", "tags_before", "set", "add_punches_tag"] : ["before", "tags_before", "set"])
    target = try Target(op)
    punches = add ? try RecordID(op.int("add_punches_tag")) : nil
    var parsed = [Field: Value]()
    for (name, value) in try op.obj("set") {
      guard let field = Field(rawValue: name), field.allowed(in: format) else {
        throw Failure("Unsupported update fields")
      }
      parsed[field] = value
    }
    try require(!parsed.isEmpty, "Empty update")
    fields = parsed
  }
}

struct Insertion {
  let key: String
  let fields: Row
  let tags: [(RecordID<Tag>, Value)]
  init(_ op: Row) throws {
    try op.exact(["key", "row", "tags"])
    key = try op.text("key")
    try require((1...100).contains(key.unicodeScalars.count), "Invalid insertion key")
    fields = try op.obj("row")
    try fields.exact(["ProjectId", "Start", "End", "Duration", "Description", "Details"])
    tags = try op.rows("tags").map { tag in
      try tag.exact(["TagId", "CustomValue"])
      return (try RecordID(tag.int("TagId")), tag["CustomValue"]!)
    }
  }
}

/// Immutable plan decoded from the same strict JSON tree that is approved.
struct Plan {
  let source: String
  let digest: String
  let updates: [Update]
  let deletes: [Target]
  let inserts: [Insertion]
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
    guard let kind = try PlanFormat(rawValue: row.int("format")) else {
      throw Failure("Unsupported plan format")
    }
    let updates = try row.rows("updates")
    let deletes = try row.rows("deletes")
    let inserts = try row.rows("inserts")
    try require(
      (1...100).contains(updates.count + deletes.count + inserts.count), "Invalid operation count")
    switch kind {
    case .general: break
    case .classification:
      try require(deletes.isEmpty && inserts.isEmpty, "Classification updates only")
    case .attendance: try require(deletes.isEmpty, "Format 3 cannot delete")
    }
    self.updates = try updates.map { try Update($0, format: kind) }
    self.deletes = try deletes.map { row in
      try row.exact(["before", "tags_before"])
      return try Target(row)
    }
    self.inserts = try inserts.map(Insertion.init)
  }
}
