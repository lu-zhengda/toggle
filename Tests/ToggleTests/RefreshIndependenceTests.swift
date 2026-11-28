import XCTest
@testable import Toggle

final class RefreshIndependenceTests: XCTestCase {
    func testTimeoutReturnsWhileTheProbeIsStillRunning() async {
        let hold = ProbeHold()
        let worker = Task.detached {
            hold.wait()
            return "late"
        }
        let started = Date()
        let outcome = await ProbeTiming.first(of: worker, timeoutNanoseconds: 40_000_000)
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.5)
        guard case .timedOut = outcome else {
            XCTFail("hung probe should time out")
            hold.release()
            return
        }
        let fast = Task.detached { 7 }
        let finished = await ProbeTiming.first(of: fast, timeoutNanoseconds: 1_000_000_000)
        guard case .value(7) = finished else {
            XCTFail("finished probe should win")
            hold.release()
            return
        }
        hold.release()
        let late = await worker.value
        XCTAssertEqual(late, "late")
    }

    func testFinishedActionDropsReadsCapturedWhileItRan() {
        var epoch = ProbeEpoch()
        let before = epoch.captured("bluetooth")
        epoch.invalidate(ProbeEpoch.keysRetired(byAction: "bluetooth"))
        let during = epoch.captured("bluetooth")
        XCTAssertFalse(epoch.accepts(key: "bluetooth", captured: before))
        epoch.invalidate(ProbeEpoch.keysRetired(byAction: "bluetooth"))
        XCTAssertFalse(epoch.accepts(key: "bluetooth", captured: during))
        XCTAssertTrue(epoch.accepts(key: "bluetooth", captured: epoch.captured("bluetooth")))
    }

    func testAudioChangeDropsMuteReads() {
        var epoch = ProbeEpoch()
        let mute = epoch.captured("mute")
        let audio = epoch.captured("audio")
        epoch.invalidate(ProbeEpoch.keysRetired(byAction: "audio"))
        XCTAssertFalse(epoch.accepts(key: "mute", captured: mute))
        XCTAssertFalse(epoch.accepts(key: "audio", captured: audio))
        XCTAssertEqual(ProbeEpoch.keysRetired(byAction: "mute"), ["mute"])
    }

    @MainActor
    func testHungProbeLeavesKeepAwakePickLive() async throws {
        let hold = ProbeHold()
        let controller = SystemController()
        defer {
            hold.release()
            controller.setKeepAwake(false)
        }
        controller.refresh(
            probes: [
                RefreshProbe(key: "darkMode") { .darkMode(true) },
                RefreshProbe(key: "bluetooth") {
                    hold.wait()
                    return .bluetooth(true)
                },
            ],
            timeoutNanoseconds: 40_000_000
        )

        for _ in 0..<50 where !(controller.hasLoadedState && controller.darkMode) {
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        XCTAssertTrue(controller.hasLoadedState)
        XCTAssertTrue(controller.darkMode)
        XCTAssertFalse(controller.bluetooth)
        XCTAssertFalse(controller.isRefreshing)
        XCTAssertTrue(ActionGate.accepts(busyCount: controller.busyActions.count))
        XCTAssertFalse(PanelInteractivity.controlsBlocked(busyCount: controller.busyActions.count))
        XCTAssertNil(PanelChrome.refreshCaption)

        let option = DropdownOption(id: "60", title: "1 hour", isSelected: false)
        let queued = PickQueue.enqueue(
            DeferredPick(id: .keepAwake, optionID: option.id),
            onto: [],
            acceptsActions: ActionGate.accepts(busyCount: controller.busyActions.count)
        )
        XCTAssertTrue(queued.isEmpty)
        ToggleActions.apply(option, for: .keepAwake, controller: controller)
        XCTAssertTrue(controller.keepAwake)
        XCTAssertEqual(controller.keepAwakeChosenMinutes, 60)

        hold.release()
        for _ in 0..<50 where !controller.bluetooth {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(controller.bluetooth)
        XCTAssertTrue(controller.keepAwake)
        controller.setKeepAwake(false)
    }
}

final class ProbeHold: @unchecked Sendable {
    private let lock = NSLock()
    private var released = false

    func wait() {
        while true {
            lock.lock()
            let done = released
            lock.unlock()
            if done { return }
            Thread.sleep(forTimeInterval: 0.005)
        }
    }

    func release() {
        lock.lock()
        released = true
        lock.unlock()
    }
}
