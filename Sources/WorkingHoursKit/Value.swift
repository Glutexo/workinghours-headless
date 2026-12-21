import CryptoKit
import Foundation

struct Failure: Error, CustomStringConvertible {
  let description: String
  init(_ message: String) { description = message }
}
func require(_ condition: Bool, _ message: String) throws {
  if !condition { throw Failure(message) }
}
func sha(_ data: Data) -> String {
  SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

typealias Row = [String: Value]

/// Keep integer ticks exact. Only SQLite may supply reals, not a plan.
enum Value: Hashable {
  case int(Int64)
  case real(Double)
  case str(String)
  case null
  case bool(Bool)
  case array([Value])
  case object(Row)

  static func == (lhs: Value, rhs: Value) -> Bool {
    switch (lhs, rhs) {
    case (.int(let a), .int(let b)): return a == b
    case (.real(let a), .real(let b)): return a.bitPattern == b.bitPattern
    case (.str(let a), .str(let b)): return a.utf8.elementsEqual(b.utf8)
    case (.bool(let a), .bool(let b)): return a == b
    case (.null, .null): return true
    case (.array(let a), .array(let b)): return a == b
    case (.object(let a), .object(let b)): return a == b
    default: return false
    }
  }
  static func rows(_ rows: [Row]) -> Value { .array(rows.map(Value.object)) }
  var encoded: Data { Data(json.utf8) }
  var json: String {
    switch self {
    case .null: return "null"
    case .int(let n): return String(n)
    case .real(let n): return String(n)
    case .bool(let b): return b ? "true" : "false"
    case .str(let s):
      var result = "\""
      for char in s.unicodeScalars {
        switch char.value {
        case 34: result += "\\\""
        case 92: result += "\\\\"
        case 8: result += "\\b"
        case 9: result += "\\t"
        case 10: result += "\\n"
        case 12: result += "\\f"
        case 13: result += "\\r"
        case 0...31: result += String(format: "\\u%04x", char.value)
        default: result.unicodeScalars.append(char)
        }
      }
      return result + "\""
    case .array(let values): return "[" + values.map(\.json).joined(separator: ",") + "]"
    case .object(let dict):
      let keys = dict.keys.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
      return "{" + keys.map { Value.str($0).json + ":" + dict[$0]!.json }.joined(separator: ",")
        + "}"
    }
  }
  static func parse(_ data: Data) throws -> Value {
    try require(data.count <= 2_000_000, "Plan too large")
    var parser = PlanReader(bytes: Array(data))
    let result = try parser.value(0)
    try require(parser.next == nil, "Trailing JSON")
    return result
  }
  func objectValue() throws -> Row {
    guard case .object(let value) = self else { throw Failure("Expected object") }
    return value
  }
}

extension Dictionary where Key == String, Value == WorkingHoursKit.Value {
  func exact(_ keys: Set<String>) throws {
    try require(Set(self.keys) == keys, "Unexpected payload fields")
  }
  func int(_ key: String) throws -> Int64 {
    guard case .int(let v) = self[key] else { throw Failure("Expected integer: \(key)") }
    return v
  }
  func text(_ key: String) throws -> String {
    guard case .str(let v) = self[key] else { throw Failure("Expected text: \(key)") }
    return v
  }
  func obj(_ key: String) throws -> Row {
    guard case .object(let v) = self[key] else { throw Failure("Expected object: \(key)") }
    return v
  }
  func rows(_ key: String) throws -> [Row] {
    guard case .array(let v) = self[key] else { throw Failure("Expected array: \(key)") }
    return try v.map { try $0.objectValue() }
  }
}

/// Decode keys before duplicate checks, including escaped spellings. Use Foundation
/// for individual string escapes; a dictionary decoder would silently drop duplicates.
private struct PlanReader {
  let bytes: [UInt8]
  var i = 0
  var next: UInt8? {
    mutating get {
      while i < bytes.count && [9, 10, 13, 32].contains(bytes[i]) { i += 1 }
      return i < bytes.count ? bytes[i] : nil
    }
  }
  mutating func take(_ byte: UInt8) -> Bool {
    guard next == byte else { return false }
    i += 1
    return true
  }
  mutating func string() throws -> String {
    try require(take(34), "Expected JSON string")
    let start = i - 1
    while i < bytes.count {
      let c = bytes[i]
      i += 1
      if c == 92 { i += 1 }
      if c == 34 {
        guard let text = try? JSONDecoder().decode(String.self, from: Data(bytes[start..<i])) else {
          throw Failure("Invalid JSON string")
        }
        return text
      }
    }
    throw Failure("Incomplete JSON string")
  }
  mutating func value(_ depth: Int) throws -> Value {
    try require(depth <= 16, "Plan too deeply nested")
    if take(123) {
      var result = Row()
      if !take(125) {
        repeat {
          let key = try string()
          try require(result[key] == nil, "Duplicate JSON key")
          try require(take(58), "Expected colon")
          result[key] = try value(depth + 1)
        } while take(44)
        try require(take(125), "Expected object end")
      }
      return .object(result)
    }
    if take(91) {
      var list = [Value]()
      if !take(93) {
        repeat { list.append(try value(depth + 1)) } while take(44)
        try require(take(93), "Expected array end")
      }
      return .array(list)
    }
    if next == 34 { return .str(try string()) }
    for (name, result) in [("null", Value.null), ("true", .bool(true)), ("false", .bool(false))]
    where bytes[i...].starts(with: name.utf8) {
      i += name.utf8.count
      return result
    }
    let start = i
    if i < bytes.count && bytes[i] == 45 { i += 1 }
    let digits = i
    while i < bytes.count && (48...57).contains(bytes[i]) { i += 1 }
    guard i > digits, i - digits == 1 || bytes[digits] != 48,
      let n = Int64(String(decoding: bytes[start..<i], as: UTF8.self))
    else { throw Failure("Invalid JSON or non-integer number") }
    return .int(n)
  }
}
