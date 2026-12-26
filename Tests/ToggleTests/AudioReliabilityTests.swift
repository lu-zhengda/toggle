import AppKit
import CoreAudio
import XCTest
@testable import Toggle

/// Stands in for CoreAudio: devices with one mute element per channel, the
/// listeners registered on them, and the failures the real API can return.
private final class SimulatedAudio: @unchecked Sendable {
    static let microphoneA = AudioDevice(id: 9001, name: "Mic A")
    static let microphoneB = AudioDevice(id: 9002, name: "Mic B")
    static let speaker: AudioDeviceID = 9101

    private let lock = NSRecursiveLock()
    private var defaultDevice: AudioDeviceID
    private var channels: [AudioDeviceID: [Bool]]
    private var log: [Bool] = []
    private var unreadableReads = 0
    private var failures: [AudioObjectPropertyElement: Int] = [:]
    private var listeners: [(object: AudioObjectID, address: AudioObjectPropertyAddress, block: AudioObjectPropertyListenerBlock)] = []
    private var afterRead: (@Sendable (AudioDeviceID) -> Void)?
    private var tried: [Write] = []
    private var rejected: Set<Int> = []
    private var beforeWriting: (@Sendable () -> Void)?
    private var afterWrite: (@Sendable (Write) -> Void)?

    struct Write: Equatable {
        let device: AudioDeviceID
        let channel: Int
    }

    init(current: AudioDeviceID = microphoneA.id, channels: [AudioDeviceID: [Bool]]) {
        defaultDevice = current
        self.channels = channels
    }

    /// One value per request, and every channel those requests tried.
    var writes: [Bool] { lock.withLock { log } }
    var channelWrites: [Write] { lock.withLock { tried } }
    var current: AudioDeviceID { lock.withLock { defaultDevice } }

    func channels(of device: AudioDeviceID) -> [Bool] { lock.withLock { channels[device] ?? [] } }
    func setDefault(_ device: AudioDeviceID) { lock.withLock { defaultDevice = device } }
    func failNextReads(_ count: Int) { lock.withLock { unreadableReads = count } }
    func failListener(on channel: AudioObjectPropertyElement, times: Int) { lock.withLock { failures[channel] = times } }
    func onRead(_ action: (@Sendable (AudioDeviceID) -> Void)?) { lock.withLock { afterRead = action } }
    func rejectWrites(to channels: Set<Int>) { lock.withLock { rejected = channels } }
    func beforeWrites(_ action: @escaping @Sendable () -> Void) { lock.withLock { beforeWriting = action } }
    func onWrite(_ action: @escaping @Sendable (Write) -> Void) { lock.withLock { afterWrite = action } }

    var access: AudioAccess {
        AudioAccess(
            devices: { [Self.microphoneA, Self.microphoneB] },
            current: { self.current },
            select: { device in
                self.setDefault(device)
                return true
            },
            muteState: { self.read($0) },
            setMuted: { self.write($0, to: $1) }
        )
    }

