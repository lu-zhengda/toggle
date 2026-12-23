import AppKit
import CoreAudio
import XCTest
@testable import Toggle

final class ControlsReliabilityTests: XCTestCase {
    func testPreferenceValueHandlesModernDefaultsMissingKeyStderr() {
        let missingKey = CommandResult(
            stdout: "",
            stderr: "Error: Could not find key 'CreateDesktop' in domain 'com.apple.finder'.\n",
            terminationStatus: 1,
            launchError: nil,
            timedOut: false
        )
        XCTAssertEqual(SessionEffects.preferenceValue(.hideDesktopIcons, from: missingKey), false)
        XCTAssertEqual(SessionEffects.preferenceValue(.hiddenFiles, from: missingKey), false)
        XCTAssertEqual(SessionEffects.preferenceValue(.darkMode, from: missingKey), false)

        let legacyMissing = CommandResult(
            stdout: "",
            stderr: "The domain/default pair of (com.apple.finder, CreateDesktop) does not exist\n",
            terminationStatus: 1,
            launchError: nil,
            timedOut: false
        )
        XCTAssertEqual(SessionEffects.preferenceValue(.hideDesktopIcons, from: legacyMissing), false)
    }

    func testAutomationDeniedErrorClassification() {
        let deniedByCode = CommandResult(
            stdout: "",
            stderr: "execution error: Not authorized to send Apple events to Finder. (-1743)",
            terminationStatus: 1,
            launchError: nil,
            timedOut: false
        )
        XCTAssertTrue(deniedByCode.isAutomationDenied)

        let genericFailure = CommandResult(
            stdout: "",
            stderr: "Finder got an error: Disk is busy.",
            terminationStatus: 1,
            launchError: nil,
            timedOut: false
        )
        XCTAssertFalse(genericFailure.isAutomationDenied)

        let succeeded = CommandResult(
            stdout: "ok",
            stderr: "-1743",
            terminationStatus: 0,
            launchError: nil,
            timedOut: false
        )
        XCTAssertFalse(succeeded.isAutomationDenied)
    }

    func testFocusModeParserHandlesOffDefaultCustomAndInvalidPayloads() throws {
        let offData = Data("""
        {"data":[{"storeInvalidationRecords":[]}]}
        """.utf8)
        let off = try XCTUnwrap(FocusModeParser.parse(assertionsData: offData, modesData: nil))
        XCTAssertFalse(off.isActive)
        XCTAssertNil(off.subtitle)

        let modesData = Data("""
        {
          "data": [{
            "modeConfigurations": {
              "com.apple.donotdisturb.mode.default": { "mode": { "name": "Do Not Disturb" } },
              "com.apple.focus.work": { "mode": { "name": "Work" } }
            }
          }]
        }
        """.utf8)

        let dndData = Data("""
        {
          "data": [{
            "storeAssertionRecords": [{
              "assertionDetails": {
                "assertionDetailsModeIdentifier": "com.apple.donotdisturb.mode.default"
              }
            }]
          }]
        }
        """.utf8)
        let dnd = try XCTUnwrap(FocusModeParser.parse(assertionsData: dndData, modesData: modesData))
        XCTAssertTrue(dnd.isActive)
        XCTAssertEqual(dnd.modeName, "Do Not Disturb")
        XCTAssertNil(dnd.subtitle)

        let workData = Data("""
        {
          "data": [{
            "storeAssertionRecords": [{
              "assertionDetails": {
                "assertionDetailsModeIdentifier": "com.apple.focus.work"
              }
            }]
          }]
        }
        """.utf8)
        let work = try XCTUnwrap(FocusModeParser.parse(assertionsData: workData, modesData: modesData))
        XCTAssertTrue(work.isActive)
        XCTAssertEqual(work.modeName, "Work")
        XCTAssertEqual(work.subtitle, "Work")

        let fallbackSleepData = Data("""
        {
          "data": [{
            "storeAssertionRecords": [{
              "assertionDetails": {
                "assertionDetailsModeIdentifier": "com.apple.sleep.sleep-mode"
              }
            }]
          }]
        }
        """.utf8)
        let sleep = try XCTUnwrap(FocusModeParser.parse(assertionsData: fallbackSleepData, modesData: nil))
        XCTAssertTrue(sleep.isActive)
        XCTAssertEqual(sleep.subtitle, "Sleep")

        XCTAssertNil(FocusModeParser.parse(assertionsData: Data("not json".utf8), modesData: nil))
    }

