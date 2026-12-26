import AppKit
import CoreAudio
import XCTest
@testable import Toggle

final class ControlsReliabilityTests: XCTestCase {
    func testLookupFailureCannotConfirmAProcessIsAbsent() {
        for status: Int32? in [nil, 0, 1, 2, 3] {
            for timedOut in [true, false] {
                for error: String? in [nil, "denied"] {
                    let result = CommandResult(
                        stdout: "", stderr: "", terminationStatus: status, launchError: error, timedOut: timedOut
                    )
                    XCTAssertEqual(SystemPreferences.processAbsent(result), status == 1 && !timedOut && error == nil)
                }
            }
        }
    }

    func testFailedNightShiftStatusIsNotOff() {
        XCTAssertNil(NightShift.enabled(status: [0, 0], succeeded: false))
        XCTAssertNil(NightShift.enabled(status: [1], succeeded: true))
        XCTAssertEqual(NightShift.enabled(status: [1, 0], succeeded: true), false)
        XCTAssertEqual(NightShift.enabled(status: [0, 1], succeeded: true), true)
    }

    func testUnknownAirDropPreferencesCannotBecomeOffSnapshots() {
        let domain = "Toggle.AirDropTests.\(UUID().uuidString)"
        let key = "DiscoverableMode" as CFString
        defer {
            CFPreferencesSetAppValue(key, nil, domain as CFString)
            CFPreferencesAppSynchronize(domain as CFString)
        }
        XCTAssertEqual(SystemPreferences.readAirDrop(domain: domain), "Off")
        for mode in SystemController.airDropModes {
            CFPreferencesSetAppValue(key, mode as CFString, domain as CFString)
            XCTAssertEqual(SystemPreferences.readAirDrop(domain: domain), mode)
        }
        for invalid in ["Unknown" as NSString, NSNumber(value: 0)] as [NSObject] {
            CFPreferencesSetAppValue(key, invalid, domain as CFString)
            XCTAssertNil(SystemPreferences.readAirDrop(domain: domain))
        }
    }

    func testMalformedPreferencesAreNotTreatedAsVerifiedState() throws {
        let domain = "Toggle.Preferences.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let key = "CreateDesktop"
        for value: Any in ["invalid", 2, [false]] {
            defaults.set(value, forKey: key)
            XCTAssertNil(SystemPreferences.readBool(domain: domain, key: key, defaultValue: true))
        }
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

    func testMuteRequiresCompleteChannelCoverageAndReadback() {
        XCTAssertEqual(AudioOutput.muteElements(channelCount: { 6 }, settable: { $0 == 0 }), [0])
        XCTAssertEqual(AudioOutput.muteElements(channelCount: { 0 }, settable: { _ in false }), [])
        XCTAssertEqual(AudioOutput.muteElements(channelCount: { 6 }, settable: { (1...5).contains($0) }), [])
        let elements = AudioOutput.muteElements(channelCount: { 6 }, settable: { $0 != 0 })
        XCTAssertEqual(elements, [1, 2, 3, 4, 5, 6])
        let addresses = elements.map {
            AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute, mScope: kAudioObjectPropertyScopeInput, mElement: $0
            )
        }
        XCTAssertEqual(AudioOutput.readMute(addresses) { $0.mElement == 5 ? nil : true }, .unavailable)
        XCTAssertEqual(AudioOutput.readMute([]) { _ in true }, .unavailable)
        let mixed = AudioOutput.readMute(addresses) { $0.mElement < 6 }
        XCTAssertFalse(mixed.muted)
        XCTAssertFalse(mixed.confirms(true))
        XCTAssertFalse(mixed.confirms(false))
        XCTAssertTrue(AudioOutput.readMute(addresses) { _ in true }.confirms(true))
        XCTAssertTrue(AudioOutput.readMute(addresses) { _ in false }.confirms(false))
    }

    func testFocusTargetsOnlyTheKnownModeAndRequiresVerifiedTransition() {
        let off = FocusStatus(isActive: false, modeIdentifier: nil, modeName: nil)
        let work = FocusStatus(isActive: true, modeIdentifier: "work", modeName: "Work")
        let dnd = FocusStatus(isActive: true, modeIdentifier: FocusModeParser.defaultModeID, modeName: "Do Not Disturb")
        XCTAssertEqual(off.toggleTarget, "Do Not Disturb")
        XCTAssertEqual(work.toggleTarget, "Work")
        XCTAssertNil(FocusStatus(isActive: true, modeIdentifier: "work", modeName: nil).toggleTarget)
        XCTAssertNil(FocusStatus(isActive: true, modeIdentifier: "work", modeName: "Do Not Disturb").toggleTarget)
        XCTAssertFalse(work.confirmsToggle(to: dnd))
        XCTAssertFalse(work.confirmsToggle(to: nil))
        XCTAssertFalse(off.confirmsToggle(to: work))
        XCTAssertTrue(off.confirmsToggle(to: dnd))
        XCTAssertTrue(work.confirmsToggle(to: off))
    }

    @MainActor
    func testNewestReadWinsAcrossFullAndTargetedRefreshes() async throws {
        for (firstFull, secondFull) in [(false, false), (true, false), (false, true), (true, true)] {
            let controller = SystemController()
            let hold = ProbeHold()
            defer { hold.release() }
            let old = [RefreshProbe(key: "micMute") {
                hold.wait()
                return .micMute(.allUnmuted)
            }]
            let new = [RefreshProbe(key: "micMute") { .micMute(.allMuted) }]
            let first = firstFull ? controller.refresh(probes: old) : controller.refreshTargeted(old)
            let second = secondFull ? controller.refresh(probes: new) : controller.refreshTargeted(new)
            await second[0].value
            XCTAssertTrue(controller.micMuted)
            hold.release()
            await first[0].value
            XCTAssertTrue(controller.micMuted)
            let removed = controller.refreshTargeted([RefreshProbe(key: "micMute") { .micMute(.unavailable) }])
            await removed[0].value
            XCTAssertFalse(controller.micMuted)
            XCTAssertNil(ToggleActions.isOn(.micMute, controller: controller))
        }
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
                    current: 10
                )
            },
            RefreshProbe(key: "micMute") { .micMute(.allMuted) },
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
    func testKeepAwakeRequiresBothAssertionsAndReleasesPartialAcquisition() throws {
        let domain = "Toggle.PowerTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let controller = SystemController(sessionDefaults: defaults)
        XCTAssertEqual(controller.keepAwakeMode, .both)
        var requested: [String] = []
        var released: [UInt32] = []
        controller.powerClient = PowerAssertionClient(
            acquire: { type, _ in
                requested.append(type)
                return requested.count == 1 ? 42 : nil
            },
            release: { released.append($0) }
        )
        controller.setKeepAwake(true, minutes: 30)
        XCTAssertEqual(requested, KeepAwakeMode.systemSleep.assertionTypes + KeepAwakeMode.displaySleep.assertionTypes)
        XCTAssertEqual(released, [42])
        XCTAssertFalse(controller.keepAwake)
        XCTAssertNil(controller.keepAwakeUntil)
        XCTAssertTrue(controller.hasFailure(.keepAwake))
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

        controller.micMuteState = .allMuted
        controller.refreshTargeted([
            RefreshProbe(key: "micMute") {
                hold.wait()
                return .micMute(.allUnmuted)
            },
        ])
        controller.retireProbes(for: "audioInput")
        hold.release()
        try await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertTrue(controller.micMuted)
    }
}
