import XCTest

@testable import WorkingHoursKit

final class ValueTests: XCTestCase {
  func testCanonicalBytes() throws {
    let data = Data(#"{ "ž": null, "b": 639227322000000001, "a":"čaj/\n" }"#.utf8)
    XCTAssertEqual(
      String(decoding: try Value.parse(data).encoded, as: UTF8.self),
      #"{"a":"čaj/\n","b":639227322000000001,"ž":null}"#)
  }
  func testEscapedDuplicate() {
    XCTAssertThrowsError(try Value.parse(Data(#"{"x":[{"a":0,"\u0061":2}]}"#.utf8)))
  }
  func testStrictIntegers() {
    for raw in [
      "1.0", "1e2", "9223372036854775808", "01", "-01", "1 true", "1,", "[1,]", "{\"a\":1,}",
    ] { XCTAssertThrowsError(try Value.parse(Data(raw.utf8)), raw) }
  }
  func testLimitNesting() {
    XCTAssertThrowsError(
      try Value.parse(
        Data((String(repeating: "[", count: 1000) + String(repeating: "]", count: 1000)).utf8)))
  }
  func testUnicodeExactness() { XCTAssertNotEqual(Value.str("é"), Value.str("e\u{301}")) }
}
