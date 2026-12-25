import CoreAudio
import Foundation

enum ProbeTiming {
    static let budgetNanoseconds: UInt64 = 2_000_000_000

    enum Outcome<T: Sendable>: Sendable {
        case value(T)
        case timedOut
    }

    /// Resolves when the read finishes or the budget elapses, whichever is first.
    /// The worker keeps running after a timeout so a late result can still be read.
    static func first<T: Sendable>(
        of worker: Task<T, Never>,
        timeoutNanoseconds: UInt64
    ) async -> Outcome<T> {
        let signal = ProbeSignal<T>()
        Task {
            let value = await worker.value
            await signal.finish(value)
        }
        Task {
            try? await Task.sleep(nanoseconds: timeoutNanoseconds)
            await signal.timeout()
        }
        return await withCheckedContinuation { continuation in
            Task { await signal.store(continuation) }
        }
    }
}

private actor ProbeSignal<T: Sendable> {
    private var value: T?
    private var didTimeout = false
    private var continuation: CheckedContinuation<ProbeTiming.Outcome<T>, Never>?

    func store(_ continuation: CheckedContinuation<ProbeTiming.Outcome<T>, Never>) {
        if let value {
            continuation.resume(returning: .value(value))
            return
        }
        if didTimeout {
            continuation.resume(returning: .timedOut)
            return
        }
        self.continuation = continuation
    }

    func finish(_ value: T) {
        guard continuation != nil || self.value == nil else { return }
        self.value = value
        continuation?.resume(returning: .value(value))
        continuation = nil
    }

    func timeout() {
        guard value == nil else { return }
        didTimeout = true
        continuation?.resume(returning: .timedOut)
        continuation = nil
    }
}

/// Generation counter for in-flight reads. Bumping a key drops results captured earlier.
struct ProbeEpoch: Equatable {
    private var values: [String: Int] = [:]

    mutating func beginRead(_ key: String) -> Int {
        invalidate([key])
        return captured(key)
    }

    func captured(_ key: String) -> Int {
        values[key] ?? 0
    }

    mutating func invalidate(_ keys: [String]) {
        for key in keys {
            values[key, default: 0] += 1
        }
    }

    func accepts(key: String, captured: Int) -> Bool {
        (values[key] ?? 0) == captured
    }

    /// A sibling may have started and finished during a link read.
    func acceptsResource(_ key: String, since snapshot: ProbeEpoch) -> Bool {
        let changed = values.keys.filter { captured($0) != snapshot.captured($0) }
        return ActionGate.accepts(key, while: Set(changed))
    }

    /// An audio-output or audio-input change also replaces its mute value.
    static func keysRetired(byAction key: String) -> [String] {
        switch key {
        case "audio": [key, "mute"]
        case "audioInput": [key, "micMute"]
        case "presentation": [key, "desktopIcons"]
        default: [key]
        }
    }
}

/// The result of reading a single control on demand.
enum FreshRead: Equatable, Sendable {
    case current
    /// An edit started while the read was running, so its value was dropped.
    case superseded
    case unreadable
}

struct RefreshProbe: Sendable {
    var key: String
    var read: @Sendable () -> RefreshFinding
}

enum RefreshFinding: Sendable {
    case unreadable
    case darkMode(Bool)
    case desktopIconsVisible(Bool)
    case hiddenFiles(Bool)
    case fileExtensions(Bool)
    case dockAutohide(Bool)
    case stageManager(Bool)
    case nightShift(Bool)
    case trueTone(enabled: Bool, available: Bool)
    case wifi(isOn: Bool, available: Bool, networkName: String?)
    case bluetooth(Bool)
    case airPods(AirPodsStatus, preferredID: String?)
    case airDrop(String)
    case lowPower(enabled: Bool, available: Bool)
    case mute(AudioMuteState)
    case audio(devices: [AudioDevice], current: AudioDeviceID)
    case micMute(AudioMuteState)
    case audioInput(devices: [AudioDevice], current: AudioDeviceID)
    case focus(FocusStatus?)
    case accessibility(Bool)
}
