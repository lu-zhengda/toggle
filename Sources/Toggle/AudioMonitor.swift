import CoreAudio
import Foundation

/// The CoreAudio calls the monitor makes. Tests substitute simulated devices.
struct AudioListenerClient {
    var currentDevice: (AudioObjectPropertyScope) -> AudioDeviceID
    /// The stream layout and every mute element, each needing its own listener.
    var deviceAddresses: (AudioDeviceID, AudioObjectPropertyScope) -> [AudioObjectPropertyAddress]
    var add: (AudioObjectID, AudioObjectPropertyAddress, @escaping AudioObjectPropertyListenerBlock) -> Bool
    var remove: (AudioObjectID, AudioObjectPropertyAddress, @escaping AudioObjectPropertyListenerBlock) -> Void

    static func live() -> AudioListenerClient {
        let queue = DispatchQueue(label: "toggle.audio-monitor")
        return AudioListenerClient(
            currentDevice: { scope in
                scope == kAudioObjectPropertyScopeInput
                    ? AudioOutput.currentInputDeviceID()
                    : AudioOutput.currentDeviceID()
            },
            deviceAddresses: { device, scope in
                guard device != 0 else { return [] }
                var layout = AudioObjectPropertyAddress(
                    mSelector: kAudioDevicePropertyStreamConfiguration,
                    mScope: scope,
                    mElement: kAudioObjectPropertyElementMain
                )
                let layouts = AudioObjectHasProperty(device, &layout) ? [layout] : []
                return layouts + AudioOutput.muteAddresses(device, scope: scope)
            },
            add: { object, address, block in
                var address = address
                return AudioObjectAddPropertyListenerBlock(object, &address, queue, block) == noErr
            },
            remove: { object, address, block in
                var address = address
                _ = AudioObjectRemovePropertyListenerBlock(object, &address, queue, block)
            }
        )
    }
}

/// Listens for default device, stream layout and mute changes. A registration
/// can fail, so every bind fills in what is missing and retries until nothing is.
@MainActor
final class AudioMonitor {
    struct Handlers: Sendable {
        var onOutput: @MainActor @Sendable () -> Void
        var onInput: @MainActor @Sendable () -> Void
        /// Whether every change to the current input's mute would be noticed.
        /// `true` is sent again whenever listeners had to be added, and `onInput`
        /// always follows it, because the state known until then may be out of date.
        var onInputCoverage: @MainActor @Sendable (Bool) -> Void
    }

    private struct Directions: OptionSet {
        let rawValue: Int
        static let output = Directions(rawValue: 1)
        static let input = Directions(rawValue: 2)
        static let both: Directions = [.output, .input]
    }

    private struct Watch {
        var object: AudioObjectID = 0
        var required: [AudioObjectPropertyAddress] = []
        var listeners: [(address: AudioObjectPropertyAddress, block: AudioObjectPropertyListenerBlock)] = []

        var isComplete: Bool { listeners.count == required.count }
        var includesMute: Bool { required.contains { $0.mSelector == kAudioDevicePropertyMute } }
    }

    private static let systemAddresses = [
        kAudioHardwarePropertyDevices,
        kAudioHardwarePropertyDefaultOutputDevice,
        kAudioHardwarePropertyDefaultInputDevice,
    ].map {
        AudioObjectPropertyAddress(
            mSelector: $0, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain
        )
    }

    private let client: AudioListenerClient
    private let handlers: Handlers
    private let firstRetryNanoseconds: UInt64
    private let slowestRetryNanoseconds: UInt64 = 30_000_000_000
    private var started = false
    private var system = Watch()
    private var output = Watch()
    private var input = Watch()
    private var retry: Task<Void, Never>?
    private var retryNanoseconds: UInt64
    private var reportedCoverage: Bool?

    init(
        client: AudioListenerClient = .live(),
        firstRetryNanoseconds: UInt64 = 250_000_000,
        handlers: Handlers
    ) {
        self.client = client
        self.handlers = handlers
        self.firstRetryNanoseconds = firstRetryNanoseconds
        retryNanoseconds = firstRetryNanoseconds
    }