    /// Runs the app's own channel loop against the simulated devices.
    private func write(_ target: Bool, to device: AudioDeviceID) -> MuteWrite {
        let (targets, before) = lock.withLock {
            log.append(target)
            return (addresses(device), beforeWriting)
        }
        before?()
        return AudioOutput.writeMute(targets, isDefault: { device == self.current }, write: { address in
            let write = Write(device: device, channel: Int(address.mElement))
            let (accepted, after) = self.lock.withLock {
                self.tried.append(write)
                let accepted = !self.rejected.contains(write.channel)
                if accepted { self.channels[device]?[write.channel - 1] = target }
                return (accepted, self.afterWrite)
            }
            after?(write)
            return accepted
        })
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
            currentDevice: { $0 == kAudioObjectPropertyScopeInput ? self.current : Self.speaker },
            deviceAddresses: { device, scope in
                guard scope == kAudioObjectPropertyScopeInput else {
                    return [AudioObjectPropertyAddress(
                        mSelector: kAudioDevicePropertyStreamConfiguration, mScope: scope, mElement: 0
                    )]
                }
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

    func notifyOutputLayoutChanged() {
        notify(Self.speaker, kAudioDevicePropertyStreamConfiguration, element: 0)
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

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func next() -> Int {
        lock.withLock {
            count += 1
            return count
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

    func testFreshMuteReadPairsTheDeviceWithItsOwnState() async throws {
        for input in [true, false] {
            let audio = SimulatedAudio(channels: [micA: [false], micB: [true]])
            let controller = makeController(audio, defaults: try makeDefaults())
            let next = micB
            audio.onRead { _ in audio.setDefault(next) }
            defer { audio.onRead(nil) }
            let result = await controller.fresh(input ? .micMute : .mute)
            XCTAssertEqual(result, .current)
            XCTAssertEqual(input ? controller.audioInputID : controller.audioOutputID, next)
            XCTAssertTrue(input ? controller.micMuted : controller.muted)
            XCTAssertTrue(audio.writes.isEmpty)
        }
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

    /// Runs a link while the default moves from A to B during one of its reads:
    /// the one before planning (1) or the one before writing (2).
    private func open(
        _ link: String, _ audio: SimulatedAudio, movingDuringRead moving: Int
    ) async throws -> SystemController {
        let defaults = try makeDefaults()
        let controller = makeController(audio, defaults: defaults)
        let reads = Counter()
        let micB = micB
        audio.onRead { _ in
            if reads.next() == moving { audio.setDefault(micB) }
        }
        try await open(link, controller, defaults)
        audio.onRead(nil)
        return controller
    }

    func testLinksFollowTheDefaultDeviceInsteadOfWritingToThePreviousOne() async throws {
        for (link, input) in [("toggle://mute-mic", true), ("toggle://mute", false)] {
            for target in [false, true] {
                for moving in [1, 2] {
                    let label = "\(link) \(target) read \(moving)"
                    let audio = SimulatedAudio(channels: [micA: [!target, !target], micB: [!target]])
                    let controller = try await open("\(link)/\(target ? "on" : "off")", audio, movingDuringRead: moving)
                    XCTAssertEqual(audio.channels(of: micA), [!target, !target], label)
                    XCTAssertEqual(audio.channels(of: micB), [target], label)
                    XCTAssertEqual(audio.writes, [target], label)
                    XCTAssertTrue(controller.failures.isEmpty, label)
                    try await wait(label) {
                        (input ? controller.audioInputID : controller.audioOutputID) == self.micB
                            && (input ? controller.micMuteState : controller.muteState).confirms(target)
                    }
                }
            }
        }
    }

    /// The default moves from A to B right after one channel of A was tried.
    /// Whether or not A accepted it, B must keep its own state.
    func testDeviceChangeBetweenChannelWritesStopsAndNeverReachesTheNextDevice() async throws {
        let controls = [
            ("toggle://mute-mic", "Input changed before Mute Mic finished.", ToggleID.micMute),
            ("toggle://mute", "Output changed before Mute finished.", ToggleID.mute),
        ]
        for (link, message, control) in controls {
            for target in [false, true] {
                for moving in [1, 3, 6] {
                    for rejected in [[], [1], [2]] as [Set<Int>] {
                        let label = "\(link) \(target) after channel \(moving), rejecting \(rejected)"
                        let start = Array(repeating: !target, count: 6)
                        let audio = SimulatedAudio(channels: [micA: start, micB: start])
                        audio.rejectWrites(to: rejected)
                        let (micA, micB) = (micA, micB)
                        audio.onWrite { write in
                            if write == .init(device: micA, channel: moving) { audio.setDefault(micB) }
                        }
                        let defaults = try makeDefaults()
                        let controller = makeController(audio, defaults: defaults)
                        try await open("\(link)/\(target ? "on" : "off")", controller, defaults)

                        XCTAssertEqual(audio.writes, [target], label)
                        XCTAssertEqual(
                            audio.channelWrites, (1...moving).map { .init(device: micA, channel: $0) }, label
                        )
                        let expected = (1...6).map { $0 <= moving && !rejected.contains($0) ? target : !target }
                        XCTAssertEqual(audio.channels(of: micA), expected, label)
                        XCTAssertEqual(audio.channels(of: micB), start, label)
                        XCTAssertEqual(controller.failures.map(\.message), [message], label)
                        XCTAssertEqual(controller.failures.map(\.control), [control], label)
                        try await wait(label) {
                            let input = control == .micMute
                            return (input ? controller.audioInputID : controller.audioOutputID) == micB
                                && (input ? controller.micMuteState : controller.muteState).confirms(!target)
                        }
                    }
                }
            }
        }
    }

    /// Nothing on A was tried yet, so the link still applies to the new default.
    func testDeviceChangeBeforeTheFirstChannelWriteFollowsTheNewDevice() async throws {
        for link in ["toggle://mute-mic", "toggle://mute"] {
            let muted = Array(repeating: true, count: 6)
            let audio = SimulatedAudio(channels: [micA: muted, micB: muted])
            let (micA, micB) = (micA, micB)
            audio.beforeWrites { audio.setDefault(micB) }
            let defaults = try makeDefaults()
            let controller = makeController(audio, defaults: defaults)
            try await open("\(link)/off", controller, defaults)
            XCTAssertEqual(audio.channels(of: micA), muted, link)
            XCTAssertEqual(audio.channels(of: micB), Array(repeating: false, count: 6), link)
            XCTAssertEqual(audio.channelWrites, (1...6).map { .init(device: micB, channel: $0) }, link)
            XCTAssertTrue(controller.failures.isEmpty, link)
        }
    }

    func testRejectedChannelIsReportedWithoutADeviceChange() async throws {
        let audio = SimulatedAudio(channels: [micA: [true, true, true]])
        audio.rejectWrites(to: [2])
        let defaults = try makeDefaults()
        let controller = makeController(audio, defaults: defaults)
        try await open("toggle://mute-mic/off", controller, defaults)
        XCTAssertEqual(audio.writes, [false])
        XCTAssertEqual(audio.channels(of: micA), [false, true, false])
        XCTAssertEqual(controller.failures.map(\.message), ["Couldn’t change Mute Mic."])
    }

    /// A already matches, so a value read from it must not end the link early.
    func testUnmuteLinkIsNotSkippedBecauseThePreviousDeviceWasUnmuted() async throws {
        let audio = SimulatedAudio(channels: [micA: [false], micB: [true]])
        _ = try await open("toggle://mute-mic/off", audio, movingDuringRead: 1)
        XCTAssertEqual(audio.channels(of: micB), [false])
        XCTAssertEqual(audio.writes, [false])
    }

    /// A press was made for the device on screen, not for the one that replaced it.
    func testPressWritesToNeitherDeviceWhenTheDefaultMoves() async throws {
        let audio = SimulatedAudio(channels: [micA: [true], micB: [true]])
        let controller = makeController(audio, defaults: try makeDefaults())
        controller.refreshInput()
        try await wait("Input loaded") { controller.micMuteAvailable && controller.micMuted }
        let micB = micB
        audio.onRead { _ in audio.setDefault(micB) }
        controller.toggleMicMute()
        try await wait("Press finished") { controller.busyActions.isEmpty }
        XCTAssertEqual(audio.writes, [])
        XCTAssertEqual(controller.failures.map(\.control), [.micMute])
        try await wait("B is shown") { controller.audioInputID == micB && controller.micMuted }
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

    func testMicIndicatorRequiresAnActiveListenerEvenAcrossStop() async throws {
        let audio = SimulatedAudio(channels: [micA: [true, true]])
        let controller = makeController(audio, defaults: try makeDefaults())
        controller.refreshInput()
        try await wait("Unobserved read completed") { controller.micMuted }
        XCTAssertFalse(controller.micMuteIndicated)
        let monitor = makeMonitor(audio, controller, retry: 60_000_000_000)
        monitor.start()
        try await wait("Observed mute") { controller.micMuteIndicated }
        monitor.stop()
        XCTAssertFalse(controller.micMuteIndicated)
        controller.refreshInput()
        try await wait("Input loaded") { controller.micMuteAvailable }
        XCTAssertFalse(controller.micMuteIndicated)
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

    /// Only the output reports a change, yet the bind it causes also restores the
    /// input listener. What that listener missed has to be read, and the
    /// indicator has to wait for it.
    func testOutputEventThatRestoresAnInputListenerReadsTheInputAgain() async throws {
        for unmutedWhileUnwatched in [true, false] {
            let audio = SimulatedAudio(channels: [micA: Array(repeating: true, count: 6)])
            audio.failListener(on: 6, times: 2)
            let controller = makeController(audio, defaults: try makeDefaults())
            let monitor = makeMonitor(audio, controller, retry: 60_000_000_000)
            defer { monitor.stop() }
            monitor.start()
            monitor.recheck()
            controller.refreshInput()
            try await wait("Mute read") { controller.micMuted }
            try await Task.sleep(nanoseconds: 50_000_000)
            XCTAssertFalse(monitor.coversInput)
            if unmutedWhileUnwatched { audio.change(micA, channel: 6, to: false) }

            let hold = ProbeHold()
            defer { hold.release() }
            audio.onRead { _ in hold.wait() }
            var indicated = false
            let watch = controller.objectWillChange.sink { _ in
                indicated = indicated || controller.micMuteIndicated
            }
            defer { watch.cancel() }
            audio.notifyOutputLayoutChanged()
            try await wait("Every channel watched") { monitor.coversInput }
            try await Task.sleep(nanoseconds: 50_000_000)
            XCTAssertFalse(controller.micMuteIndicated, "Shown before the input was read again")

            hold.release()
            if unmutedWhileUnwatched {
                try await wait("Missed unmute found") { controller.micMuteState == .mixed }
                XCTAssertFalse(controller.micMuteIndicated)
                XCTAssertFalse(indicated, "The live microphone was shown as muted")
            } else {
                try await wait("Confirmed mute shown") { controller.micMuteIndicated }
            }
        }
    }

    func testRetryKeepsTheIndicatorHiddenUntilTheInputIsReadAgain() async throws {
        let audio = SimulatedAudio(channels: [micA: Array(repeating: true, count: 6)])
        audio.failListener(on: 6, times: 1)
        let controller = makeController(audio, defaults: try makeDefaults())
        controller.refreshInput()
        try await wait("Mute read") { controller.micMuted }
        let hold = ProbeHold()
        defer { hold.release() }
        audio.onRead { _ in hold.wait() }
        let monitor = makeMonitor(audio, controller, retry: 5_000_000)
        defer { monitor.stop() }
        monitor.start()
        XCTAssertFalse(monitor.coversInput)
        try await wait("Every channel watched") { monitor.coversInput }
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(controller.micMuted)
        XCTAssertFalse(controller.micMuteIndicated, "Shown before the input was read again")
        hold.release()
        try await wait("Confirmed mute shown") { controller.micMuteIndicated }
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

    func testConflictingFocusNamesHaveNoToggleTargetInAnyOrder() throws {
        func status(_ mode: String, _ names: [String]) throws -> FocusStatus {
            let configs = names.map { "{\"modeConfigurations\":{\"\(mode)\":{\"mode\":{\"name\":\"\($0)\"}}}}" }
            let assertions = "{\"data\":[{\"storeAssertionRecords\":[\(record(mode))]}]}"
            return try XCTUnwrap(FocusModeParser.parse(
                assertionsData: Data(assertions.utf8),
                modesData: Data("{\"data\":[\(configs.joined(separator: ","))]}".utf8)
            ))
        }
        let work = "com.apple.focus.work"
        for mode in [FocusModeParser.defaultModeID, "com.apple.sleep.sleep-mode", work] {
            for names in [
                ["Do Not Disturb", "Sleep"], ["Sleep", "Do Not Disturb"],
                ["Sleep", "Do Not Disturb", "Sleep"], ["Do Not Disturb", "Sleep", "Do Not Disturb"],
            ] {
                let conflicting = try status(mode, names)
                XCTAssertTrue(conflicting.isActive)
                XCTAssertEqual(conflicting.modeIdentifier, mode)
                XCTAssertNil(conflicting.modeName, "\(mode) \(names)")
                XCTAssertNil(conflicting.toggleTarget, "\(mode) \(names)")
            }
        }
        XCTAssertEqual(try status(work, ["Work", "Work"]).toggleTarget, "Work")
        XCTAssertEqual(try status(work, ["", "Work"]).toggleTarget, "Work")
    }

    /// The first configuration names Do Not Disturb, the second Sleep. Damage
    /// next to either name must not leave the other one as the click target.
    func testMalformedConfigurationNeverHidesAFocusNameConflict() throws {
        let id = FocusModeParser.defaultModeID
        func status(_ data: String) throws -> FocusStatus {
            let assertions = "{\"data\":[{\"storeAssertionRecords\":[\(record(id))]}]}"
            return try XCTUnwrap(FocusModeParser.parse(
                assertionsData: Data(assertions.utf8), modesData: Data(data.utf8)
            ))
        }
        func config(_ name: String, _ sibling: String = "") -> String {
            "{\"modeConfigurations\":{\"\(id)\":{\"mode\":{\"name\":\"\(name)\"}}\(sibling)}}"
        }
        func target(_ entries: [String]) throws -> String? {
            let parsed = try status("{\"data\":[\(entries.joined(separator: ","))]}")
            XCTAssertTrue(parsed.isActive)
            XCTAssertEqual(parsed.modeIdentifier, id)
            return parsed.toggleTarget
        }
        let dnd = config("Do Not Disturb")
        let sleep = config("Sleep")
        for broken in ["null", "7", "\"broken\"", "[]", "{\"mode\":null}", "{\"mode\":{\"name\":7}}"] {
            let sibling = ",\"unrelated\":\(broken)"
            for entries in [
                [config("Do Not Disturb", sibling), sleep], [sleep, config("Do Not Disturb", sibling)],
                [dnd, config("Sleep", sibling)], [config("Sleep", sibling), dnd],
            ] {
                XCTAssertNil(try target(entries), "\(entries)")
            }
            XCTAssertEqual(try target([config("Do Not Disturb", sibling)]), "Do Not Disturb", broken)

            let own = "{\"modeConfigurations\":{\"\(id)\":\(broken)}}"
            XCTAssertNil(try target([own]), own)
            XCTAssertNil(try target([own, sleep]), own)
            XCTAssertNil(try target([sleep, own]), own)
        }
        for broken in ["null", "7", "[]", "{\"modeConfigurations\":null}", "{\"modeConfigurations\":[]}"] {
            XCTAssertNil(try target([broken, sleep]), broken)
            XCTAssertNil(try target([dnd, broken, sleep]), broken)
        }
        for data in ["broken", "{}", "{\"data\":null}", "{\"data\":{}}"] {
            XCTAssertNil(try status(data).toggleTarget, data)
        }
        XCTAssertEqual(try target([]), "Do Not Disturb")
        XCTAssertEqual(try target(["{}", dnd]), "Do Not Disturb")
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
