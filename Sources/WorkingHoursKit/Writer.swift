extension DB {
  /// Called inside an exclusive transaction. The model predicts IDs but
  /// SQLite must allocate them itself; disagreement aborts the transaction.
  func perform(_ projection: Projection) throws {
    for mutation in projection.mutations {
      switch mutation {
      case .update(let id, let fields):
        let changes = fields.sorted { $0.key.rawValue < $1.key.rawValue }
        let setters = changes.map { "\"\($0.key.rawValue)\"=?" }.joined(separator: ",")
        try execute(
          "UPDATE WorkUnits SET \(setters) WHERE WorkUnitId=?", changes.map(\.value) + [id.value])
      case .delete(let id):
        try execute("DELETE FROM WorkUnitTags WHERE WorkUnitId=?", [id.value])
        try execute("DELETE FROM WorkUnits WHERE WorkUnitId=?", [id.value])
      case .insert(let unit):
        try execute(
          "INSERT INTO WorkUnits (ProjectId,Start,End,Duration,Description,Details) VALUES (?,?,?,?,?,?)",
          [
            unit.project.value, .int(unit.span.start), .int(unit.span.end),
            .int(unit.span.duration), .str(unit.description), .str(unit.details),
          ])
        try require(lastID == unit.id.raw, "Unexpected SQLite timer ID")
      case .link(let link):
        try execute(
          "INSERT INTO WorkUnitTags (WorkUnitId, TagId, CustomValue) VALUES (?,?,?)",
          [link.unit.value, link.tag.value, link.custom.map(Value.str) ?? .null])
      }
    }
  }
}
