import Combine
import XCTest
@testable import Toggle

final class RefreshIndependenceTests: XCTestCase {
    @MainActor
    func testStalledProbeDoesNotKeepItsControllerAlive() async {
        let hold = ProbeHold()
        defer { hold.release() }
        let started = expectation(description: "Probe started")
        weak var released: SystemController?
        do {
            let controller = SystemController()
            released = controller
            controller.refresh(probes: [
                RefreshProbe(key: "darkMode") {
                    started.fulfill()
                    hold.wait()
                    return .darkMode(true)
                },
            ])
            await fulfillment(of: [started], timeout: 2)
        }
        XCTAssertNil(released)
    }

    func testTimeoutReturnsWhileTheProbeIsStillRunning() async {
        let hold = ProbeHold()
        let worker = Task.detached {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    hold.wait()
                    continuation.resume(returning: "late")
                }
            }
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
        let reads = controller.refresh(
            probes: [
                RefreshProbe(key: "darkMode") { .darkMode(true) },
                RefreshProbe(key: "bluetooth") {
                    hold.wait()
                    return .bluetooth(true)
                },
            ]
        )
        await reads[0].value
        XCTAssertTrue(controller.darkMode)
        XCTAssertFalse(controller.bluetooth)
        XCTAssertTrue(controller.canPerform(.keepAwake))

        let option = DropdownOption(id: "60", title: "1 hour", isSelected: false)
        ToggleActions.apply(option, for: .keepAwake, controller: controller)
        XCTAssertTrue(controller.keepAwake)
        XCTAssertEqual(controller.keepAwakeChosenMinutes, 60)

        hold.release()
        await reads[1].value
        XCTAssertTrue(controller.bluetooth)
        XCTAssertTrue(controller.keepAwake)
        controller.setKeepAwake(false)
    }

    @MainActor
    func testReadStartedBeforeAUserChangeDoesNotRestoreTheOldValue() async throws {
        let hold = ProbeHold()
        let controller = SystemController()
        defer { hold.release() }
        controller.darkMode = true
        controller.muteState = .allUnmuted
        let reads = controller.refresh(
            probes: [
                RefreshProbe(key: "darkMode") {
                    hold.wait()
                    return .darkMode(false)
                },
                RefreshProbe(key: "mute") {
                    hold.wait()
                    return .mute(.allMuted)
                },
            ]
        )
        controller.retireProbes(for: "darkMode")
        controller.retireProbes(for: "audio")
        controller.darkMode = true
        controller.muteState = .allUnmuted
        hold.release()
        for read in reads { await read.value }
        XCTAssertTrue(controller.darkMode)
        XCTAssertFalse(controller.muted)
    }

    @MainActor
    func testNotificationsDuringEditsAreCoalescedAndReadAfterRelease() async {
        for key in ["lowPower", "bluetooth", "darkMode"] {
            let controller = SystemController()
            XCTAssertTrue(controller.beginAction(key))
            controller.systemChanged([RefreshProbe(key: key) {
                XCTFail("A superseded notification ran")
                return .unreadable
            }])
            let published = expectation(description: key)
            let publisher: Published<Bool>.Publisher
            let finding: RefreshFinding
            switch key {
            case "lowPower":
                publisher = controller.$lowPowerMode
                finding = .lowPower(enabled: true, available: true)
            case "bluetooth":
                publisher = controller.$bluetooth
                finding = .bluetooth(true)
            default:
                publisher = controller.$darkMode
                finding = .darkMode(true)
            }
            let observation = publisher.dropFirst().sink { if $0 { published.fulfill() } }
            controller.systemChanged([RefreshProbe(key: key) { finding }])
            controller.finishAction(key, success: true, successMessage: "", failureMessage: "")
            await fulfillment(of: [published], timeout: 2)
            observation.cancel()
            XCTAssertTrue(controller.busyActions.isEmpty)
        }
    }

    @MainActor
    func testReadStartedAfterTheChangeStillApplies() async throws {
        let controller = SystemController()
        controller.darkMode = true
        controller.retireProbes(for: "darkMode")
        let reads = controller.refresh(probes: [RefreshProbe(key: "darkMode") { .darkMode(false) }])
        await reads[0].value
        XCTAssertFalse(controller.darkMode)
    }
}

final class ProbeHold: @unchecked Sendable {
    private let condition = NSCondition()
    private var released = false

    func wait() {
        condition.lock()
        while !released { condition.wait() }
        condition.unlock()
    }

    func release() {
        condition.lock()
        released = true
        condition.broadcast()
        condition.unlock()
    }
}
