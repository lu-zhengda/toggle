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

struct RefreshProbe: Sendable {
    var key: String
    var read: @Sendable () -> RefreshFinding
}

enum RefreshFinding: Sendable {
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
    case muted(Bool)
    case audio(devices: [AudioDevice], current: AudioDeviceID)
    case accessibility(Bool)
}
