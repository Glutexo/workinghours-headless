import Foundation

struct Tool {
  let paths: Paths
  let check: (URL, Bool) throws -> Void
  let input: () throws -> String
  init(
    home: URL, check: @escaping (URL, Bool) throws -> Void = ProcessGuard.stopped,
    input: @escaping () throws -> String = Tool.standardInput
  ) {
    self.paths = Paths(home: home)
    self.check = check
    self.input = input
  }
  static func standardInput() throws -> String {
    var data = Data()
    while let chunk = try FileHandle.standardInput.read(upToCount: 8192), !chunk.isEmpty {
      data.append(chunk)
      try require(data.count <= 262145, "Input too long")
    }
    if data.last == 10 { data.removeLast() }
    guard let text = String(data: data, encoding: .utf8) else { throw Failure("Expected UTF-8") }
    return text
  }
  func backup(_ dest: URL) throws -> Row {
    try paths.workspace(dest, new: true, create: true)
    let live = paths.live
    let initial = try paths.regular(live)
    try check(live, false)
    return try paths.stage(for: dest) { tmp in
      try paths.regular(live)
      let source = try DB(live)
      defer { source.close() }
      let state = try source.snapshot()
      let out = try DB(tmp, writing: true)
      defer { out.close() }
      try source.backup(to: out)
      out.close()
      source.close()
      try require(try paths.read(tmp) == state, "Backup verification failed")
      try check(live, false)
      try require(try paths.regular(live) == initial, "Source changed during backup")
      try paths.publish(tmp, to: dest)
      return [
        "backup": .str(dest.path), "source_sha256": .str(sha(try Data(contentsOf: dest))),
        "authority_written": .bool(false),
      ]
    }
  }
  func inspect(_ file: URL, id: Int64?, last: Int64?, catalog: Bool) throws -> Row {
    try paths.workspace(file)
    let initial = try paths.regular(file)
    let db = try DB(file)
    defer { db.close() }
    let state = try db.snapshot()
    var result: Row = [
      "source_sha256": .str(sha(try Data(contentsOf: file))),
      "counts": .object(state.tables.mapValues { .int(Int64($0.count)) }),
    ]
    if let id {
      guard let row = state["WorkUnits"].first(where: { $0["WorkUnitId"] == .int(id) }) else {
        throw Failure("No such record")
      }
      result["before"] = .object(row)
      result["tags_before"] = .rows(
        try db.query("SELECT * FROM WorkUnitTags WHERE WorkUnitId=? ORDER BY TagId", [.int(id)]))
    }
    if let last {
      try require((1...1000).contains(last), "Request 1–1000 records")
      result["records"] = .rows(
        try db.query(
          "SELECT * FROM WorkUnits ORDER BY Start DESC, WorkUnitId DESC LIMIT ?", [.int(last)]))
    }
    if catalog {
      result["projects"] = .rows(
        try db.query("SELECT ProjectId,Name FROM Projects ORDER BY ProjectId"))
      result["tags"] = .rows(try db.query("SELECT TagId,Value FROM Tags ORDER BY TagId"))
    }
    try require(try paths.regular(file) == initial, "Snapshot changed during read")
    return result
  }
}
