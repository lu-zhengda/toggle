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
        var onInputCoverage: @MainActor @Sendable (Bool) -> Void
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
        bind()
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
        reportedCoverage = nil
    }

    /// A device that could not be inspected when it was bound may be readable now.
    func recheck() {
        guard started else { return }
        let covered = coversInput
        bind()
        if coversInput, !covered { handlers.onInput() }
    }

    private func bind() {
        fill(&system, object: AudioObjectID(kAudioObjectSystemObject), addresses: Self.systemAddresses) { monitor in
            monitor.handlers.onOutput()
            monitor.handlers.onInput()
        }
        bindDevice(&output, scope: kAudioObjectPropertyScopeOutput) { $0.handlers.onOutput() }
        bindDevice(&input, scope: kAudioObjectPropertyScopeInput) { $0.handlers.onInput() }
        if reportedCoverage != coversInput {
            reportedCoverage = coversInput
            handlers.onInputCoverage(coversInput)
        }
        scheduleRetryIfNeeded()
    }

    private func bindDevice(
        _ watch: inout Watch,
        scope: AudioObjectPropertyScope,
        onChange: @escaping @MainActor @Sendable (AudioMonitor) -> Void
    ) {
        let device = client.currentDevice(scope)
        fill(&watch, object: device, addresses: client.deviceAddresses(device, scope), onChange: onChange)
    }

    private func fill(
        _ watch: inout Watch,
        object: AudioObjectID,
        addresses: [AudioObjectPropertyAddress],
        onChange: @escaping @MainActor @Sendable (AudioMonitor) -> Void
    ) {
        if watch.object != object {
            clear(&watch)
            watch.object = object
        }
        watch.required = addresses
        for listener in watch.listeners where !addresses.contains(where: { Self.same($0, listener.address) }) {
            client.remove(object, listener.address, listener.block)
        }
        watch.listeners.removeAll { listener in !addresses.contains { Self.same($0, listener.address) } }
        for address in addresses where !watch.listeners.contains(where: { Self.same($0.address, address) }) {
            let rebinds = address.mSelector != kAudioDevicePropertyMute
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    guard let self, self.started else { return }
                    if rebinds { self.bind() }
                    onChange(self)
                }
            }
            if client.add(object, address, block) { watch.listeners.append((address, block)) }
        }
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
            self.bind()
            self.handlers.onOutput()
            self.handlers.onInput()
        }
    }

    private static func same(_ lhs: AudioObjectPropertyAddress, _ rhs: AudioObjectPropertyAddress) -> Bool {
        lhs.mSelector == rhs.mSelector && lhs.mScope == rhs.mScope && lhs.mElement == rhs.mElement
    }
}
