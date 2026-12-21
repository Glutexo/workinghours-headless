/// Only these mutations can cross from the model into the SQLite adapter.
enum Mutation {
  case update(CompletedUnit.ID, [Field: Value])
  case delete(CompletedUnit.ID)
  case insert(CompletedUnit)
  case link(TagLink)
}

struct Projection {
  let expected: State
  let mutations: [Mutation]
  let receipt: Row
}

extension Plan {
  /// Calculate all changes without opening a file or executing SQL.
  func project(_ before: State) throws -> Projection {
    let catalog = try Catalog(before)
    var state = before
    var seen = Set<CompletedUnit.ID>()
    var mutations = [Mutation]()
    var spans = [(CompletedUnit.ID, Span)]()
    var keys = Row()
    var added = [Value]()

    func match(_ target: Target) throws -> Int {
      try require(seen.insert(target.id).inserted, "Duplicate target")
      guard let index = state["WorkUnits"].firstIndex(of: target.original) else {
        throw Failure("Original row mismatch")
      }
      let links = before["WorkUnitTags"].filter { $0["WorkUnitId"] == target.id.value }
      try require(bag(target.links) == bag(links), "Original tags mismatch")
      return index
    }
    func validate(_ row: Row) throws -> CompletedUnit {
      let unit = try CompletedUnit(row)
      try require(catalog.projects.contains { $0.id == unit.project }, "Unknown project")
      return unit
    }
    func link(_ edge: TagLink) throws {
      try require(catalog.tags.contains { $0.id == edge.tag }, "Unknown tag")
      try require(
        !state["WorkUnitTags"].contains {
          $0["WorkUnitId"] == edge.unit.value && $0["TagId"] == edge.tag.value
        }, "Duplicate tag")
      state["WorkUnitTags"].append(edge.row)
      mutations.append(.link(edge))
    }
    for op in updates {
      let index = try match(op.target)
      var row = op.target.original
      for (field, value) in op.fields { row[field.rawValue] = value }
      let unit = try validate(row)
      let oldEnd = try op.target.original.int("End")
      if unit.span.end > oldEnd {
        spans.append((unit.id, try Span(start: oldEnd, end: unit.span.end)))
      }
      state["WorkUnits"][index] = unit.row
      mutations.append(.update(unit.id, op.fields))
      if let tag = op.punches {
        try catalog.punches(tag)
        try link(TagLink(unit: unit.id, tag: tag, custom: .null))
      }
    }
    for target in deletes {
      let index = try match(target)
      state["WorkUnitTags"].removeAll { $0["WorkUnitId"] == target.id.value }
      state["WorkUnits"].remove(at: index)
      mutations.append(.delete(target.id))
    }
    if !inserts.isEmpty {
      var sequence = try UnitSequence(before)
      for op in inserts {
        try require(keys[op.key] == nil, "Duplicate insertion key")
        let id = try sequence.next()
        try require(
          !state["WorkUnitTags"].contains { $0["WorkUnitId"] == id.value },
          "Would inherit orphan tag links")
        var row = op.fields
        row["WorkUnitId"] = id.value
        let unit = try validate(row)
        state["WorkUnits"].append(unit.row)
        mutations.append(.insert(unit))
        keys[op.key] = id.value
        added.append(id.value)
        spans.append((id, unit.span))
        for (tag, custom) in op.tags { try link(TagLink(unit: id, tag: tag, custom: custom)) }
        state["sqlite_sequence"].removeAll { $0["name"] == .str("WorkUnits") }
        state["sqlite_sequence"].append(["name": .str("WorkUnits"), "seq": id.value])
      }
    }
    // Check only new coverage against the final timeline, so splits are legal.
    for (id, span) in spans {
      for other in state["WorkUnits"] where other["WorkUnitId"] != id.value {
        try require(try !span.intersects(other), "New interval overlaps another timer")
      }
    }
    return Projection(
      expected: state, mutations: mutations,
      receipt: [
        "changed_ids": .array(updates.map { $0.target.id.value }),
        "deleted_ids": .array(deletes.map { $0.id.value }),
        "added_ids": .array(added), "inserted_keys": .object(keys), "plan_sha256": .str(digest),
        "source_sha256": .str(source),
        "all_other_rows_preserved": .bool(true), "native_app_acceptance_verified": .bool(false),
        "cloud_sync_verified": .bool(false),
      ])
  }
}
