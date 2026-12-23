import AppKit
import Darwin

/// Everything the monitor reads from or does to the system, so tests can swap it.
struct EnergySource: Sendable {
    var supported: Bool
    var hasBattery: Bool
    var power: @Sendable () -> PowerReading
    var processes: @Sendable () -> ProcessSnapshot
    var apps: @MainActor @Sendable () -> [RunningAppInfo]
    var startStamp: @Sendable (pid_t) -> UInt64?
    var signal: @Sendable (pid_t, Int32) -> Void
    var quit: @MainActor @Sendable (pid_t) -> Bool
    var icon: @MainActor @Sendable (pid_t) -> NSImage?

    static let live = EnergySource(
        supported: ProcessEnergy.isSupported,
        hasBattery: ProcessEnergy.power().hasBattery,
        power: { ProcessEnergy.power() },
        processes: { ProcessEnergy.snapshot() },
        apps: { ProcessEnergy.runningApps() },
        startStamp: { ProcessEnergy.startStamp(of: $0) },
        signal: { _ = kill($0, $1) },
        quit: { NSRunningApplication(processIdentifier: $0)?.terminate() ?? false },
        icon: { NSRunningApplication(processIdentifier: $0)?.icon }
    )

    /// Shows a fixed report and touches nothing.
    static let inert = EnergySource(
        supported: true,
        hasBattery: false,
        power: { PowerReading() },
        processes: { ProcessSnapshot(time: 0, samples: [:]) },
        apps: { [] },
        startStamp: { _ in nil },
        signal: { _, _ in },
        quit: { _ in false },
        icon: { _ in nil }
    )
}

/// Samples power use only while the panel is open. Nothing is recorded and
/// nothing leaves the Mac. The one thing saved is the list of paused processes,
/// so a pause can always be undone after an unexpected exit.
@MainActor
final class EnergyMonitor: ObservableObject {
    static let pauseSeconds: TimeInterval = 60
    nonisolated static let enabledKey = "showEnergy"
    nonisolated static let pausedKey = "energyPausedProcesses.v1"

    @Published private(set) var report: EnergyReport?
    @Published private(set) var rows: [EnergyRow] = []
    @Published private(set) var paused: [String: PausedConsumer] = [:]
    @Published var isEnabled: Bool {
        didSet {
            defaults.set(isEnabled, forKey: Self.enabledKey)
            if !isEnabled { setVisible(false) }
        }
    }
    /// Set while the pointer is over the list so rows hold still.
    var holdOrder = false
    var interval: Duration = .seconds(2)

    let isSupported: Bool
    private let source: EnergySource
    private let defaults: UserDefaults
    private var history: [ProcessSnapshot] = []
    private var loop: Task<Void, Never>?
    private let hosts = NSHashTable<NSView>.weakObjects()
    private var resumes: [String: Task<Void, Never>] = [:]

    var isShown: Bool { isSupported && isEnabled }
    var title: String { report?.title ?? (source.hasBattery ? "Battery" : "Energy") }
    var symbol: String { source.hasBattery ? "battery.75percent" : "bolt" }

    init(source: EnergySource = .live, defaults: UserDefaults = .standard) {
        self.source = source
        self.defaults = defaults
        isSupported = source.supported
        isEnabled = defaults.object(forKey: Self.enabledKey) == nil || defaults.bool(forKey: Self.enabledKey)
    }

    /// A monitor that only displays the given report.
    convenience init(
        showing report: EnergyReport,
        paused: [PausedConsumer] = [],
        source: EnergySource = .inert,
        defaults: UserDefaults
    ) {
        self.init(source: source, defaults: defaults)
        self.report = report
        self.paused = Dictionary(uniqueKeysWithValues: paused.map { ($0.consumer.id, $0) })
        rows = EnergyRows.visible(report: report, paused: self.paused)
    }

    func setVisible(_ visible: Bool) {
        guard visible else {
            loop?.cancel()
            loop = nil
            holdOrder = false
            return
        }
        guard isShown, loop == nil else { return }
        loop = Task { [weak self] in
            repeat {
                await self?.sample()
                try? await Task.sleep(for: self?.interval ?? .seconds(2))
            } while !Task.isCancelled && self?.isOnScreen == true
            if !Task.isCancelled { self?.loop = nil }
        }
    }

