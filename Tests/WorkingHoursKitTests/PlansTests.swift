import XCTest

@testable import WorkingHoursKit

extension CommandsTests {
  func insertion(_ start: Int64 = 210, _ end: Int64 = 250, key: String = "new") -> Row {
    let row: Row = [
      "ProjectId": .int(1), "Description": .str("Sample"), "Details": .str(""),
      "Start": .int(start), "End": .int(end), "Duration": .int(end - start),
    ]
    return [
      "key": .str(key), "row": .object(row),
      "tags": .rows([["TagId": .int(2), "CustomValue": .null]]),
    ]
  }
  func change(_ fields: Row) throws -> Row {
    var p = try draft()
    p.merge(fields) { _, v in v }
    return p
  }
  func updating(_ fields: Row, format: Int64 = 1, tag: Value? = nil) throws -> Row {
    var op = try draft().rows("updates")[0]
    op["set"] = .object(fields)
    op["add_punches_tag"] = tag
    return try change(["format": .int(format), "updates": .rows([op])])
  }
  func refused(_ p: Row, file: StaticString = #filePath, line: UInt = #line) throws {
    let bytes = try Data(contentsOf: base)
    XCTAssertThrowsError(try preview(p), file: file, line: line)
    XCTAssertFalse(fm.fileExists(atPath: candidate.path), file: file, line: line)
    XCTAssertEqual(try Data(contentsOf: base), bytes, file: file, line: line)
  }
  func testInsert() throws {
    try backup()
    let p = try change(["updates": .array([]), "inserts": .rows([insertion()])])
    let receipt = try preview(p)
    XCTAssertEqual(try receipt.obj("inserted_keys"), ["new": .int(4)])
    let info = try call("inspect", candidate.path, "--id", "4")
    XCTAssertEqual(try info.obj("before")["Duration"], .int(40))
    XCTAssertEqual(
      try info.rows("tags_before"),
      [["WorkUnitId": .int(4), "TagId": .int(2), "CustomValue": .null]])
  }
  func testDelete() throws {
    try backup()
    var op = try draft().rows("updates")[0]
    op["set"] = nil
    let receipt = try preview(change(["updates": .array([]), "deletes": .rows([op])]))
    XCTAssertEqual(receipt["deleted_ids"], .array([.int(1)]))
    let db = try DB(candidate)
    let state = try db.snapshot()
    for t in ["WorkUnits", "WorkUnitTags"] {
      XCTAssertFalse(state[t].contains { $0["WorkUnitId"] == .int(1) })
    }
  }
  func testSplit() throws {
    try backup()
    var p = try updating(["End": .int(150), "Duration": .int(50)])
    p["inserts"] = .rows([insertion(150, 200)])
    XCTAssertEqual(try preview(p)["added_ids"], .array([.int(4)]))
  }
  func testProjectChange() throws {
    try backup()
    _ = try preview(updating(["ProjectId": .int(2)], format: 2))
    let row = try call("inspect", candidate.path, "--id", "1").obj("before")
    XCTAssertEqual(row["ProjectId"], .int(2))
    XCTAssertEqual(row["Duration"], .int(100))
  }
  func testAddAttendanceTag() throws {
    try backup()
    var p = try call("plan", base.path, "--id", "2", "--details", "Work")
    var op = try p.rows("updates")[0]
    op["add_punches_tag"] = .int(1)
    p["format"] = .int(3)
    p["updates"] = .rows([op])
    _ = try preview(p)
    let links = try call("inspect", candidate.path, "--id", "2").rows("tags_before")
    XCTAssertEqual(links.map { $0["TagId"] }, [.int(1), .int(2)])
    XCTAssertEqual(links[1]["CustomValue"], .str("value"))
  }
  func testRefuseWrongAndDuplicateTags() throws {
    try backup()
    for tag in [Value.bool(true), .int(2), .int(1), .int(99)] {
      try refused(updating(["Details": .str("Work")], format: 3, tag: tag))
    }
  }
  func testBadGuards() throws {
    try backup()
    var op = try draft().rows("updates")[0]
    for tags in [
      Value.array([]),
      .rows([["WorkUnitId": .int(1), "TagId": .bool(true), "CustomValue": .null]]),
    ] {
      op["tags_before"] = tags
      try refused(change(["updates": .rows([op])]))
    }
    try refused(change(["source_sha256": .str("wrong")]))
  }
  func testOutOfScopeEdits() throws {
    try backup()
    for fields: Row in [
      ["Start": .int(1)], ["ProjectId": .int(2)], ["End": .int(210)], ["Duration": .bool(true)],
      ["End": .int(0)], ["Details": .null],
    ] { try refused(updating(fields)) }
    for fields: Row in [
      ["Description": .str("New")], ["ProjectId": .int(99)],
      ["End": .int(150), "Duration": .int(50)],
    ] { try refused(updating(fields, format: 2)) }
  }
  func testBadOperations() throws {
    try backup()
    let op = try draft().rows("updates")[0]
    for bad: Row in [
      ["updates": .array([])], ["unknown": .null], ["format": .bool(true)],
      ["updates": .rows([op, op])], ["format": .int(2), "inserts": .rows([insertion()])],
      ["format": .int(3), "deletes": .rows([op])],
      ["updates": .rows(Array(repeating: op, count: 101))],
    ] { try refused(change(bad)) }
  }
  func testInvalidSecondOperation() throws {
    try backup()
    var bad = insertion()
    bad["tags"] = .rows([["TagId": .int(999), "CustomValue": .null]])
    try refused(change(["inserts": .rows([bad])]))
  }
  func testNoOverlaps() throws {
    try backup()
    for group in [
      [insertion(100, 120)], [insertion(220, 220)], [insertion(510, 600)],
      [insertion(), insertion(240, 260, key: "b")], [insertion(), insertion(260, 270)],
    ] { try refused(change(["inserts": .rows(group)])) }
    try refused(updating(["End": .int(311), "Duration": .int(211)]))
  }
  func testOrphanTag() throws {
    try sql(live, "INSERT INTO WorkUnitTags VALUES (4,1,NULL)")
    try backup()
    try refused(change(["inserts": .rows([insertion()])]))
  }
}
