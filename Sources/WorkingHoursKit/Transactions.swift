import Foundation

extension Tool {
  private func verifiedBytes(_ source: URL, _ plan: Plan) throws -> Data {
    try paths.workspace(source)
    let identity = try paths.regular(source)
    let raw = try Data(contentsOf: source)
    try require(try paths.regular(source) == identity, "Source changed during read")
    try require(sha(raw) == plan.source, "Source digest mismatch")
    return raw
  }

  /// Run the exact plan in a private file, then reopen the result. The
  /// transaction only reaches COMMIT after a complete model comparison.
  private func rehearse(_ plan: Plan, bytes: Data, in tmp: URL) throws -> (State, Row) {
    let handle = try FileHandle(forWritingTo: tmp)
    try handle.write(contentsOf: bytes)
    try handle.close()
    let db = try DB(tmp, writing: true)
    defer { db.close() }
    let (expected, changes) = try db.transaction {
      let result = try plan.project(db.snapshot())
      try db.perform(result)
      try require(try db.snapshot() == result.expected, "Unexpected trial changes")
      return (result.expected, result.receipt)
    }
    db.close()
    try require(try paths.read(tmp) == expected, "Trial readback failed")
    return (expected, changes)
  }

  func preview(_ plan: Plan, source: URL, output: URL) throws -> Row {
    try paths.workspace(output, new: true)
    let bytes = try verifiedBytes(source, plan)
    return try paths.stage(for: output) { tmp in
      let (_, changes) = try rehearse(plan, bytes: bytes, in: tmp)
      _ = try verifiedBytes(source, plan)
      let hash = sha(try Data(contentsOf: tmp))
      try paths.publish(tmp, to: output)
      try require(try sha(Data(contentsOf: output)) == hash, "Preview changed during publication")
      var receipt = changes
      receipt["authority_written"] = .bool(false)
      receipt["output"] = .str(output.path)
      receipt["output_sha256"] = .str(hash)
      return receipt
    }
  }

  func apply(_ plan: Plan, source: URL, preview: URL, approval: String) throws -> Row {
    try require(approval == plan.digest, "Explicit plan approval required")
    try require(source != preview, "Expected distinct backup and preview")
    let bytes = try verifiedBytes(source, plan)
    let original = try paths.read(source)
    try paths.workspace(preview)
    let proposed = try paths.read(preview)
    let (expected, changes) = try paths.stage(for: preview) { tmp in
      try rehearse(plan, bytes: bytes, in: tmp)
    }
    try require(proposed == expected, "Preview does not match approved plan")
    let live = paths.live
    let identity = try paths.regular(live)
    try check(live, false)
    try require(try paths.regular(live) == identity, "Target changed before open")
    let db = try DB(live, writing: true)
    defer { db.close() }
    try db.transaction {
      try require(try db.snapshot() == original, "Live database differs from backup")
      let proposal = try plan.project(original)
      try require(
        proposal.expected == expected && proposal.receipt == changes,
        "Transaction differs from preview")
      try db.perform(proposal)
      try require(try db.snapshot() == expected, "Unintended database changes")
      _ = try verifiedBytes(source, plan)
      try check(live, true)
      // SQLite owns its own rollback journal inside this transaction.
      var status = stat()
      try require(
        lstat(live.path, &status) == 0 && status.st_dev == identity.device
          && status.st_ino == identity.inode && status.st_nlink == 1, "Target identity changed")
    }
    db.close()
    let after = try paths.regular(live)
    try require(after.sameFile(identity), "Target was replaced")
    try require(try paths.read(live) == expected, "Post-commit readback failed")
    var receipt = changes
    receipt["authority_written"] = .bool(true)
    receipt["target_written"] = .bool(true)
    receipt["target"] = .str(live.path)
    receipt["backup"] = .str(source.path)
    receipt["target_sha256"] = .str(sha(try Data(contentsOf: live)))
    try require(try paths.regular(live) == after, "Target changed during readback")
    receipt["inode_preserved"] = .bool(true)
    return receipt
  }
}
