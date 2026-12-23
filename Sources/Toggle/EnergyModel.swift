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
        func number(_ key: String) -> Double? { (registry[key] as? NSNumber)?.doubleValue }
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
                percent = min(100, max(0, Int((current / full * 100).rounded())))
            }
            if let minutes = number("TimeRemaining"), minutes > 0, minutes < 65535, onBattery || charging {
                minutesRemaining = Int(minutes)
            }
            let volts = (number("Voltage") ?? 0) / 1000
            let milliampHours = number("AppleRawMaxCapacity") ?? (full > 100 ? full : 0)
            if volts > 0, milliampHours > 0 {
                capacityWattHours = milliampHours / 1000 * volts
            }
            let milliamps = Double((registry["Amperage"] as? NSNumber)?.int64Value ?? 0)
            if onBattery, milliamps < 0 {
                discharge = -milliamps / 1000 * volts
            }
        }
        if discharge > 0 {
            watts = discharge
        } else if load > 0 {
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

struct EnergyConsumer: Identifiable, Equatable, Sendable {
    enum Kind: String, Sendable {
        case agent
        case app
    }

    var id: String
    var kind: Kind
    var name: String
    var watts: Double
    /// Parents come before their children so a pause never leaves a waiting parent awake.
    var pids: [pid_t]
    var appPID: pid_t?
    var canControl = false
}

struct EnergyReport: Equatable, Sendable {
    var power = PowerReading()
    var consumers: [EnergyConsumer] = []
    var agentWatts = 0.0
    var appWatts = 0.0
    var systemWatts = 0.0
    /// False until two process snapshots exist to compare.
    var measured = false

    var totalWatts: Double { agentWatts + appWatts + systemWatts }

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

struct PausedProcess: Codable, Equatable, Sendable {
    var pid: Int32
    var started: UInt64
}

struct PausedConsumer: Equatable, Sendable {
    var consumer: EnergyConsumer
    var processes: [PausedProcess]
    var until: Date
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
    /// pointer is over the list the previous order holds, so a row cannot move
    /// out from under a click.
    static func visible(
        report: EnergyReport?,
        paused: [String: PausedConsumer],
        previous: [String] = [],
        holdOrder: Bool = false
    ) -> [EnergyRow] {
        var rows: [EnergyRow] = []
        var seen = Set<String>()
        for consumer in report?.consumers ?? [] {
            if let pause = paused[consumer.id] {
                var held = consumer
                held.watts = max(consumer.watts, pause.consumer.watts)
                rows.append(EnergyRow(consumer: held, pausedUntil: pause.until))
            } else if consumer.watts >= floorWatts {
                rows.append(EnergyRow(consumer: consumer))
            } else {
                continue
            }
            seen.insert(consumer.id)
        }
        for pause in paused.values where !seen.contains(pause.consumer.id) {
            rows.append(EnergyRow(consumer: pause.consumer, pausedUntil: pause.until))
        }
        rows.sort { ($0.consumer.watts, $1.id) > ($1.consumer.watts, $0.id) }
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
        let position = Dictionary(uniqueKeysWithValues: previous.enumerated().map { ($1, $0) })
        let known = ranked.filter { position[$0.id] != nil }
            .sorted { (position[$0.id] ?? 0) < (position[$1.id] ?? 0) }
        return known + ranked.filter { position[$0.id] == nil }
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
