import Foundation

/// Minimal test harness. Command Line Tools ship without XCTest and the
/// swift-testing macro plugin, so MacTorq's suite is a plain executable:
///
///     swift run mactorq-selftest            # all suites
///     swift run mactorq-selftest Bridge F1  # suites whose name contains a filter
struct TestFailure: Error, CustomStringConvertible {
    let message: String
    let file: StaticString
    let line: UInt
    var description: String { "\(file):\(line): \(message)" }
}

final class TestContext {
    private(set) var failures: [TestFailure] = []
    private(set) var checks = 0

    func expect(_ condition: @autoclosure () throws -> Bool, _ message: @autoclosure () -> String = "expectation failed",
                file: StaticString = #filePath, line: UInt = #line) {
        checks += 1
        do {
            if try !condition() { failures.append(TestFailure(message: message(), file: file, line: line)) }
        } catch {
            failures.append(TestFailure(message: "threw \(error): \(message())", file: file, line: line))
        }
    }

    func equal<T: Equatable>(_ a: @autoclosure () throws -> T, _ b: @autoclosure () throws -> T, _ message: String = "",
                             file: StaticString = #filePath, line: UInt = #line) {
        checks += 1
        do {
            let x = try a(), y = try b()
            if x != y { failures.append(TestFailure(message: "\(x) != \(y) \(message)", file: file, line: line)) }
        } catch {
            failures.append(TestFailure(message: "threw \(error) \(message)", file: file, line: line))
        }
    }

    func near(_ a: Double, _ b: Double, tolerance: Double = 1e-6, _ message: String = "",
              file: StaticString = #filePath, line: UInt = #line) {
        checks += 1
        if !(abs(a - b) <= tolerance) {
            failures.append(TestFailure(message: "\(a) is not within \(tolerance) of \(b) \(message)", file: file, line: line))
        }
    }

    func throwsError(_ body: () throws -> Void, _ message: String = "expected an error",
                     file: StaticString = #filePath, line: UInt = #line) {
        checks += 1
        do {
            try body()
            failures.append(TestFailure(message: message, file: file, line: line))
        } catch {}
    }

    func fail(_ message: String, file: StaticString = #filePath, line: UInt = #line) {
        failures.append(TestFailure(message: message, file: file, line: line))
    }

    /// Unwraps an optional or records a failure.
    func unwrap<T>(_ value: T?, _ message: String = "unexpected nil", file: StaticString = #filePath, line: UInt = #line) throws -> T {
        checks += 1
        guard let value else {
            let f = TestFailure(message: message, file: file, line: line)
            failures.append(f)
            throw f
        }
        return value
    }
}

struct TestCase {
    let name: String
    let body: (TestContext) throws -> Void
}

struct TestSuite {
    let name: String
    let cases: [TestCase]
    init(_ name: String, _ cases: [TestCase]) {
        self.name = name
        self.cases = cases
    }
}

func test(_ name: String, _ body: @escaping (TestContext) throws -> Void) -> TestCase {
    TestCase(name: name, body: body)
}

enum TestRunner {
    static func run(_ suites: [TestSuite], filters: [String]) -> Int32 {
        let selected = filters.isEmpty ? suites : suites.filter { s in
            filters.contains { s.name.localizedCaseInsensitiveContains($0) }
        }
        var passed = 0, failed = 0, checks = 0
        let start = Date()
        for suite in selected {
            print("▸ \(suite.name)")
            for c in suite.cases {
                let ctx = TestContext()
                do {
                    try c.body(ctx)
                } catch let f as TestFailure {
                    _ = f
                } catch {
                    ctx.fail("uncaught error: \(error)")
                }
                checks += ctx.checks
                if ctx.failures.isEmpty {
                    passed += 1
                    print("  ✓ \(c.name)")
                } else {
                    failed += 1
                    print("  ✗ \(c.name)")
                    for f in ctx.failures { print("      \(f)") }
                }
            }
        }
        let elapsed = Date().timeIntervalSince(start)
        print(String(format: "\n%d passed, %d failed, %d checks in %.2fs", passed, failed, checks, elapsed))
        return failed == 0 && passed > 0 ? 0 : 1
    }
}
