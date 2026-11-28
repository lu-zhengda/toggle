import XCTest
import Darwin
import os
@testable import Toggle

final class ShellTests: XCTestCase {
    func testExecuteCapturesBothStreamsAndExitStatus() {
        let result = waitForShell(
            "/bin/sh",
            ["-c", "printf stdout; printf stderr >&2; exit 7"],
            timeout: 2
        )

        XCTAssertEqual(result.stdout, "stdout")
        XCTAssertEqual(result.stderr, "stderr")
        XCTAssertEqual(result.terminationStatus, 7)
        XCTAssertFalse(result.success)
        XCTAssertFalse(result.timedOut)
    }

    func testExecuteDrainsLargeStderrWithoutDeadlock() {
        let result = waitForShell(
            "/bin/sh",
            ["-c", "/usr/bin/head -c 1048576 /dev/zero >&2"],
            timeout: 3
        )

        XCTAssertTrue(result.success)
        XCTAssertEqual(result.stderr.utf8.count, 1_048_576)
    }

    func testExecuteTerminatesTimedOutProcess() {
        let started = Date()
        let result = waitForShell("/bin/sleep", ["5"], timeout: 0.05)

        XCTAssertTrue(result.timedOut)
        XCTAssertFalse(result.success)
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
    }

    func testExecuteStopsReadingWhenDescendantRetainsPipe() {
        let started = Date()
        let result = waitForShell(
            "/bin/sh",
            ["-c", "sleep 10 & echo $!"],
            timeout: 2
        )

        guard let childPID = Int32(result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            XCTFail("Expected the descendant PID, got: \(result.stdout)")
            return
        }
        defer { _ = Darwin.kill(childPID, SIGKILL) }

        XCTAssertTrue(result.success)
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
    }

    func testLegacyRunReturnsEmptyOnFailure() {
        XCTAssertEqual(Shell.run("/usr/bin/false", []), "")
    }

    /// `wait` spins the run loop. An async test blocks the main thread, and after
    /// AppKit is initialized a subprocess launch needs that loop to make progress.
    private func waitForShell(
        _ launchPath: String,
        _ args: [String],
        timeout: TimeInterval
    ) -> CommandResult {
        let box = OSAllocatedUnfairLock<CommandResult?>(initialState: nil)
        let finished = expectation(description: launchPath)
        Task {
            let result = await Shell.execute(launchPath, args, timeout: timeout)
            box.withLock { $0 = result }
            finished.fulfill()
        }
        wait(for: [finished], timeout: max(timeout + 3, 4))
        return box.withLock { $0 } ?? CommandResult(
            stdout: "",
            stderr: "",
            terminationStatus: nil,
            launchError: "The shell helper did not finish.",
            timedOut: true
        )
    }
}
