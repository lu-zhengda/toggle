import Foundation

/// Whole-Mac power facts from the battery controller's registry entry.
/// Desktops publish the same entry without a battery, so the load is still known.
struct PowerReading: Equatable, Sendable {
    var hasBattery = false
    var percent: Int?
    var onBattery = false
    var charging = false
    var minutesRemaining: Int?
    var watts: Double?
    var capacityWattHours: Double?

    init() {}

    init(registry: [String: Any]) {
        func number(_ key: String) -> Double? {
            guard let value = (registry[key] as? NSNumber)?.doubleValue, value.isFinite else { return nil }
            return value
        }
        func flag(_ key: String) -> Bool { (registry[key] as? NSNumber)?.boolValue ?? false }
        let telemetry = registry["PowerTelemetryData"] as? [String: Any]
        let load = ((telemetry?["SystemLoad"] as? NSNumber)?.doubleValue ?? 0) / 1000
        var discharge = 0.0
        hasBattery = flag("BatteryInstalled")
        if hasBattery {
            onBattery = !flag("ExternalConnected")
            charging = flag("IsCharging")
            let full = number("MaxCapacity") ?? 0
            if let current = number("CurrentCapacity"), full > 0 {
                percent = Int((min(1, max(0, current / full)) * 100).rounded())
            }
            if let minutes = number("TimeRemaining"), minutes > 0, minutes < 65535, onBattery || charging {
                minutesRemaining = Int(minutes)
            }
            let volts = (number("Voltage") ?? 0) / 1000
            let milliampHours = number("AppleRawMaxCapacity") ?? (full > 100 ? full : 0)
            let capacity = milliampHours / 1000 * volts
            if volts > 0, capacity.isFinite, capacity > 0 {
                capacityWattHours = capacity
            }
            let milliamps = Double((registry["Amperage"] as? NSNumber)?.int64Value ?? 0)
            if onBattery, milliamps < 0 {
                discharge = -milliamps / 1000 * volts
            }
        }
        if discharge.isFinite, discharge > 0 {
            watts = discharge
        } else if load.isFinite, load > 0 {
            watts = load
        }
    }
}

/// Battery Macs running on battery speak in charge per hour. Everything else speaks in watts.
enum EnergyUnit: Equatable, Sendable {
    case watts
    case percentPerHour(capacityWattHours: Double)

    func value(_ watts: Double) -> Double {
        switch self {
        case .watts: watts
        case .percentPerHour(let capacity): capacity > 0 ? watts / capacity * 100 : 0
        }
    }

    func number(_ watts: Double, locale: Locale = .current) -> String {
        let amount = value(watts)
        return amount.formatted(.number.precision(.fractionLength(amount >= 10 ? 0 : 1)).locale(locale))
    }

    func text(_ watts: Double, locale: Locale = .current) -> String {
        let number = number(watts, locale: locale)
        switch self {
        case .watts: return "\(number) W"
        case .percentPerHour: return "\(number)%/hr"
        }
    }

    func spoken(_ watts: Double) -> String {
        let number = number(watts)
        switch self {
        case .watts: return "\(number) watts"
        case .percentPerHour: return "\(number) percent per hour"
        }
    }
}

/// A pid alone can be handed to a new process. The start time tells the two apart.
struct ProcessIdentity: Codable, Hashable, Sendable {
    var pid: Int32
    var started: UInt64
}

struct ProcessState: Equatable, Sendable {
    var started: UInt64
    var stopped: Bool
}

/// What one look at a pid found. A look that failed proves nothing, so it is
/// kept apart from a process that is known to have exited.
enum ProcessLookup: Equatable, Sendable {
    case found(ProcessState)
    case gone
    case unknown
}

/// Where a remembered process stands now.
enum ProcessStanding: Equatable, Sendable {
    case current(stopped: Bool)
    /// It exited, or its pid now belongs to something else.
    case gone
    case unknown

