import AppKit
import CoreAudio
import XCTest
@testable import Toggle

/// Stands in for CoreAudio: devices with one mute element per channel, the
/// listeners registered on them, and the failures the real API can return.
private final class SimulatedAudio: @unchecked Sendable {
    static let microphoneA = AudioDevice(id: 9001, name: "Mic A")
    static let microphoneB = AudioDevice(id: 9002, name: "Mic B")

    private let lock = NSRecursiveLock()
    private var defaultDevice: AudioDeviceID
    private var channels: [AudioDeviceID: [Bool]]
    private var log: [Bool] = []
    private var unreadableReads = 0
    private var failures: [AudioObjectPropertyElement: Int] = [:]
    private var listeners: [(object: AudioObjectID, address: AudioObjectPropertyAddress, block: AudioObjectPropertyListenerBlock)] = []
    private var afterRead: (@Sendable (AudioDeviceID) -> Void)?

    init(current: AudioDeviceID = microphoneA.id, channels: [AudioDeviceID: [Bool]]) {
        defaultDevice = current
        self.channels = channels
    }

    var writes: [Bool] { lock.withLock { log } }
    var current: AudioDeviceID { lock.withLock { defaultDevice } }

    func channels(of device: AudioDeviceID) -> [Bool] { lock.withLock { channels[device] ?? [] } }
    func setDefault(_ device: AudioDeviceID) { lock.withLock { defaultDevice = device } }
    func failNextReads(_ count: Int) { lock.withLock { unreadableReads = count } }
    func failListener(on channel: AudioObjectPropertyElement, times: Int) { lock.withLock { failures[channel] = times } }
    func onRead(_ action: (@Sendable (AudioDeviceID) -> Void)?) { lock.withLock { afterRead = action } }

    var access: AudioAccess {
        AudioAccess(
            devices: { [Self.microphoneA, Self.microphoneB] },
            current: { self.current },
            select: { device in
                self.setDefault(device)
                return true
            },
            muteState: { self.read($0) },
            setMuted: { target, device in
                self.lock.withLock {
                    self.log.append(target)
                    self.channels[device] = self.channels[device]?.map { _ in target }
                }
                return true
            }
        )
    }

    private func read(_ device: AudioDeviceID) -> AudioMuteState {
        let (state, action) = lock.withLock { () -> (AudioMuteState, (@Sendable (AudioDeviceID) -> Void)?) in
            if unreadableReads > 0 {
                unreadableReads -= 1
                return (.unavailable, afterRead)
            }
            let values = channels[device] ?? []
            let state = AudioOutput.readMute(addresses(device)) { values[Int($0.mElement) - 1] }
            return (state, afterRead)
        }
        action?(device)
        return state
    }

    private func addresses(_ device: AudioDeviceID) -> [AudioObjectPropertyAddress] {
        (channels[device] ?? []).indices.map {
            AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: kAudioObjectPropertyScopeInput,
                mElement: AudioObjectPropertyElement($0 + 1)
            )
        }
    }

    var listenerClient: AudioListenerClient {
        AudioListenerClient(
            currentDevice: { $0 == kAudioObjectPropertyScopeInput ? self.current : 0 },
            deviceAddresses: { device, scope in
                guard scope == kAudioObjectPropertyScopeInput else { return [] }
                return self.lock.withLock { self.addresses(device) }
            },
            add: { object, address, block in
                self.lock.withLock {
                    if let left = self.failures[address.mElement], left > 0,
                       address.mSelector == kAudioDevicePropertyMute {
                        self.failures[address.mElement] = left - 1
                        return false
                    }
                    self.listeners.append((object, address, block))
                    return true
                }
            },
            remove: { object, address, _ in
                self.lock.withLock {
                    self.listeners.removeAll {
                        $0.object == object && $0.address.mSelector == address.mSelector
                            && $0.address.mElement == address.mElement
                    }
                }
            }
        )
    }

    func listenerCount(on device: AudioObjectID) -> Int {
        lock.withLock { listeners.filter { $0.object == device }.count }
    }

    /// Changes one channel from outside the app. Only a registered listener hears it.
    func change(_ device: AudioDeviceID, channel: Int, to muted: Bool) {
        lock.withLock { channels[device]?[channel - 1] = muted }
        notify(device, kAudioDevicePropertyMute, element: AudioObjectPropertyElement(channel))
    }

    func notifyDeviceListChanged() {
        notify(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDevices, element: 0)
    }

    private func notify(
        _ object: AudioObjectID, _ selector: AudioObjectPropertySelector, element: AudioObjectPropertyElement
    ) {
        let matching = lock.withLock {
            listeners.filter {
                $0.object == object && $0.address.mSelector == selector && $0.address.mElement == element
            }
        }
        for listener in matching {
            var address = listener.address
            listener.block(1, &address)
        }
    }
}