    var coversInput: Bool { system.isComplete && input.isComplete && input.includesMute }

    func start() {
        guard !started else { return }
        started = true
        bind(changed: .input)
    }

    func stop() {
        guard started else { return }
        started = false
        retry?.cancel()
        retry = nil
        retryNanoseconds = firstRetryNanoseconds
        clear(&system)
        clear(&output)
        clear(&input)
        if reportedCoverage == true { handlers.onInputCoverage(false) }
        reportedCoverage = nil
    }

    /// A device that could not be inspected when it was bound may be readable now.
    func recheck() {
        guard started else { return }
        bind()
    }

    /// Whatever prompted the bind, a direction that gained a listener is read
    /// again: its state may have changed while nothing was listening.
    private func bind(changed: Directions = []) {
        var stale = changed
        if fill(
            &system, object: AudioObjectID(kAudioObjectSystemObject), addresses: Self.systemAddresses, affects: .both
        ) { stale.formUnion(.both) }
        if bindDevice(&output, scope: kAudioObjectPropertyScopeOutput, affects: .output) { stale.insert(.output) }
        let inputGained = bindDevice(&input, scope: kAudioObjectPropertyScopeInput, affects: .input)
        if inputGained { stale.insert(.input) }
        if reportedCoverage != coversInput || (coversInput && inputGained) {
            reportedCoverage = coversInput
            handlers.onInputCoverage(coversInput)
            if coversInput { stale.insert(.input) }
        }
        scheduleRetryIfNeeded()
        notify(stale)
    }

    private func notify(_ directions: Directions) {
        if directions.contains(.output) { handlers.onOutput() }
        if directions.contains(.input) { handlers.onInput() }
    }

    private func bindDevice(
        _ watch: inout Watch, scope: AudioObjectPropertyScope, affects directions: Directions
    ) -> Bool {
        let device = client.currentDevice(scope)
        return fill(&watch, object: device, addresses: client.deviceAddresses(device, scope), affects: directions)
    }

    /// Returns whether any listener was added.
    private func fill(
        _ watch: inout Watch,
        object: AudioObjectID,
        addresses: [AudioObjectPropertyAddress],
        affects directions: Directions
    ) -> Bool {
        if watch.object != object {
            clear(&watch)
            watch.object = object
        }
        watch.required = addresses
        for listener in watch.listeners where !addresses.contains(where: { Self.same($0, listener.address) }) {
            client.remove(object, listener.address, listener.block)
        }
        watch.listeners.removeAll { listener in !addresses.contains { Self.same($0, listener.address) } }
        var gained = false
        for address in addresses where !watch.listeners.contains(where: { Self.same($0.address, address) }) {
            let rebinds = address.mSelector != kAudioDevicePropertyMute
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    guard let self, self.started else { return }
                    if rebinds { self.bind(changed: directions) } else { self.notify(directions) }
                }
            }
            if client.add(object, address, block) {
                watch.listeners.append((address, block))
                gained = true
            }
        }
        return gained
    }

    private func clear(_ watch: inout Watch) {
        for listener in watch.listeners { client.remove(watch.object, listener.address, listener.block) }
        watch = Watch()
    }

    /// Reads the state again after each attempt, because a change may have
    /// gone unnoticed while a listener was missing.
    private func scheduleRetryIfNeeded() {
        guard !(system.isComplete && output.isComplete && input.isComplete) else {
            retry?.cancel()
            retry = nil
            retryNanoseconds = firstRetryNanoseconds
            return
        }
        guard retry == nil else { return }
        let delay = retryNanoseconds
        retryNanoseconds = min(delay * 2, slowestRetryNanoseconds)
        retry = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled, let self, self.started else { return }
            self.retry = nil
            self.bind(changed: .both)
        }
    }

    private static func same(_ lhs: AudioObjectPropertyAddress, _ rhs: AudioObjectPropertyAddress) -> Bool {
        lhs.mSelector == rhs.mSelector && lhs.mScope == rhs.mScope && lhs.mElement == rhs.mElement
    }
}
