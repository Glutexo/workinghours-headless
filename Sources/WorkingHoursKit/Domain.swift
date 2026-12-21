/// IDs from different tables are not interchangeable, even when the integers coincide.
struct RecordID<Entity>: Hashable {
  let raw: Int64
  init(_ value: Int64) { raw = value }
  var value: Value { .int(raw) }
}

struct Project {
  let id: RecordID<Project>
  let name: String
  init(_ row: Row) throws {
    id = try RecordID(row.int("ProjectId"))
    name = try row.text("Name")
  }
  var summary: Row { ["ProjectId": id.value, "Name": .str(name)] }
}

struct Tag {
  let id: RecordID<Tag>
  let label: String
  init(_ row: Row) throws {
    id = try RecordID(row.int("TagId"))
    label = try row.text("Value")
  }
  var summary: Row { ["TagId": id.value, "Value": .str(label)] }
}

/// The two read-only catalogs projected from a single verified snapshot.
struct Catalog {
  let projects: [Project]
  let tags: [Tag]
  init(_ state: State) throws {
    projects = try state["Projects"].map(Project.init).sorted { $0.id.raw < $1.id.raw }
    tags = try state["Tags"].map(Tag.init).sorted { $0.id.raw < $1.id.raw }
  }
  func punches(_ id: RecordID<Tag>) throws {
    let matches = tags.filter { Value.str($0.label) == .str("Píchačky") }
    try require(matches.count == 1 && matches.first?.id == id, "Expected unique Píchačky ID")
  }
}

/// Half-open interval in integer ticks. The upper endpoint is not occupied.
struct Span {
  let start: Int64
  let end: Int64
  init(start: Int64, end: Int64) throws {
    try require(start > 0 && end > start, "Invalid completed interval")
    self.start = start
    self.end = end
  }
  var duration: Int64 { end - start }
  func intersects(_ other: Row) throws -> Bool {
    let a = try other.int("Start")
    let b = try other.int("End")
    return a < end && (b <= 0 || b > start)
  }
}

/// A supported *result*, not a constraint on all historical or paused records.
struct CompletedUnit {
  typealias ID = RecordID<CompletedUnit>
  let id: ID
  let project: RecordID<Project>
  let span: Span
  let description: String
  let details: String
  init(_ row: Row) throws {
    try row.exact(["WorkUnitId", "ProjectId", "Start", "End", "Duration", "Description", "Details"])
    id = try ID(row.int("WorkUnitId"))
    try require(id.raw > 0, "Invalid unit ID")
    project = try RecordID(row.int("ProjectId"))
    span = try Span(start: row.int("Start"), end: row.int("End"))
    try require(row["Duration"] == .int(span.duration), "Unsupported timer span")
    description = try row.text("Description")
    details = try row.text("Details")
    try require(
      description.unicodeScalars.count <= 65536 && details.unicodeScalars.count <= 65536,
      "Text too long")
  }
  var row: Row {
    [
      "WorkUnitId": id.value, "ProjectId": project.value, "Start": .int(span.start),
      "End": .int(span.end), "Duration": .int(span.duration), "Description": .str(description),
      "Details": .str(details),
    ]
  }
}

struct TagLink {
  let unit: CompletedUnit.ID
  let tag: RecordID<Tag>
  let custom: String?
  init(unit: CompletedUnit.ID, tag: RecordID<Tag>, custom: Value) throws {
    self.unit = unit
    self.tag = tag
    switch custom {
    case .str(let text) where text.unicodeScalars.count <= 65536: self.custom = text
    case .null: self.custom = nil
    default: throw Failure("Invalid custom value")
    }
  }
  var row: Row {
    ["WorkUnitId": unit.value, "TagId": tag.value, "CustomValue": custom.map(Value.str) ?? .null]
  }
}

/// Predict the original high-water mark, before deleting any timers. Never reuse an ID.
struct UnitSequence {
  private var last: Int64
  init(_ before: State) throws {
    let counters = before["sqlite_sequence"].filter { $0["name"] == .str("WorkUnits") }
    let maximum = try before["WorkUnits"].map { try $0.int("WorkUnitId") }.max()
    try require(
      counters.count == 1 || (counters.isEmpty && maximum == nil),
      "Missing or ambiguous WorkUnits sequence")
    last = try counters.first?.int("seq") ?? 0
    try require(last >= 0 && last >= (maximum ?? 0), "Regressed WorkUnits sequence")
  }
  mutating func next() throws -> CompletedUnit.ID {
    try require(last < Int64.max, "WorkUnits sequence exhausted")
    last += 1
    return CompletedUnit.ID(last)
  }
}