    init(_ lookup: ProcessLookup, for process: ProcessIdentity) {
        switch lookup {
        case .found(let state) where state.started == process.started: self = .current(stopped: state.stopped)
        case .found, .gone: self = .gone
        case .unknown: self = .unknown
        }
    }
}

struct EnergyConsumer: Identifiable, Equatable, Sendable {
    enum Kind: String, Sendable {
        case agent
        case app
    }

    var id: String
    var kind: Kind
    var name: String
    var watts: Double
    /// The app's main process. Pause and quit act only while it is still this one.
    var app: ProcessIdentity?
    var canControl = false

    /// The start time is part of the name, so a pid handed to another app is a
    /// different row and neither focus nor a pause carries over to it.
    static func appID(_ app: ProcessIdentity) -> String {
        "app:\(app.pid):\(app.started)"
    }
}

struct EnergyReport: Equatable, Sendable {
    var power = PowerReading()
    var consumers: [EnergyConsumer] = []
    var agentWatts = 0.0
    var appWatts = 0.0
    var systemWatts = 0.0
    /// False until two process snapshots exist to compare.
    var measured = false

    /// The measured whole-Mac draw. The split is only a fallback when nothing was measured.
    var totalWatts: Double { power.watts ?? agentWatts + appWatts + systemWatts }

    var unit: EnergyUnit {
        if power.onBattery, let capacity = power.capacityWattHours, capacity > 0 {
            return .percentPerHour(capacityWattHours: capacity)
        }
        return .watts
    }

    var title: String { power.hasBattery ? "Battery" : "Energy" }

    var headline: String? {
        totalWatts > 0 ? unit.text(totalWatts) : nil
    }

    var symbol: String {
        guard power.hasBattery else { return "bolt.fill" }
        if !power.onBattery { return "battery.100percent.bolt" }
        switch power.percent ?? 100 {
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }

    /// The live battery line beside the page title. Desktops have nothing to add.
    var status: String? {
        guard power.hasBattery, let percent = power.percent else { return nil }
        var parts = ["\(percent)%"]
        if power.onBattery {
            if let minutes = power.minutesRemaining { parts.append(Self.duration(minutes) + " left") }
        } else if power.charging {
            parts.append("Charging")
        }
        return parts.joined(separator: " · ")
    }

    static func duration(_ minutes: Int) -> String {
        if minutes < 60 { return "\(minutes)m" }
        let rest = minutes % 60
        return rest == 0 ? "\(minutes / 60)h" : "\(minutes / 60)h \(rest)m"
    }
}

struct PausedConsumer: Equatable, Sendable {
    var consumer: EnergyConsumer
    /// Only what this pause stopped itself, parents before their children.
    var processes: [ProcessIdentity]
    var until: Date
}

/// Picks what a pause may stop: the app's main process and the helpers it runs
/// from its own bundle. Attribution is wider than this on purpose, because a
/// shell, a tool, or a service counted against an app is not the app's to stop.
enum PauseTargets {
    static let limit = 512

    /// Parents come before their children so a pause never leaves a waiting parent awake.
    static func family(
        of app: ProcessIdentity,
        bundlePath: String?,
        in snapshot: ProcessSnapshot,
        otherApps: Set<pid_t>,
        ownPID: pid_t,
        path: (pid_t) -> String?
    ) -> [ProcessIdentity] {
        guard app.pid > 1, app.pid != ownPID, let root = snapshot.samples[app.pid],
              root.started == app.started, !root.terminal else { return [] }
        var family = [app]
        guard let bundlePath, !bundlePath.isEmpty else { return family }
        let prefix = bundlePath.hasSuffix("/") ? bundlePath : bundlePath + "/"
        var children: [pid_t: [pid_t]] = [:]
        for sample in snapshot.samples.values where sample.parent != sample.pid {
            children[sample.parent, default: []].append(sample.pid)
        }
        var seen: Set<pid_t> = [app.pid]
        var index = 0
        while index < family.count {
            let parent = family[index].pid
            index += 1
            for pid in (children[parent] ?? []).sorted() where family.count < limit {
                guard pid > 1, pid != ownPID, seen.insert(pid).inserted, let sample = snapshot.samples[pid],
                      !sample.terminal, !otherApps.contains(pid),
                      AgentCatalog.agentName(forProcess: sample.name) == nil,
                      path(pid)?.hasPrefix(prefix) == true else { continue }
                family.append(ProcessIdentity(pid: pid, started: sample.started))
            }
        }
        return family
    }
}

struct EnergyRow: Identifiable, Equatable, Sendable {
    var consumer: EnergyConsumer
    var pausedUntil: Date?

