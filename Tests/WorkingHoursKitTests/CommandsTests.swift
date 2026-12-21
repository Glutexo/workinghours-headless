import SQLite3
import XCTest

@testable import WorkingHoursKit

final class CommandsTests: XCTestCase {
  var home: URL!
  var live: URL {
    home.appendingPathComponent("Library/Containers/mac.partl.workinghours/Data/data.db")
  }
  var root: URL { home.appendingPathComponent(".workinghours-headless") }
  var base: URL { root.appendingPathComponent("baseline.db") }
  var candidate: URL { root.appendingPathComponent("after.db") }
  var plan: URL { root.appendingPathComponent("plan.json") }
  var tool: Tool!
  let fm = FileManager.default

  override func setUpWithError() throws {
    let physical = try XCTUnwrap(realpath(fm.temporaryDirectory.path, nil))
    defer { free(physical) }
    home = URL(fileURLWithPath: String(cString: physical)).appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: live.deletingLastPathComponent(), withIntermediateDirectories: true)
    try fm.createDirectory(
      at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    tool = Tool(home: home, check: { _, _ in })
    let ddl = try String(
      contentsOf: XCTUnwrap(Bundle.module.url(forResource: "schema", withExtension: "sql")),
      encoding: .utf8)
    try sql(
      live,
      ddl + """
        INSERT INTO Projects VALUES(1,'Sample',NULL,'',0,'','',0,0,0),(2,'Travel',NULL,'',0,'','',0,0,0);
        INSERT INTO Tags VALUES(1,'Píchačky',0,0,0,'',NULL,'',0,0),(2,'Other',0,0,0,'',NULL,'',0,0);
        INSERT INTO ProjectTags VALUES(1,1);
        INSERT INTO Settings VALUES('demo','private');
        INSERT INTO WorkUnits VALUES (1,1,100,200,'First','',100),(2,1,50,350,'Second','',300),(3,1,0,0,'Running','',500);
        INSERT INTO WorkUnitTags VALUES(1,1,NULL),(2,2,'value');
        """)
  }
  override func tearDownWithError() throws { if let home { try fm.removeItem(at: home) } }
  func sql(_ url: URL, _ statement: String) throws {
    var db: OpaquePointer?
    guard sqlite3_open(url.path, &db) == SQLITE_OK else { throw Failure("fixture open") }
    defer { sqlite3_close(db) }
    guard sqlite3_exec(db, statement, nil, nil, nil) == SQLITE_OK else {
      throw Failure(String(cString: sqlite3_errmsg(db)))
    }
  }
  @discardableResult func call(_ a: String...) throws -> Row { try tool.run(a) }
  func backup() throws { try call("snapshot", base.path) }
  func draft() throws -> Row { try call("plan", base.path, "--id", "1", "--details", "Note / čaj") }
  func preview(_ payload: Row) throws -> Row {
    try Value.object(payload).encoded.write(to: plan)
    return try call("preview", base.path, candidate.path, "--plan", plan.path)
  }
  @discardableResult func apply(_ sha: String) throws -> Row {
    try call("apply", base.path, "--preview", candidate.path, "--plan", plan.path, "--approve", sha)
  }
  func testWorkflow() throws {
    let original = try Data(contentsOf: live)
    try backup()
    let summary = try call("inspect", base.path)
    XCTAssertEqual(try summary.obj("counts")["WorkUnits"], .int(3))
    XCTAssertFalse(
      String(decoding: Value.object(summary).encoded, as: UTF8.self).contains("private"))
    let result = try preview(draft())
    XCTAssertEqual(result["authority_written"], .bool(false))
    XCTAssertEqual(try Data(contentsOf: live), original)
    let digest = try result.text("plan_sha256")
    let receipt = try apply(digest)
    XCTAssertEqual(receipt["changed_ids"], .array([.int(1)]))
    XCTAssertEqual(receipt["cloud_sync_verified"], .bool(false))
    XCTAssertEqual(try DB(live).snapshot(), try DB(candidate).snapshot())
    XCTAssertThrowsError(try apply(digest))
  }
}
