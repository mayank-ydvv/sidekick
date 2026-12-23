// Finds every XCTestCase in SidekickTests and runs its tests one after another on the main thread.
import AppKit
import XCTest
@testable import SidekickTests

setvbuf(stdout, nil, _IOLBF, 0)
_ = NSApplication.shared

/// Runs async work while keeping the main run loop going, like XCTest does.
func wait(for body: @escaping @MainActor () async throws -> Void) {
    var done = false
    Task { @MainActor in
        do { try await body() } catch { fail("threw \(error)", #filePath, #line) }
        done = true
    }
    while !done { spin() }
}
func spin() { RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.02)) }

var classes: [XCTestCase.Type] = []
var classCount: UInt32 = 0
if let names = objc_copyClassNamesForImage(_dyld_get_image_name(0)!, &classCount) {
    for i in 0..<Int(classCount) {
        let name = String(cString: names[i])
        if name.contains("SidekickTests"), let c = NSClassFromString(name) as? XCTestCase.Type { classes.append(c) }
    }
}
classes.sort { NSStringFromClass($0) < NSStringFromClass($1) }

// `async` tests that can't throw call their completion handler without an error argument, so what arrives there is
// meaningless. They look the same at run time; build.sh lists them from the source.
let cannotThrow = Set((ProcessInfo.processInfo.environment["ASYNC_NOT_THROWING"] ?? "").split(separator: " ").map(String.init))

for c in classes {
    var methodCount: UInt32 = 0
    guard let methods = class_copyMethodList(c, &methodCount) else { continue }
    for j in 0..<Int(methodCount) {
        let sel = method_getName(methods[j]), name = NSStringFromSelector(sel), imp = method_getImplementation(methods[j])
        guard name.hasPrefix("test") else { continue }
        current = "\(NSStringFromClass(c)).\(name)"
        ran += 1
        let test = c.init(), started = Date()
        wait { try await test.setUp(); try test.setUpWithError() }
        if name.hasSuffix("AndReturnError:") {
            typealias Throwing = @convention(c) (AnyObject, Selector, UnsafeMutablePointer<NSError?>) -> Bool
            var error: NSError?
            if !unsafeBitCast(imp, to: Throwing.self)(test, sel, &error) { fail("threw \(error?.description ?? "an error")", #filePath, #line) }
        } else if name.hasSuffix("WithCompletionHandler:") {
            typealias Async = @convention(c) (AnyObject, Selector, @escaping @convention(block) (UnsafeRawPointer?) -> Void) -> Void
            let throwing = !cannotThrow.contains(String(name.dropLast("WithCompletionHandler:".count)))
            var done = false
            unsafeBitCast(imp, to: Async.self)(test, sel) { error in
                let message = throwing ? error.map { Unmanaged<NSError>.fromOpaque($0).takeUnretainedValue().description } : nil
                DispatchQueue.main.async {
                    if let message { fail("threw \(message)", #filePath, #line) }
                    done = true
                }
            }
            while !done { spin() }
        } else {
            typealias Plain = @convention(c) (AnyObject, Selector) -> Void
            unsafeBitCast(imp, to: Plain.self)(test, sel)
        }
        wait { try test.tearDownWithError(); try await test.tearDown() }
        let took = Date().timeIntervalSince(started)
        if took > 3 { print("slow: \(current) \(String(format: "%.1f", took))s") }
    }
}
if ran == 0 { print("no tests found"); exit(1) }
print("ran \(ran) tests, \(failures) failure\(failures == 1 ? "" : "s")")
exit(failures == 0 ? 0 : 1)
