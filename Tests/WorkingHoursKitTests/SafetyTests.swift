import XCTest

@testable import WorkingHoursKit

extension CommandsTests {
  func approved() throws -> String {
    try backup()
    return try preview(draft()).text("plan_sha256")
  }
  func testMissingSelfHandle() throws {
    XCTAssertThrowsError(try ProcessGuard.validateHandles(1, "", locked: true))
    XCTAssertThrowsError(try ProcessGuard.validateHandles(0, "", locked: true))
    XCTAssertThrowsError(try ProcessGuard.validateHandles(0, "\(getpid())\n987654", locked: true))
    try ProcessGuard.validateHandles(0, "\(getpid())\n", locked: true)
  }
  func testRealFileHandles() throws {
    let handle = try FileHandle(forReadingFrom: live)
    defer { try? handle.close() }
    let result = try ProcessGuard.run("/usr/sbin/lsof", ["-n", "-t", live.path])
    try ProcessGuard.validateHandles(result.0, result.1, locked: true)
    XCTAssertThrowsError(try ProcessGuard.validateHandles(result.0, result.1, locked: false))
  }
  func testLiveSidecars() throws {
    for suffix in ["-wal", "-shm", "-journal"] {
      let url = URL(fileURLWithPath: live.path + suffix)
      try Data([1]).write(to: url)
      XCTAssertThrowsError(try backup())
      XCTAssertEqual(try Data(contentsOf: url), Data([1]))
      try fm.removeItem(at: url)
    }
  }
  func testDestinationSidecars() throws {
    try backup()
    let p = try draft()
    for suffix in ["-wal", "-shm", "-journal"] {
      let url = URL(fileURLWithPath: candidate.path + suffix)
      try fm.createSymbolicLink(at: url, withDestinationURL: home.appendingPathComponent("missing"))
      try refused(p)
      try fm.removeItem(at: url)
    }
  }
  func testHardLinkedTarget() throws {
    let sha = try approved()
    try fm.linkItem(at: live, to: home.appendingPathComponent("alias"))
    XCTAssertThrowsError(try apply(sha))
  }
  func testSymlinkedRoot() throws {
    let alt = home.appendingPathComponent("external")
    try fm.moveItem(at: root, to: alt)
    try fm.createSymbolicLink(at: root, withDestinationURL: alt)
    XCTAssertThrowsError(try backup())
  }
  func testPublicRoot() throws {
    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
    XCTAssertThrowsError(try backup())
  }
  func testOutsideWorkspace() throws {
    try backup()
    XCTAssertThrowsError(try call("inspect", live.path))
    XCTAssertThrowsError(try call("snapshot", home.appendingPathComponent("other.db").path))
  }
  func testUnknownSchema() throws {
    try sql(live, "CREATE TABLE Other (x)")
    XCTAssertThrowsError(try backup())
    XCTAssertFalse(fm.fileExists(atPath: base.path))
  }
  func testPreviewCannotOverwrite() throws {
    try backup()
    let p = try draft()
    try Data([1]).write(to: candidate)
    XCTAssertThrowsError(try preview(p))
    XCTAssertEqual(try Data(contentsOf: candidate), Data([1]))
  }
  func testForgedPreview() throws {
    let sha = try approved()
    let bytes = try Data(contentsOf: live)
    try sql(candidate, "DELETE FROM Settings")
    XCTAssertThrowsError(try apply(sha))
    XCTAssertEqual(try Data(contentsOf: live), bytes)
  }
  func testStaleLiveState() throws {
    let sha = try approved()
    try sql(live, "UPDATE Settings SET Value='changed'")
    let bytes = try Data(contentsOf: live)
    XCTAssertThrowsError(try apply(sha))
    XCTAssertEqual(try Data(contentsOf: live), bytes)
  }
  func testRevisedPlan() throws {
    let sha = try approved()
    let bytes = try Data(contentsOf: live)
    let replacement = try call("plan", base.path, "--id", "1", "--description", "Other")
    try Value.object(replacement).encoded.write(to: plan)
    XCTAssertThrowsError(try apply(sha))
    XCTAssertEqual(try Data(contentsOf: live), bytes)
  }
  func testLateJournal() throws {
    let sha = try approved()
    let bytes = try Data(contentsOf: live)
    let journal = URL(fileURLWithPath: live.path + "-journal")
    tool = Tool(home: home, check: { _, _ in try Data([1]).write(to: journal) })
    XCTAssertThrowsError(try apply(sha))
    XCTAssertEqual(try Data(contentsOf: live), bytes)
    XCTAssertEqual(try Data(contentsOf: journal), Data([1]))
  }
  func testPrecommitRollback() throws {
    let sha = try approved()
    let bytes = try Data(contentsOf: live)
    var reached = false
    tool = Tool(
      home: home,
      check: { _, locked in
        if locked {
          reached = true
          throw Failure("busy")
        }
      })
    XCTAssertThrowsError(try apply(sha))
    XCTAssertTrue(reached)
    XCTAssertEqual(try Data(contentsOf: live), bytes)
  }
  func testAuthorityIdentity() throws {
    let sha = try approved()
    let old = try tool.paths.regular(live)
    let receipt = try apply(sha)
    XCTAssertTrue(try old.sameFile(tool.paths.regular(live)))
    XCTAssertEqual(receipt["authority_written"], .bool(true))
  }
}
