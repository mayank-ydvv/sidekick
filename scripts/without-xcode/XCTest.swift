// Just enough of XCTest for Sidekick's tests, for building without Xcode. A test that uses something missing here
// doesn't compile, so nothing is skipped silently.
@_exported import Foundation
@_exported import AppKit
public nonisolated(unsafe) var failures = 0, ran = 0
public nonisolated(unsafe) var current = ""
public func fail(_ m: String, _ f: StaticString, _ l: UInt) { failures += 1; print("FAIL \(current) \(("\(f)" as NSString).lastPathComponent):\(l) \(m)") }
@objcMembers open class XCTestCase: NSObject {
  public required override init() { super.init() }
  open func setUp() async throws {}
  open func setUpWithError() throws {}
  open func tearDown() async throws {}
  open func tearDownWithError() throws {}
}
func ev<T>(_ e: () throws -> T, _ f: StaticString, _ l: UInt) -> T? { do { return try e() } catch { fail("threw \(error)", f, l); return nil } }
public func XCTAssertTrue(_ e: @autoclosure () throws -> Bool, _ m: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) { if let v = ev(e, file, line), !v { fail("not true \(m())", file, line) } }
public func XCTAssert(_ e: @autoclosure () throws -> Bool, _ m: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) { if let v = ev(e, file, line), !v { fail("not true \(m())", file, line) } }
public func XCTAssertFalse(_ e: @autoclosure () throws -> Bool, _ m: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) { if let v = ev(e, file, line), v { fail("not false \(m())", file, line) } }
public func XCTAssertEqual<T: Equatable>(_ a: @autoclosure () throws -> T, _ b: @autoclosure () throws -> T, _ m: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) { if let x = ev(a, file, line), let y = ev(b, file, line), x != y { fail("\(x) != \(y) \(m())", file, line) } }
public func XCTAssertNotEqual<T: Equatable>(_ a: @autoclosure () throws -> T, _ b: @autoclosure () throws -> T, _ m: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) { if let x = ev(a, file, line), let y = ev(b, file, line), x == y { fail("\(x) == \(y) \(m())", file, line) } }
public func XCTAssertEqual<T: FloatingPoint>(_ a: @autoclosure () throws -> T, _ b: @autoclosure () throws -> T, accuracy: T, _ m: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) { if let x = ev(a, file, line), let y = ev(b, file, line), !(abs(x - y) <= accuracy) { fail("\(x) !~ \(y) \(m())", file, line) } }
public func XCTAssertGreaterThan<T: Comparable>(_ a: @autoclosure () throws -> T, _ b: @autoclosure () throws -> T, _ m: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) { if let x = ev(a, file, line), let y = ev(b, file, line), !(x > y) { fail("\(x) <= \(y) \(m())", file, line) } }
public func XCTAssertGreaterThanOrEqual<T: Comparable>(_ a: @autoclosure () throws -> T, _ b: @autoclosure () throws -> T, _ m: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) { if let x = ev(a, file, line), let y = ev(b, file, line), !(x >= y) { fail("\(x) < \(y) \(m())", file, line) } }
public func XCTAssertLessThan<T: Comparable>(_ a: @autoclosure () throws -> T, _ b: @autoclosure () throws -> T, _ m: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) { if let x = ev(a, file, line), let y = ev(b, file, line), !(x < y) { fail("\(x) >= \(y) \(m())", file, line) } }
public func XCTAssertLessThanOrEqual<T: Comparable>(_ a: @autoclosure () throws -> T, _ b: @autoclosure () throws -> T, _ m: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) { if let x = ev(a, file, line), let y = ev(b, file, line), !(x <= y) { fail("\(x) > \(y) \(m())", file, line) } }
public func XCTAssertNil(_ e: @autoclosure () throws -> Any?, _ m: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) { if let v = ev(e, file, line), let x = v { fail("not nil: \(x) \(m())", file, line) } }
public func XCTAssertNotNil(_ e: @autoclosure () throws -> Any?, _ m: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) { if let v = ev(e, file, line), v == nil { fail("nil \(m())", file, line) } }
public func XCTAssertNoThrow<T>(_ e: @autoclosure () throws -> T, _ m: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) { _ = ev(e, file, line) }
public func XCTFail(_ m: String = "", file: StaticString = #filePath, line: UInt = #line) { fail(m, file, line) }
public struct UnwrapError: Error {}
public func XCTUnwrap<T>(_ e: @autoclosure () throws -> T?, _ m: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) throws -> T { guard let v = try e() else { fail("nil unwrap \(m())", file, line); throw UnwrapError() }; return v }