@MainActor
final class AudioReliabilityTests: XCTestCase {
    private let micA = SimulatedAudio.microphoneA.id
    private let micB = SimulatedAudio.microphoneB.id

    private func makeDefaults() throws -> UserDefaults {
        let suite = "Toggle.AudioTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: LinkRunner.enabledKey)
        return defaults
    }

    private func makeController(_ audio: SimulatedAudio, defaults: UserDefaults) -> SystemController {
        let controller = SystemController(
            sessionDefaults: defaults, energy: EnergyMonitor(source: .inert, defaults: defaults)
        )
        controller.inputAudio = audio.access
        controller.outputAudio = audio.access
        return controller
    }

    private func wait(_ what: String, until condition: () -> Bool) async throws {
        for _ in 0..<400 where !condition() { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertTrue(condition(), what)
    }

    private func open(_ text: String, _ controller: SystemController, _ defaults: UserDefaults) async throws {
        let runner = LinkRunner(controller: controller, defaults: defaults, patienceNanoseconds: 2_000_000_000)
        await runner.run(try XCTUnwrap(URL(string: text)))
        XCTAssertTrue(controller.busyActions.isEmpty)
    }

    // MARK: - Device change during a selection

    func testDeviceChangeDuringSelectionNeverLeavesALiveMicrophoneMarkedMuted() async throws {
        let audio = SimulatedAudio(current: micB, channels: [micA: [true], micB: [false]])
        let controller = makeController(audio, defaults: try makeDefaults())
        let hold = ProbeHold()
        defer { hold.release() }
        let readA = expectation(description: "Selection read muted A")
        readA.assertForOverFulfill = false
        let micA = micA
        audio.onRead { device in
            guard device == micA else { return }
            readA.fulfill()
            hold.wait()
        }
        var indicated: [Bool] = []
        let watch = controller.$micMuteState.sink { indicated.append($0.muted) }
        defer { watch.cancel() }

        controller.selectAudioInputDevice(micA)
        await fulfillment(of: [readA], timeout: 2)
        audio.setDefault(micB)
        controller.refreshInput()
        try await Task.sleep(nanoseconds: 50_000_000)
        hold.release()

        try await wait("Selection finished") { controller.busyActions.isEmpty }
        try await wait("Live B is shown") { controller.audioInputID == self.micB }
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertFalse(controller.micMuted)
        XCTAssertEqual(controller.audioInputID, micB)
        XCTAssertFalse(indicated.contains(true), "The live microphone was shown as muted")
        XCTAssertEqual(controller.failures.map(\.message), ["Couldn’t switch audio input."])
    }

    /// The default is still A after the read, but A was unmuted meanwhile.
    func testMuteChangeDuringSelectionIsReadAgain() async throws {
        for output in [false, true] {
            let audio = SimulatedAudio(current: micB, channels: [micA: [true], micB: [false]])
            let controller = makeController(audio, defaults: try makeDefaults())
            let hold = ProbeHold()
            defer { hold.release() }
            let readA = expectation(description: "Selection read muted A")
            readA.assertForOverFulfill = false
            audio.onRead { _ in
                readA.fulfill()
                hold.wait()
            }
            if output { controller.selectAudioDevice(micA) } else { controller.selectAudioInputDevice(micA) }
            await fulfillment(of: [readA], timeout: 2)
            audio.change(micA, channel: 1, to: false)
            if output { controller.refreshOutput() } else { controller.refreshInput() }
            hold.release()

            try await wait("Selection finished") { controller.busyActions.isEmpty }
            XCTAssertEqual(output ? controller.muteState : controller.micMuteState, .allUnmuted)
            XCTAssertEqual(output ? controller.audioOutputID : controller.audioInputID, micA)
            XCTAssertTrue(controller.failures.isEmpty)
        }
    }

    // MARK: - Links keep the requested target

    func testUnmuteLinkFinishesAPartlyMutedDevice() async throws {
        for (link, input) in [("toggle://mute-mic", true), ("toggle://mute", false)] {
            let partly = [true, true, true, true, true, false]
            let audio = SimulatedAudio(channels: [micA: partly])
            let defaults = try makeDefaults()
            let controller = makeController(audio, defaults: defaults)

            try await open("\(link)/off", controller, defaults)
            XCTAssertEqual(audio.writes, [false])
            XCTAssertEqual(audio.channels(of: micA), Array(repeating: false, count: 6))
            XCTAssertEqual(input ? controller.micMuteState : controller.muteState, .allUnmuted)

            try await open("\(link)/off", controller, defaults)
            XCTAssertEqual(audio.writes, [false], "A confirmed match writes nothing")
            XCTAssertTrue(controller.failures.isEmpty)

            audio.change(micA, channel: 6, to: true)
            try await open("\(link)/on", controller, defaults)
            XCTAssertEqual(audio.writes, [false, true])
            XCTAssertEqual(audio.channels(of: micA), Array(repeating: true, count: 6))
        }
    }

    func testUnreadableInputNeverTurnsAnUnmuteLinkIntoAMute() async throws {
        for suffix in ["/off", "/on", ""] {
            let audio = SimulatedAudio(channels: [micA: Array(repeating: false, count: 6)])
            let defaults = try makeDefaults()
            let controller = makeController(audio, defaults: defaults)
            audio.failNextReads(1)

            try await open("toggle://mute-mic\(suffix)", controller, defaults)
            XCTAssertEqual(audio.writes, [], suffix)
            XCTAssertEqual(audio.channels(of: micA), Array(repeating: false, count: 6), suffix)
            XCTAssertEqual(controller.failures.map(\.message), ["Couldn’t read Mute Mic."], suffix)
            XCTAssertEqual(controller.failures.map(\.control), [.micMute], suffix)
        }
    }

    func testMutePlanCarriesTheTarget() throws {
        func plan(_ text: String, _ state: AudioMuteState?) throws -> LinkStep {
            let link = try XCTUnwrap(ToggleLink(url: try XCTUnwrap(URL(string: text))))
            return LinkStep.plan(link, isOn: state?.muted, muteState: state, airDropMode: "Off", timed: false)
        }
        for control in ["toggle://mute", "toggle://mute-mic"] {
            XCTAssertEqual(try plan("\(control)/off", .allUnmuted), .none)
            XCTAssertEqual(try plan("\(control)/on", .allMuted), .none)
            for state in [AudioMuteState.mixed, .unavailable, nil] {
                XCTAssertEqual(try plan("\(control)/off", state), .mute(false))
                XCTAssertEqual(try plan("\(control)/on", state), .mute(true))
            }
        }
    }

    func testPressOnUnreadableInputDoesNotGuess() async throws {
        let audio = SimulatedAudio(channels: [micA: [false]])
        let controller = makeController(audio, defaults: try makeDefaults())
        controller.refreshInput()
        try await wait("Input loaded") { controller.micMuteAvailable }
        controller.micMuteState = .unavailable
        controller.toggleMicMute()
        XCTAssertTrue(controller.busyActions.isEmpty)
        XCTAssertEqual(controller.failures.map(\.message), ["Input doesn’t support mute."])
        try await wait("State read again") { controller.micMuteState == .allUnmuted }
        XCTAssertEqual(audio.writes, [])
    }

    // MARK: - Listener registration

    private func makeMonitor(
        _ audio: SimulatedAudio, _ controller: SystemController, retry: UInt64
    ) -> AudioMonitor {
        AudioMonitor(client: audio.listenerClient, firstRetryNanoseconds: retry, handlers: AudioMonitor.Handlers(
            onOutput: {},
            onInput: { controller.refreshInput() },
            onInputCoverage: { controller.micMuteObserved = $0 }
        ))
    }

    func testMissedListenerIsRegisteredOnTheNextBindOfTheSameDevice() async throws {
        let audio = SimulatedAudio(channels: [micA: Array(repeating: true, count: 6)])
        audio.failListener(on: 6, times: 1)
        let controller = makeController(audio, defaults: try makeDefaults())
        let monitor = makeMonitor(audio, controller, retry: 60_000_000_000)
        defer { monitor.stop() }
        monitor.start()
        controller.refreshInput()
        try await wait("Mute read") { controller.micMuted }
        XCTAssertFalse(monitor.coversInput)
        XCTAssertFalse(controller.micMuteIndicated, "An unwatched channel cannot back the indicator")

        audio.notifyDeviceListChanged()
        try await wait("Every channel watched") { monitor.coversInput }
        XCTAssertEqual(audio.listenerCount(on: micA), 6, "Working listeners are not registered twice")
        try await wait("Indicator shown") { controller.micMuteIndicated }

        audio.change(micA, channel: 6, to: false)
        try await wait("Unmute noticed") { controller.micMuteState == .mixed }
        XCTAssertFalse(controller.micMuteIndicated)
    }

    func testMissedListenerIsRetriedWithoutAnyEventAndTheStateReadAgain() async throws {
        let audio = SimulatedAudio(channels: [micA: Array(repeating: true, count: 6)])
        audio.failListener(on: 6, times: 3)
        let controller = makeController(audio, defaults: try makeDefaults())
        let monitor = makeMonitor(audio, controller, retry: 5_000_000)
        monitor.start()
        controller.refreshInput()
        try await wait("Mute read") { controller.micMuted }
        audio.change(micA, channel: 6, to: false)
        try await wait("Every channel watched") { monitor.coversInput }
        try await wait("Missed unmute found") { controller.micMuteState == .mixed }

        monitor.stop()
        XCTAssertEqual(audio.listenerCount(on: micA), 0)
        XCTAssertEqual(audio.listenerCount(on: AudioObjectID(kAudioObjectSystemObject)), 0)
    }

    func testListenersFollowTheDefaultDevice() async throws {
        let audio = SimulatedAudio(channels: [micA: [true, true], micB: [false, false, false]])
        let controller = makeController(audio, defaults: try makeDefaults())
        let monitor = makeMonitor(audio, controller, retry: 60_000_000_000)
        defer { monitor.stop() }
        monitor.start()
        audio.setDefault(micB)
        audio.notifyDeviceListChanged()
        try await wait("B watched") { audio.listenerCount(on: self.micB) == 3 }
        XCTAssertEqual(audio.listenerCount(on: micA), 0)
        XCTAssertTrue(monitor.coversInput)
    }

    // MARK: - Ambiguous Focus records

    private func focus(_ records: String) -> FocusStatus? {
        FocusModeParser.parse(assertionsData: Data("{\"data\":[\(records)]}".utf8), modesData: nil)
    }

    private func record(_ mode: String) -> String {
        "{\"assertionDetails\":{\"assertionDetailsModeIdentifier\":\"\(mode)\"}}"
    }

    func testConflictingFocusRecordsHaveNoToggleTarget() throws {
        let dnd = record(FocusModeParser.defaultModeID)
        let sleep = record("com.apple.sleep.sleep-mode")
        for records in [
            "{\"storeAssertionRecords\":[\(dnd),\(sleep)]}",
            "{\"storeAssertionRecords\":[\(sleep),\(dnd)]}",
            "{\"storeAssertionRecords\":[\(dnd)]},{\"storeAssertionRecords\":[\(sleep)]}",
            "{\"storeAssertionRecords\":[\(dnd),{}]}",
            "{\"storeAssertionRecords\":[{\"assertionDetails\":7},\(dnd)]}",
        ] {
            let status = try XCTUnwrap(focus(records), records)
            XCTAssertTrue(status.isActive, records)
            XCTAssertNil(status.toggleTarget, records)
            XCTAssertNil(status.modeIdentifier, records)
        }
        let agreeing = try XCTUnwrap(focus("{\"storeAssertionRecords\":[\(dnd),\(dnd)]}"))
        XCTAssertEqual(agreeing.toggleTarget, "Do Not Disturb")
    }

    func testMalformedFocusRecordsAreUnreadableNotOff() throws {
        let dnd = record(FocusModeParser.defaultModeID)
        for value in ["\"broken\"", "{}", "7", "null", "[1]", "[\(dnd),\"broken\"]"] {
            XCTAssertNil(focus("{\"storeAssertionRecords\":\(value)}"), value)
            XCTAssertNil(focus("{\"storeAssertionRecords\":[\(dnd)]},{\"storeAssertionRecords\":\(value)}"), value)
        }
        for records in ["{\"storeInvalidationRecords\":[]}", "{\"storeAssertionRecords\":[]}"] {
            let off = try XCTUnwrap(focus(records))
            XCTAssertFalse(off.isActive)
            XCTAssertEqual(off.toggleTarget, "Do Not Disturb")
        }
    }
}
