import XCTest

@testable import WorkingHoursKit

extension CommandsTests {
  func testDuplicateSequenceRefusesInsertion() throws {
    try sql(live, "INSERT INTO sqlite_sequence VALUES('WorkUnits',3)")
    try backup()
    try refused(change(["updates": .array([]), "inserts": .rows([insertion()])]))
  }
  func testRegressedSequenceRefusesInsertion() throws {
    try sql(live, "UPDATE sqlite_sequence SET seq=1 WHERE name='WorkUnits'")
    try backup()
    try refused(change(["updates": .array([]), "inserts": .rows([insertion()])]))
  }
  func testModelPredictsIDsBeforeSQLiteRuns() throws {
    try sql(live, "UPDATE sqlite_sequence SET seq=40 WHERE name='WorkUnits'")
    try backup()
    let payload = try change(["inserts": .rows([insertion(), insertion(250, 300, key: "next")])])
    let before = try DB(base).snapshot()
    try Value.object(payload).encoded.write(to: plan)
    let proposal = try Plan(file: plan).project(before)
    XCTAssertEqual(try proposal.receipt.obj("inserted_keys"), ["new": .int(41), "next": .int(42)])
    XCTAssertEqual(try DB(base).snapshot(), before)
    XCTAssertFalse(fm.fileExists(atPath: candidate.path))
    let result = try preview(payload)
    XCTAssertEqual(result["inserted_keys"], proposal.receipt["inserted_keys"])
    XCTAssertEqual(try DB(candidate).snapshot(), proposal.expected)
  }
  func testFirstInsertWithoutSequence() throws {
    try sql(
      live,
      "DELETE FROM WorkUnitTags; DELETE FROM WorkUnits; DELETE FROM sqlite_sequence WHERE name='WorkUnits'"
    )
    try backup()
    let info = try call("inspect", base.path)
    let receipt = try preview([
      "format": .int(1), "source_sha256": info["source_sha256"]!, "updates": .array([]),
      "deletes": .array([]), "inserts": .rows([insertion()]),
    ])
    XCTAssertEqual(try receipt.obj("inserted_keys"), ["new": .int(1)])
  }
  func testSequenceOverflowIsRefused() throws {
    try sql(live, "UPDATE sqlite_sequence SET seq=9223372036854775807 WHERE name='WorkUnits'")
    try backup()
    try refused(change(["inserts": .rows([insertion()])]))
  }
  func testMissingSequenceWithExistingTimersIsRefused() throws {
    try sql(live, "DELETE FROM sqlite_sequence WHERE name='WorkUnits'")
    try backup()
    try refused(change(["inserts": .rows([insertion()])]))
  }
}
