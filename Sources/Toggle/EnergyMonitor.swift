import AppKit
import Darwin

/// Everything the monitor reads from or does to the system, so tests can swap it.
struct EnergySource: Sendable {
    var supported: Bool
    var hasBattery: Bool
    var power: @Sendable () -> PowerReading
    /// The argument says whether the energy counters are wanted.
    var processes: @Sendable (Bool) -> ProcessSnapshot
    var apps: @MainActor @Sendable () -> [RunningAppInfo]
    var state: @Sendable (pid_t) -> ProcessLookup
    var path: @Sendable (pid_t) -> String?
    /// Returns whether the signal was delivered.
    var signal: @Sendable (pid_t, Int32) -> Bool
    /// Returns false, and asks nothing, unless the app list still stands for that process.
    var quit: @MainActor @Sendable (ProcessIdentity) -> Bool
    var icon: @MainActor @Sendable (pid_t) -> NSImage?

    static let live = EnergySource(
        supported: ProcessEnergy.isSupported,
        hasBattery: ProcessEnergy.power().hasBattery,
        power: { ProcessEnergy.power() },
        processes: { ProcessEnergy.snapshot(energy: $0) },
        apps: { ProcessEnergy.runningApps() },
        state: { ProcessEnergy.state(of: $0) },
        path: { ProcessEnergy.path(of: $0) },
        signal: { kill($0, $1) == 0 },
        quit: { ProcessEnergy.quit($0) },
        icon: { NSRunningApplication(processIdentifier: $0)?.icon }
    )

