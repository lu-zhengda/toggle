import Foundation

/// Coding agents are recognized by the name of their own executable, so the
/// builds and tools an agent starts are charged to the agent and not to the
/// terminal or app that hosts it.
enum AgentCatalog {
    static let commands: [String: String] = [
        "claude": "Claude Code",
        "codex": "Codex",
        "cursor-agent": "Cursor Agent",
        "opencode": "OpenCode",
        "copilot": "Copilot CLI",
    ]

    static let bundleIDs: Set<String> = [
        "com.anthropic.claudefordesktop",
        "com.openai.chat",
        "com.openai.codex",
        "com.todesktop.230313mzl4w4u92",
        "com.exafunction.windsurf",
    ]

    static func agentName(forProcess name: String) -> String? {
        commands[name.lowercased()]
    }
}

/// Who a process's energy is charged to.
enum EnergyOwner: Hashable, Sendable {
    case agent(String)
    case app(ProcessIdentity)
    case system
}

/// The energy spent between two neighbouring snapshots. Keeping one per interval
/// means work done by a process that has since exited still counts for as long
/// as the window covers it.
struct EnergyTally: Equatable, Sendable {
    var joules: [EnergyOwner: Double] = [:]
}

enum EnergyAttribution {
    private static let chainLimit = 32

    static func tally(from earlier: ProcessSnapshot, to later: ProcessSnapshot, apps: [RunningAppInfo]) -> EnergyTally {
        let appsByPID = Dictionary(apps.map { ($0.pid, $0) }) { first, _ in first }
        var tally = EnergyTally()
        for sample in later.samples.values {
            let owner = owner(of: sample.pid, in: later, apps: appsByPID)
            tally.joules[owner, default: 0] += Double(spent(by: sample, since: earlier)) / 1_000_000_000
        }
        return tally
    }

    /// Nanojoules a process spent since the earlier snapshot. A process that was
    /// already running but has no earlier reading counts as nothing, because its
    /// whole lifetime would otherwise land in one interval.
    static func spent(by sample: ProcessSample, since earlier: ProcessSnapshot) -> UInt64 {
        guard let energy = sample.energy else { return 0 }
        if let before = earlier.samples[sample.pid], before.started == sample.started {
            guard let was = before.energy, energy >= was else { return 0 }
            return energy - was
        }
        return sample.started >= earlier.stamp ? energy : 0
    }

    /// Compares each snapshot with the one before it. `history` is oldest first.
    static func report(
        power: PowerReading,
        history: [ProcessSnapshot],
        apps: [RunningAppInfo],
        ownPID: pid_t
    ) -> EnergyReport {
        guard let latest = history.last, let first = history.first else {
            return report(power: power, tallies: [], elapsed: 0, latest: nil, apps: apps, ownPID: ownPID)
        }
        return report(
            power: power,
            tallies: zip(history, history.dropFirst()).map { tally(from: $0, to: $1, apps: apps) },
            elapsed: latest.time - first.time,
            latest: latest,
            apps: apps,
            ownPID: ownPID
        )
    }

    static func report(
        power: PowerReading,
        tallies: [EnergyTally],
        elapsed: TimeInterval,
        latest: ProcessSnapshot?,
        apps: [RunningAppInfo],
        ownPID: pid_t
    ) -> EnergyReport {
        var report = EnergyReport(power: power)
        guard let latest, !tallies.isEmpty, elapsed > 0 else {
            report.systemWatts = power.watts ?? 0
            return report
        }
        let appsByPID = Dictionary(apps.map { ($0.pid, $0) }) { first, _ in first }
        var joules: [EnergyOwner: Double] = [:]
        for tally in tallies {
            for (owner, amount) in tally.joules { joules[owner, default: 0] += amount }
        }
        var system = 0.0
        for (owner, amount) in joules {
            let watts = amount / elapsed
            switch owner {
            case .system:
                system += watts
            case .agent(let name):
                report.consumers.append(EnergyConsumer(id: "agent:\(name)", kind: .agent, name: name, watts: watts))
            case .app(let identity):
                guard let app = appsByPID[identity.pid], names(app, identity),
                      let root = latest.samples[identity.pid], root.started == identity.started else {
                    system += watts
                    continue
                }
                let isAgent = app.bundleID.map(AgentCatalog.bundleIDs.contains) ?? false
                report.consumers.append(EnergyConsumer(
                    id: EnergyConsumer.appID(identity), kind: isAgent ? .agent : .app, name: app.name, watts: watts,
                    app: identity,
                    canControl: app.describes(identity) && app.isControllable(ownPID: ownPID) && !root.terminal
                ))
            }
        }
        /// The counters are estimates and can add up to more than the Mac drew.
        /// Everything then shrinks by the same factor so the parts never exceed the whole.
        let observed = report.consumers.reduce(system) { $0 + $1.watts }
        if let measured = power.watts, observed > measured, observed > 0 {
            for index in report.consumers.indices { report.consumers[index].watts *= measured / observed }
        }
        report.consumers.sort { ($0.watts, $1.id) > ($1.watts, $0.id) }
        report.agentWatts = report.consumers.filter { $0.kind == .agent }.reduce(0) { $0 + $1.watts }
        report.appWatts = report.consumers.filter { $0.kind == .app }.reduce(0) { $0 + $1.watts }
        report.systemWatts = power.watts.map { max($0 - report.agentWatts - report.appWatts, 0) } ?? system
        report.measured = true
        return report
    }

    private static func owner(
        of pid: pid_t,
        in snapshot: ProcessSnapshot,
        apps: [pid_t: RunningAppInfo]
    ) -> EnergyOwner {
        let chain = ancestry(of: pid, in: snapshot)
        let agent = chain.first { process in
            guard AgentCatalog.agentName(forProcess: process.name) != nil else { return false }
            guard let app = apps[process.pid] else { return true }
            return !names(app, ProcessIdentity(pid: process.pid, started: process.started))
        }
        if let name = agent.flatMap({ AgentCatalog.agentName(forProcess: $0.name) }) {
            return .agent(name)
        } else if let sample = snapshot.samples[pid] {
            let candidates = [sample.responsible] + chain.map(\.pid)
            if let app = candidates.lazy.compactMap({ apps[$0] }).first(where: { !$0.background }),
               let root = snapshot.samples[app.pid],
               names(app, ProcessIdentity(pid: app.pid, started: root.started)) {
                return .app(ProcessIdentity(pid: app.pid, started: root.started))
            }
        }
        return .system
    }

    /// An app entry whose process was checked must be about this very process,
    /// or its name would be put on whatever took over the pid. An entry that
    /// could not be checked still names the row, but the row gets no controls.
    private static func names(_ app: RunningAppInfo, _ process: ProcessIdentity) -> Bool {
        app.started == nil || app.describes(process)
    }

    private static func ancestry(of pid: pid_t, in snapshot: ProcessSnapshot) -> [ProcessSample] {
        var chain: [ProcessSample] = []
        var current = pid
        while current > 1, chain.count < chainLimit, let sample = snapshot.samples[current] {
            chain.append(sample)
            guard sample.parent != current, let parent = snapshot.samples[sample.parent],
                  parent.started <= sample.started else { break }
            current = sample.parent
        }
        return chain
    }
}
