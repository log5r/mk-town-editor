import XCTest
@testable import MKTownEditor

@MainActor
final class UserScriptRunnerTests: XCTestCase {
    private func runShell(_ body: String, input: String = "",
                          timeout: Duration = .seconds(10)) async throws -> UserScriptResult {
        try await UserScriptRunner.run(source: Data(("#!/bin/sh\n" + body).utf8),
                                       filename: "変換 $(exit 42).sh", isAppleScript: false,
                                       input: input, timeout: timeout)
    }

    func testLargeInputAndSimultaneousStreamsKeepUTF8AndTrailingNewlines() async throws {
        let input = String(repeating: "🚃日本語\r\n", count: 80_000)
        let result = try await runShell("""
            head -c 200000 /dev/zero | tr '\\000' e >&2 &
            cat
            wait
            """, input: input)
        XCTAssertTrue(result.succeeded)
        XCTAssertEqual(result.stdout.utf8.count, input.utf8.count)
        XCTAssertTrue(result.stdout.utf8.elementsEqual(input.utf8))
        XCTAssertTrue(result.stderr == String(repeating: "e", count: 200_000))
    }

    func testFailurePreservesStatusAndDiagnostics() async throws {
        let result = try await runShell("printf partial; printf '失敗' >&2; exit 23")
        XCTAssertFalse(result.succeeded)
        XCTAssertEqual(result.outcome, .exited)
        XCTAssertEqual(result.status, 23)
        XCTAssertEqual(result.stderr, "失敗")
    }

    func testInvalidTextAndExcessiveOutputAreUnusableEvenOnSuccess() async throws {
        let invalid = try await runShell(#"printf '\377'"#)
        XCTAssertFalse(invalid.succeeded)
        XCTAssertEqual(invalid.outcome, .invalidOutput)
        let large = try await runShell("head -c 1100000 /dev/zero >&2")
        XCTAssertFalse(large.succeeded)
        XCTAssertEqual(large.outcome, .outputTooLarge)
        XCTAssertEqual(large.stderr.utf8.count, 1_048_576)
    }

    func testAppleScriptReceivesArgumentAndPreservesLineEndings() async throws {
        let source = """
            on run argv
                return "入力=" & (item 1 of argv)
            end run
            """
        for input in ["", "🍎 \"引用\"\r\n\n"] {
            let result = try await UserScriptRunner.run(source: Data(source.utf8), filename: "入力.applescript",
                                                         isAppleScript: true, input: input)
            XCTAssertTrue(result.succeeded, result.stderr)
            XCTAssertEqual(result.stdout, "入力=" + input)
        }
    }

    func testTimeoutPreservesStandardErrorAndStopsIgnoringTermination() async throws {
        let start = ContinuousClock.now
        let result = try await runShell("trap '' TERM; printf warning >&2; exec sleep 30",
                                        timeout: .seconds(1))
        XCTAssertFalse(result.succeeded)
        XCTAssertEqual(result.outcome, .timedOut)
        XCTAssertEqual(result.stderr, "warning")
        XCTAssertLessThan(start.duration(to: .now), .seconds(5))
    }

    func testCancellationStopsShellAndChildAndKeepsDiagnostics() async throws {
        let started = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let task = Task {
            try await runShell("""
                trap '' TERM
                printf started >&2
                sleep 30 &
                printf '%s' "$!" > "\(started.path).tmp" && mv "\(started.path).tmp" "\(started.path)"
                wait
                """)
        }
        var pid: pid_t?
        defer {
            task.cancel()
            ChildProcessFixture.reap(pid)
            try? FileManager.default.removeItem(at: started)
        }
        pid = try await ChildProcessFixture.waitForPID(at: started)
        let child = try XCTUnwrap(pid)
        XCTAssertTrue(ChildProcessFixture.isRunning(child))
        let start = ContinuousClock.now
        task.cancel()
        let result = try await task.value
        XCTAssertFalse(result.succeeded)
        XCTAssertEqual(result.outcome, .cancelled)
        XCTAssertEqual(result.stderr, "started")
        while ChildProcessFixture.isRunning(child), start.duration(to: .now) < .seconds(2) {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(ChildProcessFixture.isRunning(child))
        XCTAssertLessThan(start.duration(to: .now), .seconds(3))
    }
}
