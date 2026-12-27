import XCTest
@testable import KioskCore

final class ProcessRunnerTests: XCTestCase {
    func testGrandchildInheritedFileDescriptorsDoNotStallCompletedCommand() {
        let runner = SystemProcessRunner()
        let started = Date()
        let result = runner.run(
            executable: "/bin/sh",
            arguments: ["-c", "sleep 5 & echo done"],
            timeout: 2
        )
        let elapsed = Date().timeIntervalSince(started)

        XCTAssertEqual(result.stdout, "done\n")
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertFalse(result.timedOut)
        XCTAssertLessThan(elapsed, 1.5)
    }
}
