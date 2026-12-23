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

enum EnergyAttribution {
    private static let chainLimit = 32
    private static let protectedBundleIDs: Set<String> = ["com.apple.finder"]

    private enum Owner: Hashable {
        case agent(String)
        case app(pid_t)
        case system
    }

    static func report(
        power: PowerReading,
        earlier: ProcessSnapshot?,
        later: ProcessSnapshot,
        apps: [RunningAppInfo],
        ownPID: pid_t
    ) -> EnergyReport {
        var report = EnergyReport(power: power)
        guard let earlier, later.time - earlier.time > 0 else {
            report.systemWatts = power.watts ?? 0
            return report
        }
        let elapsed = later.time - earlier.time
        let appsByPID = Dictionary(apps.map { ($0.pid, $0) }) { first, _ in first }
        var owners: [pid_t: Owner] = [:]
        var joules: [Owner: Double] = [:]
        var members: [Owner: [pid_t]] = [:]
        for sample in later.samples.values {
            let owner = owner(of: sample.pid, in: later, apps: appsByPID, known: &owners)
            members[owner, default: []].append(sample.pid)
            guard let energy = sample.energy else { continue }
            var spent = energy
            if let before = earlier.samples[sample.pid], before.started == sample.started {
                spent = energy >= (before.energy ?? 0) ? energy - (before.energy ?? 0) : 0
            }
            joules[owner, default: 0] += Double(spent) / 1_000_000_000
        }
        for (owner, pids) in members {
            let watts = (joules[owner] ?? 0) / elapsed
            let depths = Dictionary(uniqueKeysWithValues: pids.map { ($0, ancestry(of: $0, in: later).count) })
            let ordered = pids.sorted { (depths[$0] ?? 0, $0) < (depths[$1] ?? 0, $1) }
            switch owner {
            case .system:
                continue
            case .agent(let name):
                report.consumers.append(EnergyConsumer(
                    id: "agent:\(name)", kind: .agent, name: name, watts: watts, pids: ordered
                ))
            case .app(let pid):
                guard let app = appsByPID[pid] else { continue }
                let isAgent = app.bundleID.map(AgentCatalog.bundleIDs.contains) ?? false
                let protected = app.bundleID.map(protectedBundleIDs.contains) ?? false
                report.consumers.append(EnergyConsumer(
                    id: "app:\(pid)", kind: isAgent ? .agent : .app, name: app.name, watts: watts,
                    pids: ordered, appPID: pid,
                    canControl: app.regular && !protected && pid != ownPID
                ))
            }
        }
        report.consumers.sort { ($0.watts, $1.id) > ($1.watts, $0.id) }
        report.agentWatts = report.consumers.filter { $0.kind == .agent }.reduce(0) { $0 + $1.watts }
        report.appWatts = report.consumers.filter { $0.kind == .app }.reduce(0) { $0 + $1.watts }
        let observedSystem = (joules[.system] ?? 0) / elapsed
        report.systemWatts = power.watts.map { max($0 - report.agentWatts - report.appWatts, 0) } ?? observedSystem
        report.measured = true
        return report
    }

    private static func owner(
        of pid: pid_t,
        in snapshot: ProcessSnapshot,
        apps: [pid_t: RunningAppInfo],
        known: inout [pid_t: Owner]
    ) -> Owner {
        if let owner = known[pid] { return owner }
        let chain = ancestry(of: pid, in: snapshot)
        var owner = Owner.system
        let agent = chain.first { AgentCatalog.agentName(forProcess: $0.name) != nil && apps[$0.pid] == nil }
        if let name = agent.flatMap({ AgentCatalog.agentName(forProcess: $0.name) }) {
            owner = .agent(name)
        } else if let sample = snapshot.samples[pid] {
            let candidates = [sample.responsible] + chain.map(\.pid)
            if let app = candidates.lazy.compactMap({ apps[$0] }).first(where: { !$0.background }) {
                owner = .app(app.pid)
            }
        }
        known[pid] = owner
        return owner
    }

    private static func ancestry(of pid: pid_t, in snapshot: ProcessSnapshot) -> [ProcessSample] {
        var chain: [ProcessSample] = []
        var current = pid
        while current > 1, chain.count < chainLimit, let sample = snapshot.samples[current] {
            chain.append(sample)
            guard sample.parent != current else { break }
            current = sample.parent
        }
        return chain
    }
}
