import XCTest

@testable import WorkingHoursKit

extension CommandsTests {
  func testReadAndDraft() throws {
    try backup()
    let result = try call("inspect", base.path, "--last", "2", "--catalog")
    XCTAssertEqual(try result.rows("records").map { try $0.int("WorkUnitId") }, [3, 2])
    XCTAssertEqual(try result.rows("tags").first?["Value"], .str("Píchačky"))
    XCTAssertEqual(try result.rows("projects").count, 2)
    let plan = try draft()
    XCTAssertEqual(try plan.rows("updates")[0].obj("set")["Details"], .str("Note / čaj"))
  }
  func testRunning() throws {
    try backup()
    XCTAssertThrowsError(try call("plan", base.path, "--id", "3", "--description", "Test"))
  }
  func testNoOp() throws {
    try backup()
    XCTAssertThrowsError(try call("plan", base.path, "--id", "1", "--description", "First"))
  }
  func testReadPrivateText() throws {
    try backup()
    tool = Tool(home: home, input: { "Čaj\n☕️" })
    let op = try call("plan", base.path, "--id", "1", "--description", "-").rows("updates")[0]
    XCTAssertEqual(try op.obj("set")["Description"], .str("Čaj\n☕️"))
    XCTAssertThrowsError(
      try call("plan", base.path, "--id", "1", "--description", "-", "--details", "-"))
  }
  func testExistingBackup() throws {
    try backup()
    XCTAssertThrowsError(try backup())
  }
  func testCatalogFlagScope() throws {
    XCTAssertThrowsError(try call("snapshot", base.path, "--catalog"))
  }
  func testBadOptions() throws {
    try backup()
    for args in [
      ["--id", "1", "--last", "1"], ["--last", "0"], ["--last", "1001"],
      ["--id", "2", "--id", "3"], ["--id", "999"], ["--unknown", "yes"],
    ] { XCTAssertThrowsError(try tool.run(["inspect", base.path] + args)) }
  }
}
