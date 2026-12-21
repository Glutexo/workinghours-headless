import XCTest

@testable import WorkingHoursKit

extension CommandsTests {
  func testPreviewDoesNotCallAppGuards() throws {
    try backup()
    tool = Tool(home: home, check: { _, _ in throw Failure("Unexpected process probe") })
    let receipt = try preview(draft())
    XCTAssertEqual(receipt["authority_written"], .bool(false))
  }
  func testProbeDeadline() throws {
    let start = Date()
    XCTAssertThrowsError(try ProcessGuard.run("/bin/sleep", ["5"], timeout: 0.1))
    XCTAssertLessThan(Date().timeIntervalSince(start), 4.5)
  }
  func testUnapprovedPlan() throws {
    _ = try approved()
    let before = try Data(contentsOf: live)
    XCTAssertThrowsError(try apply(String(repeating: "0", count: 64)))
    XCTAssertEqual(try Data(contentsOf: live), before)
  }
  func testBusyAtPreflight() throws {
    let digest = try approved()
    let bytes = try Data(contentsOf: live)
    tool = Tool(home: home, check: { _, _ in throw Failure("busy") })
    XCTAssertThrowsError(try apply(digest))
    XCTAssertEqual(try Data(contentsOf: live), bytes)
  }
  func testLatePreviewSidecar() throws {
    let journal = URL(fileURLWithPath: candidate.path + "-journal")
    try tool.paths.stage(for: candidate) { tmp in
      try tool.paths.workspace(candidate, new: true)
      try Data([1]).write(to: journal)
      XCTAssertThrowsError(try tool.paths.publish(tmp, to: candidate))
    }
    XCTAssertFalse(fm.fileExists(atPath: candidate.path))
    XCTAssertEqual(try Data(contentsOf: journal), Data([1]))
  }
  func testValidDestinationWAL() throws {
    try backup()
    let stage = root.appendingPathComponent("old.db")
    try fm.copyItem(at: base, to: stage)
    let oldDB = try DB(stage, writing: true)
    defer { oldDB.close() }
    try oldDB.execute("PRAGMA journal_mode=WAL")
    try oldDB.execute("UPDATE WorkUnits SET Details='not the preview'")
    let source = URL(fileURLWithPath: stage.path + "-wal")
    let wal = URL(fileURLWithPath: candidate.path + "-wal")
    let bytes = try Data(contentsOf: source)
    XCTAssertFalse(bytes.isEmpty)
    try bytes.write(to: wal)
    try refused(draft())
    XCTAssertEqual(try Data(contentsOf: wal), bytes)
  }
  func testExternalHandleRefused() throws {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
    let input = Pipe()
    let output = Pipe()
    task.arguments = ["-readonly", live.path]
    task.standardInput = input
    task.standardOutput = output
    try task.run()
    defer {
      try? input.fileHandleForWriting.close()
      task.waitUntilExit()
    }
    try input.fileHandleForWriting.write(
      contentsOf: Data("SELECT 1 FROM WorkUnits LIMIT 1;\n.print ready\n".utf8))
    var detected = false
    for _ in 0..<10 {
      let (status, result) = try ProcessGuard.run("/usr/sbin/lsof", ["-n", "-t", live.path])
      if result.split(whereSeparator: { $0.isWhitespace }).contains(
        Substring(String(task.processIdentifier)))
      {
        XCTAssertThrowsError(try ProcessGuard.validateHandles(status, result, locked: false))
        detected = true
        break
      }
      Thread.sleep(forTimeInterval: 0.05)
    }
    XCTAssertTrue(detected)
  }
}
