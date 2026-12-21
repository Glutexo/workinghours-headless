import Foundation
import SQLite3

private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Count row multiplicities; tag links need not have primary keys.
func bag(_ rows: [Row]) -> [Row: Int] { rows.reduce(into: [:]) { $0[$1, default: 0] += 1 } }
struct State: Equatable {
  var tables: [String: [Row]]
  subscript(_ table: String) -> [Row] {
    get { tables[table]! }
    set { tables[table] = newValue }
  }
  static func == (a: State, b: State) -> Bool {
    a.tables.keys == b.tables.keys && a.tables.keys.allSatisfy { bag(a[$0]) == bag(b[$0]) }
  }
}

/// A short-lived SQLite connection. Never issue CREATE on an existing store.
final class DB {
  static let tables = [
    "WorkUnits", "WorkUnitTags", "Projects", "Tags", "ProjectTags", "Settings", "sqlite_sequence",
  ]
  static let schema = "c00695bd5293034cdb12c2c2378c6969e5c1da32bd4f1feeaeaa87365640458b"
  private var db: OpaquePointer?
  init(_ url: URL, writing: Bool = false) throws {
    let flags = (writing ? SQLITE_OPEN_READWRITE : SQLITE_OPEN_READONLY) | SQLITE_OPEN_NOFOLLOW
    guard sqlite3_open_v2(url.path, &db, flags, nil) == SQLITE_OK else {
      close()
      throw Failure("Cannot open database")
    }
    sqlite3_busy_timeout(db, 1000)
    try execute("PRAGMA trusted_schema=OFF")
    if !writing {
      try execute("PRAGMA query_only=ON")
      try execute("BEGIN")
    }
  }
  deinit { close() }
  func close() {
    if let db {
      sqlite3_close_v2(db)
      self.db = nil
    }
  }
  var lastID: Int64 { sqlite3_last_insert_rowid(db) }
  func transaction<T>(_ block: () throws -> T) throws -> T {
    try execute("BEGIN EXCLUSIVE")
    do {
      let result = try block()
      try execute("COMMIT")
      return result
    } catch {
      try? execute("ROLLBACK")
      throw error
    }
  }
  func backup(to dest: DB) throws {
    guard let job = sqlite3_backup_init(dest.db, "main", db, "main") else {
      throw Failure("Could not begin backup")
    }
    let result = sqlite3_backup_step(job, -1)
    let finished = sqlite3_backup_finish(job)
    try require(result == SQLITE_DONE && finished == SQLITE_OK, "Backup did not finish")
  }
  func execute(_ sql: String, _ values: [Value] = []) throws {
    _ = try query(sql, values)
  }
  func query(_ sql: String, _ values: [Value] = []) throws -> [Row] {
    var stmt: OpaquePointer?
    guard let db, sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
      throw Failure("Cannot prepare SQLite statement")
    }
    defer { sqlite3_finalize(stmt) }
    try require(sqlite3_bind_parameter_count(stmt) == values.count, "SQL parameter count")
    for (index, value) in values.enumerated() {
      let pos = Int32(index + 1)
      let rc: Int32
      switch value {
      case .int(let n): rc = sqlite3_bind_int64(stmt, pos, n)
      case .str(let s):
        rc = s.withCString { sqlite3_bind_text(stmt, pos, $0, Int32(s.utf8.count), transient) }
      case .null: rc = sqlite3_bind_null(stmt, pos)
      default: throw Failure("Unsupported SQLite binding")
      }
      try require(rc == SQLITE_OK, "SQLite bind failure")
    }
    let names = (0..<sqlite3_column_count(stmt)).map {
      String(cString: sqlite3_column_name(stmt, $0))
    }
    var result = [Row]()
    while true {
      let rc = sqlite3_step(stmt)
      if rc == SQLITE_DONE { return result }
      try require(rc == SQLITE_ROW, "SQLite operation failed (\(rc))")
      var row = Row()
      for (index, name) in names.enumerated() {
        let i = Int32(index)
        switch sqlite3_column_type(stmt, i) {
        case SQLITE_INTEGER: row[name] = .int(sqlite3_column_int64(stmt, i))
        case SQLITE_FLOAT: row[name] = .real(sqlite3_column_double(stmt, i))
        case SQLITE_NULL: row[name] = .null
        case SQLITE_TEXT:
          guard let ptr = sqlite3_column_text(stmt, i),
            let text = String(
              bytes: UnsafeBufferPointer(start: ptr, count: Int(sqlite3_column_bytes(stmt, i))),
              encoding: .utf8)
          else { throw Failure("Invalid text") }
          row[name] = .str(text)
        default: throw Failure("Unexpected SQLite type")
        }
      }
      result.append(row)
    }
  }
  func verify() throws {
    let ddl = try query("SELECT type,name,sql FROM sqlite_master ORDER BY type,name")
    let entries = ddl.map { Value.array([$0["type"]!, $0["name"]!, $0["sql"]!]) }
    try require(sha(Value.array(entries).encoded) == Self.schema, "Unsupported database schema")
    try require(
      try query("PRAGMA integrity_check") == [["integrity_check": .str("ok")]],
      "Invalid SQLite database")
  }
  func snapshot() throws -> State {
    try verify()
    var tables = [String: [Row]]()
    for table in Self.tables { tables[table] = try query("SELECT * FROM \"\(table)\"") }
    return State(tables: tables)
  }
}