    /// Shows a fixed report and touches nothing.
    static let inert = EnergySource(
        supported: true,
        hasBattery: false,
        power: { PowerReading() },
        processes: { _ in ProcessSnapshot(time: 0, samples: [:]) },
        apps: { [] },
        state: { _ in .gone },
        path: { _ in nil },
        signal: { _, _ in false },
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
    /// How long to wait before trying again to wake a process that stayed stopped.
    var retryInterval: Duration = .seconds(2)
    /// Where the pointer is in a window's coordinates. Tests move it.
    var pointer: @MainActor (NSWindow) -> NSPoint = { $0.mouseLocationOutsideOfEventStream }

    let isSupported: Bool
    private let source: EnergySource
    private let defaults: UserDefaults
    private var history: [ProcessSnapshot] = []
    /// `tallies[n]` covers `history[n]` to `history[n + 1]`.
    private var tallies: [EnergyTally] = []
    private var loop: Task<Void, Never>?
    private let hosts = NSHashTable<NSView>.weakObjects()
    private weak var list: NSView?
    private var resumes: [String: Task<Void, Never>] = [:]
    /// Left stopped by a previous run and not yet seen running again.
    private var stranded: [ProcessIdentity] = []
    private var retry: Task<Void, Never>?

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
            while !Task.isCancelled {
                await self?.sample()
                try? await Task.sleep(for: self?.interval ?? .seconds(2))
                guard self?.isOnScreen == true else { break }
            }
            if !Task.isCancelled { self?.loop = nil }
        }
    }

    /// Registers a view inside a panel. Sampling ends on its own once no such
    /// panel is on screen, even if the close was never announced.
    func attach(_ view: NSView) {
        hosts.add(view)
    }

    /// Registers the view behind the rows, so the list can tell when the pointer is on it.
    func attachList(_ view: NSView) {
        list = view
    }

    private var isOnScreen: Bool {
        hosts.allObjects.contains { $0.window?.isVisible == true }
    }

    /// Asked every time the rows are about to change, because a hover event
    /// never arrives for a pointer that was already resting there.
    private var pointerIsOverList: Bool {
        guard let list, let window = list.window, window.isVisible else { return false }
        return list.convert(list.bounds, to: nil).contains(pointer(window))
    }

    /// Reads once and publishes, unless the task was cancelled on the way,
    /// which is what closing the panel does.
    func sample() async {
        guard !Task.isCancelled else { return }
        let apps = source.apps()
        let source = source
        let previous = history.last
        let read = Task.detached { () -> (PowerReading, ProcessSnapshot, EnergyTally?)? in
            guard !Task.isCancelled else { return nil }
            let power = source.power()
            guard !Task.isCancelled else { return nil }
            let snapshot = source.processes(true)
            guard !Task.isCancelled else { return nil }
            let tally = previous.map { EnergyAttribution.tally(from: $0, to: snapshot, apps: apps) }
            return (power, snapshot, tally)
        }
        let reading = await withTaskCancellationHandler { await read.value } onCancel: { read.cancel() }
        guard let reading, !Task.isCancelled, history.last?.time == previous?.time else { return }
        history.append(reading.1)
        if let tally = reading.2 { tallies.append(tally) }
        let baseline = EnergyWindow.baseline(in: history.map(\.time))
        if let baseline {
            history.removeFirst(baseline)
            tallies.removeFirst(baseline)
        } else {
            history.removeFirst(history.count - 1)
            tallies.removeAll()
        }
        report = EnergyAttribution.report(
            power: reading.0,
            tallies: tallies,
            elapsed: reading.1.time - (history.first?.time ?? reading.1.time),
            latest: reading.1,
            apps: apps,
            ownPID: getpid()
        )
        for (id, pause) in paused where pause.processes.allSatisfy({ standing(of: $0) == .gone }) {
            resume(id)
        }
        refreshRows()
    }

    func icon(for consumer: EnergyConsumer) -> NSImage? {
        (consumer.app?.pid).flatMap(source.icon)
    }

    // MARK: - Pause and quit

    func isPaused(_ id: String) -> Bool { paused[id] != nil }

    /// Stops an app and the helpers from its own bundle for a minute, then lets
    /// them continue. The targets come from a fresh look at the process tree and
    /// never from the report, which is older and counts far more than the app.
    /// The app itself goes first, and no helper is touched until the app is
    /// seen stopped, so a failure can never leave helpers frozen under a
    /// running app.
    func pause(_ consumer: EnergyConsumer, now: Date = Date()) {
        guard consumer.canControl, let app = consumer.app, paused[consumer.id] == nil else { return }
        let apps = source.apps()
        guard let entry = eligible(app, in: apps) else { return }
        defer { if !stranded.isEmpty { settleStranded() } }
        let family = PauseTargets.family(
            of: app,
            bundlePath: entry.bundlePath,
            in: source.processes(false),
            otherApps: Set(apps.filter { !$0.background && $0.pid != app.pid }.map(\.pid)),
            ownPID: getpid(),
            path: source.path
        )
        /// An app that is already suspended, or cannot be looked up, is not ours to pause.
        guard family.first == app, standing(of: app) == .current(stopped: false) else { return }
        let id = consumer.id
        let until = now.addingTimeInterval(Self.pauseSeconds)
        func record(_ processes: [ProcessIdentity]) {
            paused[id] = processes.isEmpty
                ? nil : PausedConsumer(consumer: consumer, processes: processes, until: until)
            savePaused()
        }
        record([app])
        guard stop(app) else {
            record([])
            return
        }
        guard standing(of: app) == .current(stopped: true) else {
            resume(id)
            return
        }
        /// Anything already suspended is left alone, so resuming never wakes it.
        let helpers = family.dropFirst().filter { standing(of: $0) == .current(stopped: false) }
        record([app] + helpers)
        let stopped = helpers.filter(stop)
        if stopped != helpers { record([app] + stopped) }
        resumes[id] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.pauseSeconds), clock: .continuous)
            guard !Task.isCancelled else { return }
            self?.resume(id)
        }
        refreshRows()
    }

    /// The pause stays on record, and on the row, until every process it
    /// stopped has been seen running again.
    func resume(_ id: String) {
        resumes.removeValue(forKey: id)?.cancel()
        guard let pause = paused[id] else { return }
        let left = wake(pause.processes)
        if left.isEmpty {
            paused[id] = nil
        } else {
            paused[id] = PausedConsumer(consumer: pause.consumer, processes: left, until: pause.until)
            resumes[id] = Task { [weak self] in
                try? await Task.sleep(for: self?.retryInterval ?? .seconds(2), clock: .continuous)
                guard !Task.isCancelled else { return }
                self?.resume(id)
            }
        }
        savePaused()
        refreshRows()
    }

    func togglePause(_ row: EnergyRow) {
        if row.pausedUntil != nil { resume(row.id) } else { pause(row.consumer) }
    }

    /// Asks the app to quit the way its own Quit command would, so it can still
    /// offer to save. A paused app is woken first, and nothing is asked until
    /// that has worked and the app is seen running, because a frozen app cannot
    /// answer. Nothing is sent if the pid now belongs to something else.
    func quit(_ consumer: EnergyConsumer) {
        guard consumer.canControl, let app = consumer.app else { return }
        resume(consumer.id)
        guard paused[consumer.id] == nil, standing(of: app) == .current(stopped: false),
              eligible(app, in: source.apps()) != nil else { return }
        _ = source.quit(app)
    }

    func resumeAll() {
        for id in Array(paused.keys) { resume(id) }
        settleStranded()
    }

    /// Wakes anything a previous run left paused, and keeps trying for what does not wake.
    func recover() {
        guard let data = defaults.data(forKey: Self.pausedKey) else { return }
        stranded += (try? JSONDecoder().decode([ProcessIdentity].self, from: data)) ?? []
        settleStranded()
    }

    private func settleStranded() {
        retry?.cancel()
        retry = nil
        stranded = wake(stranded)
        savePaused()
        guard !stranded.isEmpty else { return }
        retry = Task { [weak self] in
            try? await Task.sleep(for: self?.retryInterval ?? .seconds(2), clock: .continuous)
            guard !Task.isCancelled else { return }
            self?.settleStranded()
        }
    }

    private func standing(of process: ProcessIdentity) -> ProcessStanding {
        ProcessStanding(source.state(process.pid), for: process)
    }

    /// The app list's entry for exactly this process, if it may still be paused
    /// or quit. A row can be seconds old, so this is asked again at every action.
    private func eligible(_ app: ProcessIdentity, in apps: [RunningAppInfo]) -> RunningAppInfo? {
        apps.first { $0.describes(app) && $0.isControllable(ownPID: getpid()) }
    }

    /// Stops a process that is, at this moment, still itself and still running.
    /// Returns whether a stop was sent to it. The check and the signal cannot be
    /// one step, so if the pid changed hands in between, whatever holds it now
    /// and is stopped was stopped by this, and is queued to be woken.
    private func stop(_ process: ProcessIdentity) -> Bool {
        guard standing(of: process) == .current(stopped: false), source.signal(process.pid, SIGSTOP) else {
            return false
        }
        guard standing(of: process) == .gone else { return true }
        if case .found(let state) = source.state(process.pid), state.stopped {
            stranded.append(ProcessIdentity(pid: process.pid, started: state.started))
        }
        return false
    }

    /// Children wake before their parents, and only a process that is known to
    /// be the one that was paused is signalled. A process leaves the list only
    /// when it is seen running or is known to be gone. One that cannot be
    /// looked up stays, untouched, for the next try. Returns what is left, in
    /// the order given.
    private func wake(_ processes: [ProcessIdentity]) -> [ProcessIdentity] {
        var left: [ProcessIdentity] = []
        for process in processes.reversed() {
            if case .current = standing(of: process) { _ = source.signal(process.pid, SIGCONT) }
            switch standing(of: process) {
            case .gone, .current(stopped: false): continue
            case .unknown, .current(stopped: true): left.append(process)
            }
        }
        return left.reversed()
    }

    private func savePaused() {
        let processes = paused.values.flatMap(\.processes) + stranded
        if processes.isEmpty {
            defaults.removeObject(forKey: Self.pausedKey)
        } else if let data = try? JSONEncoder().encode(processes) {
            defaults.set(data, forKey: Self.pausedKey)
        }
    }

    private func refreshRows() {
        rows = EnergyRows.visible(
            report: report, paused: paused, previous: rows, holdOrder: holdOrder || pointerIsOverList
        )
    }
}
