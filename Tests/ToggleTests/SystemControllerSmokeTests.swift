import XCTest
import Foundation
@testable import Toggle

final class SystemControllerSmokeTests: XCTestCase {
    @MainActor
    func testReadOnlySystemRefreshCompletes() async throws {
        if ProcessInfo.processInfo.environment["CI"] == "true" {
            throw XCTSkip("Requires a logged-in Mac with real system services")
        }

        let controller = SystemController()
        let reads = controller.refresh()
        let completed = expectation(description: "All live probes returned")
        Task {
            for read in reads { await read.value }
            completed.fulfill()
        }
        await fulfillment(of: [completed], timeout: 10)
        XCTAssertTrue(controller.busyActions.isEmpty)
    }
}