    /// Registers a view inside a panel. Sampling ends on its own once no such
    /// panel is on screen, even if the close was never announced.
    func attach(_ view: NSView) {
        hosts.add(view)
    }

    private var isOnScreen: Bool {
        hosts.allObjects.contains { $0.window?.isVisible == true }
    }

    func sample() async {
        let apps = source.apps()
        let source = source
        let reading = await Task.detached { (source.power(), source.processes()) }.value
        history.append(reading.1)
        let baseline = EnergyWindow.baseline(in: history.map(\.time))
        if let baseline {
            history.removeFirst(baseline)
        } else if history.count > 1 {
            history.removeFirst(history.count - 1)
        }
        report = EnergyAttribution.report(
            power: reading.0,
            earlier: baseline == nil ? nil : history.first,
            later: reading.1,
            apps: apps,
            ownPID: getpid()
        )
        for (id, pause) in paused where !pause.processes.contains(where: { source.startStamp($0.pid) == $0.started }) {
            resume(id)
        }
        refreshRows()
    }

    func icon(for consumer: EnergyConsumer) -> NSImage? {
        consumer.appPID.flatMap(source.icon)
    }

    // MARK: - Pause and quit

    func isPaused(_ id: String) -> Bool { paused[id] != nil }

    /// Stops every process of an app for a minute, then lets it continue.
    func pause(_ consumer: EnergyConsumer, now: Date = Date()) {
        guard consumer.canControl, paused[consumer.id] == nil else { return }
        let own = getpid()
        let processes = consumer.pids.filter { $0 > 1 && $0 != own }.compactMap { pid in
            source.startStamp(pid).map { PausedProcess(pid: pid, started: $0) }
        }
        guard !processes.isEmpty else { return }
        paused[consumer.id] = PausedConsumer(
            consumer: consumer, processes: processes, until: now.addingTimeInterval(Self.pauseSeconds)
        )
        savePaused()
        for process in processes { source.signal(process.pid, SIGSTOP) }
        let id = consumer.id
        resumes[id] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.pauseSeconds), clock: .continuous)
            guard !Task.isCancelled else { return }
            self?.resume(id)
        }
        refreshRows()
    }

    func resume(_ id: String) {
        resumes.removeValue(forKey: id)?.cancel()
        guard let pause = paused.removeValue(forKey: id) else { return }
        wake(pause.processes)
        savePaused()
        refreshRows()
    }

    func togglePause(_ row: EnergyRow) {
        if row.pausedUntil != nil { resume(row.id) } else { pause(row.consumer) }
    }

    /// Asks the app to quit the way its own Quit command would, so it can still offer to save.
    func quit(_ consumer: EnergyConsumer) {
        guard consumer.canControl, let pid = consumer.appPID else { return }
        resume(consumer.id)
        _ = source.quit(pid)
    }

    func resumeAll() {
        for id in Array(paused.keys) { resume(id) }
    }

    /// Wakes anything a previous run left paused.
    func recover() {
        guard let data = defaults.data(forKey: Self.pausedKey) else { return }
        defaults.removeObject(forKey: Self.pausedKey)
        guard let processes = try? JSONDecoder().decode([PausedProcess].self, from: data) else { return }
        wake(processes)
    }

    /// Children wake before their parents, and only if the process is still the one that was paused.
    private func wake(_ processes: [PausedProcess]) {
        for process in processes.reversed() where source.startStamp(process.pid) == process.started {
            source.signal(process.pid, SIGCONT)
        }
    }

    private func savePaused() {
        let processes = paused.values.flatMap(\.processes)
        if processes.isEmpty {
            defaults.removeObject(forKey: Self.pausedKey)
        } else if let data = try? JSONEncoder().encode(processes) {
            defaults.set(data, forKey: Self.pausedKey)
        }
    }

    private func refreshRows() {
        rows = EnergyRows.visible(
            report: report, paused: paused, previous: rows.map(\.id), holdOrder: holdOrder
        )
    }
}
