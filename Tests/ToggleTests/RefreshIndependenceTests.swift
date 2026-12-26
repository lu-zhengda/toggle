import XCTest
@testable import Toggle

final class RefreshIndependenceTests: XCTestCase {
    @MainActor
    func testTimedOutProbeDoesNotKeepItsControllerAlive() async throws {
        let hold = ProbeHold()
        defer { hold.release() }
        weak var released: SystemController?
        do {
            let controller = SystemController()
            released = controller
            controller.refresh(probes: [
                RefreshProbe(key: "darkMode") { hold.wait(); return .darkMode(true) },
            ], timeoutNanoseconds: 1)
            for _ in 0..<100 where !controller.hasLoadedState {
                try await Task.sleep(nanoseconds: 5_000_000)
            }
            XCTAssertTrue(controller.hasLoadedState)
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
        XCTAssertTrue(controller.canPerform(.keepAwake))

        let option = DropdownOption(id: "60", title: "1 hour", isSelected: false)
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

    @MainActor
    func testReadStartedBeforeAUserChangeDoesNotRestoreTheOldValue() async throws {
        let hold = ProbeHold()
        let controller = SystemController()
        defer { hold.release() }
        controller.darkMode = true
        controller.muteState = .allUnmuted
        controller.refresh(
            probes: [
                RefreshProbe(key: "darkMode") {
                    hold.wait()
                    return .darkMode(false)
                },
                RefreshProbe(key: "mute") {
                    hold.wait()
                    return .mute(.allMuted)
                },
            ],
            timeoutNanoseconds: 1_000_000_000
        )
        controller.retireProbes(for: "darkMode")
        controller.retireProbes(for: "audio")
        controller.darkMode = true
        controller.muteState = .allUnmuted
        hold.release()
        for _ in 0..<50 where !controller.hasLoadedState {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(controller.hasLoadedState)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertTrue(controller.darkMode)
        XCTAssertFalse(controller.muted)
    }

    func testActionEndRetiresOverlappingReads() throws {
        let source = try String(contentsOf: controllerSource(), encoding: .utf8)
        XCTAssertTrue(source.contains("func retireProbes(for key: String)"))
        XCTAssertTrue(source.contains("self.retireProbes(for: \"lowPower\")"))
        XCTAssertTrue(source.contains("self.retireProbes(for: \"bluetooth\")"))
        let lowPower = source.range(of: "self.lowPowerMode = actual")
        let retire = source.range(of: "self.retireProbes(for: \"lowPower\")")
        let clear = source.range(of: "self.busyActions.remove(\"lowPower\")")
        guard let lowPower, let retire, let clear else {
            XCTFail("low power completion should retire probes before clearing busy")
            return
        }
        XCTAssertLessThan(lowPower.lowerBound, retire.lowerBound)
        XCTAssertLessThan(retire.lowerBound, clear.lowerBound)
    }

    @MainActor
    func testReadStartedAfterTheChangeStillApplies() async throws {
        let controller = SystemController()
        controller.darkMode = true
        controller.retireProbes(for: "darkMode")
        controller.refresh(
            probes: [RefreshProbe(key: "darkMode") { .darkMode(false) }],
            timeoutNanoseconds: 1_000_000_000
        )
        for _ in 0..<50 where controller.darkMode {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertFalse(controller.darkMode)
    }
}

private func controllerSource() throws -> URL {
    var url = URL(fileURLWithPath: #filePath)
    while url.path != "/" {
        let candidate = url.appendingPathComponent("Sources/Toggle/SystemController.swift")
        if FileManager.default.fileExists(atPath: candidate.path) {
            return candidate
        }
        url.deleteLastPathComponent()
    }
    struct MissingController: Error {}
    throw MissingController()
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