    func testMicMuteActionGateAndProbeEpoch() {
        XCTAssertFalse(ActionGate.accepts("micMute", while: ["audioInput"]))
        XCTAssertFalse(ActionGate.accepts("audioInput", while: ["bluetooth"]))
        XCTAssertTrue(ActionGate.accepts("micMute", while: ["darkMode", "wifi"]))
        XCTAssertEqual(ToggleID.control(for: "audioInput"), .micMute)
        XCTAssertEqual(ToggleID.control(for: "micMute"), .micMute)

        var epoch = ProbeEpoch()
        let inputCapture = epoch.captured("audioInput")
        let micCapture = epoch.captured("micMute")
        epoch.invalidate(ProbeEpoch.keysRetired(byAction: "audioInput"))
        XCTAssertFalse(epoch.accepts(key: "audioInput", captured: inputCapture))
        XCTAssertFalse(epoch.accepts(key: "micMute", captured: micCapture))
    }

    func testAudioRestoredVolumeFallbackClampsSensibly() {
        XCTAssertEqual(AudioOutput.restoredVolume(saved: nil), 0.75, accuracy: 0.001)
        XCTAssertEqual(AudioOutput.restoredVolume(saved: 0), 0.75, accuracy: 0.001)
        XCTAssertEqual(AudioOutput.restoredVolume(saved: 0.62), 0.62, accuracy: 0.001)
        XCTAssertEqual(AudioOutput.restoredVolume(saved: 1.5), 1.0, accuracy: 0.001)
        XCTAssertEqual(AudioOutput.restoredVolume(saved: 0.02), 0.05, accuracy: 0.001)
    }

    @MainActor
    func testMicMuteAndFocusLiveStateIntegration() async throws {
        let controller = SystemController()
        controller.refreshTargeted([
            RefreshProbe(key: "audioInput") {
                .audioInput(
                    devices: [
                        AudioDevice(id: 10, name: "Studio Mic"),
                        AudioDevice(id: 20, name: "USB Mic"),
                    ],
                    current: 10,
                    muteSupported: true
                )
            },
            RefreshProbe(key: "micMute") { .micMuted(true) },
            RefreshProbe(key: "doNotDisturb") {
                .focus(FocusStatus(isActive: true, modeIdentifier: "com.apple.focus.work", modeName: "Work"))
            },
        ])
        for _ in 0..<100 where !(controller.micMuted && controller.doNotDisturbActive == true && controller.audioInputID == 10) {
            try await Task.sleep(nanoseconds: 5_000_000)
        }

        XCTAssertTrue(controller.micMuteAvailable)
        XCTAssertEqual(ToggleActions.isOn(.micMute, controller: controller), true)
        XCTAssertEqual(ToggleActions.subtitle(.micMute, controller: controller), "Studio Mic")
        XCTAssertEqual(ToggleActions.accessibilityValue(.micMute, controller: controller), "Muted, Studio Mic")
        let options = ToggleActions.options(for: .micMute, controller: controller, menuMinutes: [])
        XCTAssertEqual(options.map(\.id), ["10", "20", DeviceMenu.soundSettingsID])
        XCTAssertEqual(options.first { $0.isSelected }?.id, "10")

        XCTAssertEqual(ToggleActions.isOn(.doNotDisturb, controller: controller), true)
        XCTAssertEqual(ToggleActions.subtitle(.doNotDisturb, controller: controller), "Work")
        XCTAssertEqual(ToggleActions.accessibilityValue(.doNotDisturb, controller: controller), "On, Work")

        controller.refreshTargeted([
            RefreshProbe(key: "doNotDisturb") { .focus(nil) },
        ])
        for _ in 0..<100 where controller.doNotDisturbActive != nil {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertNil(ToggleActions.isOn(.doNotDisturb, controller: controller))
        XCTAssertEqual(ToggleActions.accessibilityValue(.doNotDisturb, controller: controller), "Action")
    }

    @MainActor
    func testKeepAwakeReconcilesExpiredDeadlineAfterSleepOrClockJump() {
        _ = NSApplication.shared
        let controller = SystemController()
        defer { controller.setKeepAwake(false) }

        controller.setKeepAwake(true, minutes: 30)
        XCTAssertTrue(controller.keepAwake)
        let deadline = controller.keepAwakeUntil
        XCTAssertNotNil(deadline)

        controller.reconcileKeepAwakeDeadline(now: Date().addingTimeInterval(10 * 60))
        XCTAssertTrue(controller.keepAwake)

        controller.reconcileKeepAwakeDeadline(now: Date().addingTimeInterval(35 * 60))
        XCTAssertFalse(controller.keepAwake)
        XCTAssertNil(controller.keepAwakeUntil)
    }

    @MainActor
    func testTargetedRefreshRespectsRetiredProbes() async throws {
        let hold = ProbeHold()
        let controller = SystemController()
        defer { hold.release() }

        controller.micMuted = true
        controller.refreshTargeted([
            RefreshProbe(key: "micMute") {
                hold.wait()
                return .micMuted(false)
            },
        ])
        controller.retireProbes(for: "audioInput")
        hold.release()
        try await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertTrue(controller.micMuted)
    }
}