    var id: String { consumer.id }
}

enum EnergyRows {
    static let limit = 8
    static let floorWatts = 0.05

    /// Ranks what is worth showing. A paused consumer keeps the rate it had when
    /// it was paused so it holds its place instead of sinking to zero. While the
    /// list is held every row stays in its slot, even one that would have dropped
    /// out, and newcomers only fill free slots at the end, so a row cannot move
    /// out from under a click.
    static func visible(
        report: EnergyReport?,
        paused: [String: PausedConsumer],
        previous: [EnergyRow] = [],
        holdOrder: Bool = false
    ) -> [EnergyRow] {
        var current: [String: EnergyRow] = [:]
        for consumer in report?.consumers ?? [] {
            current[consumer.id] = EnergyRow(consumer: consumer)
        }
        for pause in paused.values {
            var held = pause.consumer
            held.watts = max(current[held.id]?.consumer.watts ?? 0, held.watts)
            current[held.id] = EnergyRow(consumer: held, pausedUntil: pause.until)
        }
        let rows = current.values
            .filter { $0.pausedUntil != nil || $0.consumer.watts >= floorWatts }
            .sorted { ($0.consumer.watts, $1.id) > ($1.consumer.watts, $0.id) }
        let kept = rows.filter { $0.pausedUntil != nil }.count
        var ranked: [EnergyRow] = []
        var open = max(limit - kept, 0)
        for row in rows {
            if row.pausedUntil != nil {
                ranked.append(row)
            } else if open > 0 {
                ranked.append(row)
                open -= 1
            }
        }
        guard holdOrder, !previous.isEmpty else { return ranked }
        var held = previous.map { row -> EnergyRow in
            if let now = current[row.id] { return now }
            var gone = row.consumer
            gone.watts = 0
            return EnergyRow(consumer: gone)
        }
        let shown = Set(held.map(\.id))
        for row in ranked where !shown.contains(row.id) && (row.pausedUntil != nil || held.count < limit) {
            held.append(row)
        }
        return held
    }
}

enum EnergyTarget: Hashable, Sendable {
    case lowPower
    case consumer(String)
}

enum EnergyKeyboard {
    static func moved(_ current: EnergyTarget?, in targets: [EnergyTarget], by delta: Int) -> EnergyTarget? {
        guard !targets.isEmpty else { return nil }
        guard let current, let index = targets.firstIndex(of: current) else {
            return delta > 0 ? targets.first : targets.last
        }
        return targets[min(max(index + delta, 0), targets.count - 1)]
    }
}

/// Picks which earlier snapshot a new one is compared against.
enum EnergyWindow {
    static let span: TimeInterval = 10
    static let shortest: TimeInterval = 1
    static let stale: TimeInterval = 120

    /// `times` are snapshot ages in seconds, oldest first, with the newest last.
    /// Prefers the oldest snapshot inside the smoothing span. When the panel has
    /// just reopened, falls back to the last snapshot from the previous visit.
    static func baseline(in times: [TimeInterval]) -> Int? {
        guard let newest = times.last else { return nil }
        let earlier = times.dropLast()
        if let index = earlier.firstIndex(where: { newest - $0 <= span && newest - $0 >= shortest }) {
            return index
        }
        if let index = earlier.lastIndex(where: { newest - $0 >= shortest && newest - $0 <= stale }) {
            return index
        }
        return nil
    }
}
